//! Connects the MCP server in the `obdium` library to the app window: the
//! Agent screen starts and stops it, switches agent apps on and off, and
//! every tool call an agent makes is forwarded to the frontend as an
//! `mcp-activity` event.

use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};

use obdium::mcp::{
    server::{self, RunningServer},
    McpContext,
};
use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use tauri::{async_runtime::spawn, Emitter, Listener, Manager, WebviewWindow};

use super::{
    mcp_clients::{self, ClientDirs, ClientState},
    ACTIVE_OBD,
};

static MCP_SERVER: Lazy<Mutex<Option<RunningServer>>> = Lazy::new(|| Mutex::new(None));

/// Whether agents can open an operator confirmation for an emissions clear.
/// Shared with the running server so the toggle takes effect immediately.
static MCP_ALLOW_WRITES: Lazy<Arc<AtomicBool>> = Lazy::new(|| Arc::new(AtomicBool::new(false)));

#[cfg(target_os = "macos")]
use obdium::mcp::emissions::DirectEmissions;

#[cfg(target_os = "macos")]
static DIRECT: Mutex<Option<Arc<DirectEmissions>>> = Mutex::new(None);
#[cfg(target_os = "macos")]
static DIRECT_REVISION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[cfg(target_os = "macos")]
pub(super) fn revoke_direct() {
    let slot = DIRECT.lock().unwrap();
    DIRECT_REVISION.fetch_add(1, Ordering::SeqCst);
    if let Some(grant) = slot.as_ref() { grant.revoke(); }
}

/// Agent config files are edited one switch at a time.
static CLIENT_CONFIG_LOCK: Mutex<()> = Mutex::new(());

/// The port the server uses whenever it is free, so the address agents have
/// saved stays the same from one launch to the next.
const PREFERRED_PORT: u16 = 8765;

/// Only one start attempt runs at a time.
static START_LOCK: Lazy<tokio::sync::Mutex<()>> = Lazy::new(|| tokio::sync::Mutex::new(()));

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StartPayload {
    allow_writes: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetClientPayload {
    client: String,
    enabled: bool,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct McpStatus {
    running: bool,
    url: Option<String>,
    port: Option<u16>,
    allow_writes: bool,
    #[cfg(target_os = "macos")]
    direct_emissions: bool,
    clients: Vec<ClientState>,
    error: Option<String>,
}

fn client_dirs(window: &WebviewWindow) -> Option<ClientDirs> {
    let paths = window.app_handle().path();
    Some(ClientDirs::new(
        paths.home_dir().ok()?,
        paths.config_dir().ok()?,
        paths.local_data_dir().ok()?,
    ))
}

fn running_url() -> Option<String> {
    MCP_SERVER.lock().unwrap().as_ref().map(RunningServer::url)
}

fn send_status(window: &WebviewWindow, error: Option<String>) {
    let clients = client_dirs(window)
        .map(|dirs| mcp_clients::list(&dirs))
        .unwrap_or_default();

    let status = {
        let server = MCP_SERVER.lock().unwrap();
        McpStatus {
            running: server.is_some(),
            url: server.as_ref().map(RunningServer::url),
            port: server.as_ref().map(RunningServer::port),
            allow_writes: MCP_ALLOW_WRITES.load(Ordering::Relaxed),
            #[cfg(target_os = "macos")]
            direct_emissions: {
                let vehicle = ACTIVE_OBD.lock().unwrap().clone();
                let slot = DIRECT.lock().unwrap();
                vehicle.zip(slot.as_ref()).is_some_and(|(v, grant)| grant.status(&v)["enabled"] == true)
            },
            clients,
            error,
        }
    };

    let _ = window.emit("mcp-status", status);
}

fn context_for(window: &Arc<WebviewWindow>) -> McpContext {
    let window = Arc::clone(window);

    let explanation_window = Arc::clone(&window);
    let confirm_window = Arc::clone(&window);
    #[cfg(target_os = "macos")]
    let receipt_window = Arc::clone(&window);
    let mut context = McpContext::new(
        Arc::new(|| {
            #[cfg(target_os = "macos")]
            if super::events::disconnect_pending() { return None; }
            ACTIVE_OBD.lock().unwrap().clone()
        }),
        Arc::new(move |activity| {
            let _ = window.emit("mcp-activity", activity);
        }),
        Arc::clone(&MCP_ALLOW_WRITES),
    )
    .with_explanations(Arc::new(move |shown| {
        let _ = explanation_window.emit("dtc-explanation", shown);
    }));
    #[cfg(target_os = "macos")]
    {
        let grant = Arc::new(DirectEmissions::default());
        let mut slot = DIRECT.lock().unwrap();
        if let Some(old) = slot.replace(grant.clone()) { old.revoke(); }
        context.direct_emissions = Some((grant, Arc::new(move |client, receipt| {
            use std::{fs::{self, OpenOptions}, io::Write, os::unix::fs::OpenOptionsExt, time::{SystemTime, UNIX_EPOCH}};
            let outcome = receipt["outcome"].as_str().unwrap_or("unconfirmed");
            let _ = receipt_window.emit("agent-emissions-cleared", outcome);
            let dir = receipt_window.path().app_data_dir().map_err(|e| e.to_string())?;
            fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            let entry = serde_json::json!({
                "timestamp_ms":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis(),
                "client":client.chars().take(200).collect::<String>(), "service":"04", "outcome":outcome, "ecus":receipt["ecus"]
            });
            let mut file = OpenOptions::new().create(true).append(true).mode(0o600)
                .open(dir.join("agent-emissions.jsonl")).map_err(|e| e.to_string())?;
            let line = format!("{entry}\n");
            file.write_all(line.as_bytes()).and_then(|_| file.sync_data()).map_err(|e| e.to_string())
        })));
    }
    context.confirm_clear = Some(Arc::new(move || {
        let target = ACTIVE_OBD.lock().unwrap().clone().ok_or("Connect a vehicle first.")?;
        super::events::confirm_clear(&confirm_window, target, true)
    }));
    context
}

pub(super) fn clear_requests_enabled() -> bool { MCP_ALLOW_WRITES.load(Ordering::Relaxed) }

/// Starts the server unless it is already running and returns its URL.
///
/// The port is chosen automatically: [`PREFERRED_PORT`] when it is free,
/// otherwise any free port. Agents that are switched on are then pointed at
/// the address actually in use, in case it differs from the one they saved.
async fn ensure_started(window: &Arc<WebviewWindow>) -> Result<String, String> {
    let _starting = START_LOCK.lock().await;

    if let Some(url) = running_url() {
        return Ok(url);
    }

    let context = context_for(window);
    let running = match server::start(PREFERRED_PORT, context.clone()).await {
        Err(err) if err.kind() == std::io::ErrorKind::AddrInUse => {
            server::start(0, context).await
        }
        other => other,
    }
    .map_err(|err| format!("Could not start the MCP server: {err}"))?;

    let url = running.url();
    *MCP_SERVER.lock().unwrap() = Some(running);
    send_status(window, None);

    let resync_window = Arc::clone(window);
    let resync_url = url.clone();
    let failures = tauri::async_runtime::spawn_blocking(move || {
        let Some(dirs) = client_dirs(&resync_window) else {
            return Vec::new();
        };
        let _guard = CLIENT_CONFIG_LOCK.lock().unwrap();
        mcp_clients::resync(&dirs, &resync_url)
    })
    .await
    .unwrap_or_default();

    if !failures.is_empty() {
        send_status(window, Some(failures.join(" | ")));
    }

    Ok(url)
}

/// Registers the Agent screen's events. Unlike most listeners these do not
/// depend on a vehicle being connected, so they are registered once at startup.
pub fn listen_mcp(window: &Arc<WebviewWindow>) {
    let window_arc = Arc::clone(window);
    window.listen("mcp-start", move |event| {
        if let Ok(payload) = serde_json::from_str::<StartPayload>(event.payload()) {
            MCP_ALLOW_WRITES.store(payload.allow_writes, Ordering::Relaxed);
        }

        let window = Arc::clone(&window_arc);
        spawn(async move {
            match ensure_started(&window).await {
                // Covers the case where it was already running.
                Ok(_) => send_status(&window, None),
                Err(err) => send_status(&window, Some(err)),
            }
        });
    });

    let window_arc = Arc::clone(window);
    window.listen("mcp-stop", move |_| {
        let server = MCP_SERVER.lock().unwrap().take();
        #[cfg(target_os = "macos")]
        revoke_direct();
        if let Some(server) = server {
            server.stop();
        }
        send_status(&window_arc, None);
    });

    let window_arc = Arc::clone(window);
    window.listen("mcp-set-allow-writes", move |event| {
        if let Ok(allow) = serde_json::from_str::<bool>(event.payload()) {
            MCP_ALLOW_WRITES.store(allow, Ordering::Relaxed);
        }
        send_status(&window_arc, None);
    });

    #[cfg(target_os = "macos")]
    {
        let window = Arc::clone(window);
        window.clone().listen("mcp-set-direct-emissions", move |event| {
            let enabled = serde_json::from_str::<bool>(event.payload()).unwrap_or(false);
            if !enabled {
                revoke_direct();
                send_status(&window, None);
                return;
            }
            let revision = DIRECT_REVISION.fetch_add(1, Ordering::SeqCst) + 1;
            let vehicle = ACTIVE_OBD.lock().unwrap().clone();
            let grant = DIRECT.lock().unwrap().clone();
            let window = Arc::clone(&window);
            tauri::async_runtime::spawn_blocking(move || {
                let result = (|| {
                    let vehicle = vehicle.ok_or("Connect a live vehicle first.")?;
                    let grant = grant.ok_or("Start the local agent server first.")?;
                    let obd = vehicle.lock().unwrap();
                    let running = running_url().is_some();
                    let current = ACTIVE_OBD.lock().unwrap().as_ref().is_some_and(|v| Arc::ptr_eq(v, &vehicle));
                    let slot = DIRECT.lock().unwrap();
                    if !running || !current || super::events::disconnect_pending() ||
                        revision != DIRECT_REVISION.load(Ordering::SeqCst) || !slot.as_ref().is_some_and(|g| Arc::ptr_eq(g, &grant)) {
                        return Err("The connection or agent access changed.".into());
                    }
                    grant.enable(&vehicle, &obd)
                })();
                send_status(&window, result.err());
            });
        });
    }

    let window_arc = Arc::clone(window);
    window.listen("mcp-set-client", move |event| {
        let payload: SetClientPayload = match serde_json::from_str(event.payload()) {
            Ok(payload) => payload,
            Err(err) => {
                send_status(&window_arc, Some(format!("Invalid agent request: {err}")));
                return;
            }
        };

        let window = Arc::clone(&window_arc);
        spawn(async move {
            // Switching an agent on starts the server too, so the address
            // written into the agent's settings is the one really in use.
            let url = if payload.enabled {
                match ensure_started(&window).await {
                    Ok(url) => url,
                    Err(err) => {
                        send_status(&window, Some(err));
                        return;
                    }
                }
            } else {
                running_url().unwrap_or_default()
            };

            // Editing an agent's config can mean running its command line
            // tool, so keep it off the async runtime.
            let blocking_window = Arc::clone(&window);
            let result = tauri::async_runtime::spawn_blocking(move || {
                let dirs = client_dirs(&blocking_window)
                    .ok_or_else(|| "Could not find your home folder".to_string())?;
                let _guard = CLIENT_CONFIG_LOCK.lock().unwrap();
                mcp_clients::set(&dirs, &payload.client, payload.enabled, &url)
            })
            .await
            .unwrap_or_else(|err| Err(err.to_string()));

            send_status(&window, result.err());
        });
    });

    let window_arc = Arc::clone(window);
    window.listen("get-mcp-status", move |_| {
        send_status(&window_arc, None);
    });
}
