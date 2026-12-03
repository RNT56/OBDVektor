#![cfg(target_os = "macos")]

use obdium::{
    mcp::{emissions::DirectEmissions, server, McpContext},
    OBD,
};
use serde_json::{json, Value};
use serialport::{SerialPort, TTYPort};
use std::{
    io::{Read, Write},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

struct LocalClient {
    http: reqwest::Client,
    url: String,
    session: String,
}

impl LocalClient {
    async fn rpc(&mut self, method: &str, params: Value) -> Value {
        let mut message = json!({"jsonrpc":"2.0","method":method,"params":params});
        let notify = method == "notifications/initialized";
        if !notify {
            message["id"] = json!(1);
        }
        let mut request = self
            .http
            .post(&self.url)
            .header("Accept", "application/json, text/event-stream")
            .header("MCP-Protocol-Version", "2025-11-25");
        if !self.session.is_empty() {
            request = request.header("Mcp-Session-Id", &self.session);
        }
        let mut response = request
            .json(&message)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        if let Some(session) = response.headers().get("Mcp-Session-Id") {
            self.session = session.to_str().unwrap().into();
        }
        if notify {
            return Value::Null;
        }
        let mut buffer = Vec::new();
        while let Some(chunk) = response.chunk().await.unwrap() {
            buffer.extend_from_slice(&chunk);
            for line in buffer.split(|b| *b == b'\n') {
                let data = line.strip_prefix(b"data:").unwrap_or(line);
                if let Ok(value) = serde_json::from_slice::<Value>(data) {
                    if value["id"] == 1 {
                        return value["result"].clone();
                    }
                }
            }
        }
        panic!("Missing MCP result for {method}")
    }
    async fn tool(&mut self, name: &str, args: Value) -> Value {
        self.rpc("tools/call", json!({"name":name,"arguments":args}))
            .await
    }
    async fn data(&mut self, name: &str, args: Value) -> Value {
        let reply = self.tool(name, args).await;
        assert_ne!(reply["isError"], true, "{reply}");
        serde_json::from_str(reply["content"][0]["text"].as_str().unwrap()).unwrap()
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn direct_clear_through_http_and_serial() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    // The slave is opened through the application's normal serial handshake.
    let (mut master, slave) = TTYPort::pair().unwrap();
    let port = slave.name().unwrap();
    let done = Arc::new(AtomicBool::new(false));
    let end = done.clone();
    let commands = Arc::new(Mutex::new(Vec::new()));
    let recorded = commands.clone();
    let responder = std::thread::spawn(move || {
        let mut command = Vec::new();
        let mut clears = 0;
        while !end.load(Ordering::Acquire) {
            let mut byte = [0];
            if master.read(&mut byte).unwrap_or(0) == 0 {
                continue;
            }
            if byte[0] != b'\r' {
                command.push(byte[0]);
                continue;
            }
            let request = String::from_utf8(std::mem::take(&mut command)).unwrap();
            recorded.lock().unwrap().push(request.clone());
            let reply = match request.as_str() {
                "ATZ" => "ELM327",
                cmd if cmd.starts_with("AT") => "OK",
                "0100" => "7E8 06 41 00 80 00 00 00\r7E9 06 41 00 80 00 00 00",
                "04" => {
                    clears += 1;
                    if clears == 1 {
                        "7E8 01 44\r7E9 03 7F 04 22"
                    } else {
                        "NO DATA"
                    }
                }
                "03" => "7E8 02 43 00",
                "07" => "NO DATA",
                "0A" => "7E8 04 4A 01 04 20",
                "0101" => "7E8 06 41 01 00 77 01 01",
                _ => "NO DATA",
            };
            write!(master, "{reply}\r>").unwrap();
        }
    });
    let mut device = OBD::new();
    device.connect(&port, 0, 0).unwrap();
    let vehicle = Arc::new(Mutex::new(device));
    let active = Arc::new(Mutex::new(Some(vehicle.clone())));
    let current = active.clone();
    let records = Arc::new(Mutex::new(Vec::new()));
    let audit = records.clone();
    let mut context = McpContext::new(
        Arc::new(move || current.lock().unwrap().clone()),
        Arc::new(|_| {}),
        Arc::new(AtomicBool::new(false)),
    );
    let permission = Arc::new(DirectEmissions::default());
    context.direct_emissions = Some((
        permission.clone(),
        Arc::new(move |client, value| {
            audit
                .lock()
                .unwrap()
                .push((client.to_owned(), value.clone()));
            Ok(())
        }),
    ));
    let running = server::start(0, context).await.unwrap();
    let mut agent = LocalClient {
        http: reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(8))
            .build()
            .unwrap(),
        url: running.url(),
        session: String::new(),
    };
    agent.rpc("initialize", json!({"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Serial fixture","version":"1"}})).await;
    agent.rpc("notifications/initialized", json!({})).await;
    assert_eq!(
        agent.data("connection_status", json!({})).await["emissions_clear"]["enabled"],
        false
    );
    assert_eq!(
        agent.tool("clear_trouble_codes", json!({})).await["isError"],
        true
    );
    assert_eq!(
        agent
            .tool("send_raw_command", json!({"command":"04"}))
            .await["isError"],
        true
    );
    assert_eq!(
        agent
            .tool("clear_trouble_codes", json!({"ticket":"0".repeat(32)}))
            .await["isError"],
        true
    );

    permission
        .enable(&vehicle, &vehicle.lock().unwrap())
        .unwrap();
    let ticket =
        agent.data("connection_status", json!({})).await["emissions_clear"]["ticket"].clone();
    let receipt = agent
        .data("clear_trouble_codes", json!({"ticket":ticket}))
        .await;
    assert_eq!(receipt["outcome"], "partial");
    assert_eq!(receipt["ecus"][1]["negative_response_code"], 34);
    assert_eq!(
        receipt["rescan"]["memories"]["stored"]["ecus"][0]["codes"],
        json!([])
    );
    assert_eq!(receipt["rescan"]["memories"]["pending"]["answered"], false);
    assert_eq!(
        receipt["rescan"]["memories"]["permanent"]["ecus"][0]["codes"],
        json!(["P0420"])
    );
    assert_eq!(
        receipt["rescan"]["readiness"]["ecus"][0]["continuous_incomplete"],
        7
    );
    assert_eq!(
        agent
            .data("clear_trouble_codes", json!({"ticket":ticket}))
            .await,
        receipt
    );
    assert_eq!(records.lock().unwrap()[0].0, "Serial fixture");
    assert_eq!(
        obdium::explain::cached_codes().first().unwrap().code,
        "P0420"
    );
    let next =
        agent.data("connection_status", json!({})).await["emissions_clear"]["ticket"].clone();
    assert_ne!(next, ticket);
    let no_reply = agent
        .data("clear_trouble_codes", json!({"ticket":next}))
        .await;
    assert_eq!(no_reply["outcome"], "unconfirmed");
    assert!(no_reply["ecus"]
        .as_array()
        .unwrap()
        .iter()
        .all(|r| r["outcome"] == "noResponse"));
    assert_eq!(
        agent
            .data("clear_trouble_codes", json!({"ticket":next}))
            .await,
        no_reply
    );
    assert_eq!(
        agent
            .tool("clear_trouble_codes", json!({"ticket":ticket}))
            .await["isError"],
        true
    );
    permission.revoke();
    assert_eq!(
        agent
            .tool("clear_trouble_codes", json!({"ticket":next}))
            .await["isError"],
        true
    );
    permission
        .enable(&vehicle, &vehicle.lock().unwrap())
        .unwrap();
    let old = agent.data("connection_status", json!({})).await["emissions_clear"]["ticket"].clone();
    *active.lock().unwrap() = Some(Arc::new(Mutex::new(OBD::new())));
    assert_eq!(
        agent
            .tool("clear_trouble_codes", json!({"ticket":old}))
            .await["isError"],
        true
    );
    let mut replay = OBD::new();
    replay.connect("DEMO MODE", 0, 0).unwrap();
    let demo = Arc::new(Mutex::new(replay));
    assert!(permission.enable(&demo, &demo.lock().unwrap()).is_err());
    assert_eq!(records.lock().unwrap().len(), 2);
    assert_eq!(
        commands
            .lock()
            .unwrap()
            .iter()
            .filter(|c| *c == "04")
            .count(),
        2
    );
    running.stop();
    done.store(true, Ordering::Release);
    responder.join().unwrap();
}
