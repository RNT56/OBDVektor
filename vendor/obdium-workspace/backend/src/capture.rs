// SPDX-License-Identifier: GPL-3.0-only
use serde_json::Value;
use std::io::Read;
use std::path::Path;

#[cfg(target_os = "macos")]
fn decode_document(bytes: &[u8]) -> Result<Value, String> {
    const HEADER: &[u8] = b"{\"format\":\"obdvektor-journal-v1\"}\n";
    if let Some(mut tail) = bytes.strip_prefix(HEADER) {
        let mut rows = Vec::new();
        // An interrupted recording can end with an uncommitted partial line.
        while let Some(end) = tail.iter().position(|byte| *byte == b'\n') {
            if rows.len() == 20_000 { return Err("Capture exceeds 20,000 exchanges.".into()); }
            rows.push(serde_json::from_slice(&tail[..end]).map_err(|_| "Invalid journal record.")?);
            tail = &tail[end + 1..];
        }
        Ok(Value::Array(rows))
    } else {
        serde_json::from_slice(bytes).map_err(|err| err.to_string())
    }
}

/// Import successful diagnostic reads from either a requests.json array or a native
/// OBDVektor capture. The portable dashboard samples these readings per request.
pub fn read_rows(path: &Path) -> Result<Vec<Value>, String> {
    const LIMIT: u64 = 32 * 1024 * 1024;
    let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    if !file.metadata().map_err(|e| e.to_string())?.is_file() { return Err("Select a regular file.".into()); }
    let mut bytes = Vec::new();
    file.take(LIMIT + 1).read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    if bytes.len() as u64 > LIMIT { return Err("Capture exceeds 32 MiB.".into()); }
    #[cfg(target_os = "macos")]
    let value = decode_document(&bytes)?;
    #[cfg(not(target_os = "macos"))]
    let value: Value = serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
    let entries = if value.is_array() { value.as_array() } else {
        match value["version"].as_u64() {
            Some(1 | 2) => value["entries"].as_array(),
            _ => None,
        }
    }.ok_or("Unsupported capture format.")?;
    if entries.len() > 20_000 { return Err("Capture exceeds 20,000 exchanges.".into()); }
    let mut rows = Vec::new();
    for row in entries {
        let request = row["request"].as_str().ok_or("Missing request.")?;
        let response = row["response"].as_str().ok_or("Missing response.")?;
        if response.len() > 64 * 1024 { return Err("Response exceeds the size limit.".into()); }
        if row["failure"].is_null() {
            if let Some(command) = crate::read_command::diagnostic_read(request) {
                let kind = if command.starts_with("01") { "PIDCommand" } else { "Arbitrary" };
                rows.push(serde_json::json!({"request": command, "response": response, "request_type": kind}));
            }
        }
    }
    if rows.is_empty() { return Err("Capture contains no diagnostic readings.".into()); }
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(target_os = "macos")]
    #[test]
    fn imports_flushed_mac_journal_and_rejects_malformed_completed_records() {
        let header = "{\"format\":\"obdvektor-journal-v1\"}\n";
        let record = r#"{"request":"010C","response":"7E8 04 41 0C 3B 2E"}"#;
        let path = std::env::temp_dir().join(format!("obdvektor-{}-journal.jsonl", std::process::id()));
        std::fs::write(&path, format!("{header}{record}\n{{")).unwrap();
        assert_eq!(read_rows(&path).unwrap()[0]["response"], "7E8 04 41 0C 3B 2E");
        std::fs::write(&path, format!("{header}{record}\n{{\n")).unwrap();
        assert!(read_rows(&path).is_err());
        std::fs::remove_file(path).unwrap();
    }
    #[test]
    fn native_capture_and_packaged_reference() {
        let path = std::env::temp_dir().join(format!("obdvektor-{}-capture.json", std::process::id()));
        std::fs::write(&path, r#"{"version":2,"entries":[{"request":"01 0C","response":"7E8 04 41 0C 21 98"},{"request":"04","response":"44"},{"request":"010D","response":"","failure":"timedOut"}]}"#).unwrap();
        let rows = read_rows(&path).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0]["request"], "010C");
        std::fs::remove_file(path).unwrap();
        let db = sqlite::Connection::open(crate::data_path("code-descriptions.sqlite")).unwrap();
        let mut count = db.prepare("SELECT COUNT(*) FROM codes").unwrap();
        assert_eq!(count.next().unwrap(), sqlite::State::Row);
        assert_eq!(count.read::<i64, _>(0).unwrap(), 12122);
        let mut vehicle = crate::OBD::new();
        vehicle.connect("DEMO MODE", 0, 0).unwrap();
        assert!(vehicle.is_connected());
        assert_eq!(read_rows(&crate::data_path("requests.json")).unwrap().iter().filter(|v| v["request"] == "020C00").count(), 1);
    }
}
