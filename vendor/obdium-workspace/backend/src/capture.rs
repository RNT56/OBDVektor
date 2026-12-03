// SPDX-License-Identifier: GPL-3.0-only
use serde_json::Value;
use std::io::Read;
use std::path::Path;

/// Import successful diagnostic reads from either a requests.json array or a native
/// OBDVektor capture. The portable dashboard samples these readings per request.
pub fn read_rows(path: &Path) -> Result<Vec<Value>, String> {
    const LIMIT: u64 = 32 * 1024 * 1024;
    let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    if !file.metadata().map_err(|e| e.to_string())?.is_file() { return Err("Select a regular file.".into()); }
    let mut bytes = Vec::new();
    file.take(LIMIT + 1).read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    if bytes.len() as u64 > LIMIT { return Err("Capture exceeds 32 MiB.".into()); }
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
