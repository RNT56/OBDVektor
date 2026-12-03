mod cmd;
pub mod ai_providers;
pub mod dicts;
pub mod explain;
pub mod mcp;
pub mod mid;
pub mod obd;
mod pid;
mod replay;
mod response;
pub mod scalar;
pub mod vin;

use std::sync::atomic::AtomicUsize;

pub use cmd::*;
pub use obd::*;
pub use pid::*;
pub use response::*;

pub mod read_command;
pub mod capture;
pub static RESOURCE_DATA: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();
pub static IMPORTED_CAPTURE: std::sync::Mutex<Vec<serde_json::Value>> = std::sync::Mutex::new(Vec::new());
pub fn data_path(filename: &str) -> std::path::PathBuf {
    RESOURCE_DATA.get().cloned().unwrap_or_else(|| std::path::PathBuf::from("data")).join(filename)
}

/// Whether or not to pause OBD threads
/// Keeps track of how many threads want to pause obd
/// If > 0, do not do low priority actions
pub static PAUSE_OBD_COUNT: AtomicUsize = AtomicUsize::new(0);
