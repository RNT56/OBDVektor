//! macOS workbench interface for the installed, signed-in explanation providers.
use crate::bridge::mcp_clients::locate_cli;
use obdium::ai_providers::{explain_with_app, Provider};
use obdium::explain::ExplanationRequest;
use serde::Deserialize;
use std::io::{self, Read};

#[derive(Deserialize)]
struct Input {
    provider: String,
    language: String,
    finding: ExplanationRequest,
}

pub fn run() -> i32 {
    let mut bytes = Vec::new();
    if io::stdin().take(16_385).read_to_end(&mut bytes).is_err() || bytes.len() > 16_384 {
        return 2;
    }
    let Ok(input) = serde_json::from_slice::<Input>(&bytes) else { return 2 };
    let provider = match input.provider.as_str() {
        "claude-code" => Provider::ClaudeCode,
        "codex" => Provider::Codex,
        _ => return 2,
    };
    let mut finding = input.finding;
    if input.language == "de" {
        finding.description.push_str("\nWrite the explanation in German.");
    }
    let Some(home) = std::env::home_dir() else { return 3 };
    let Some((program, path)) = locate_cli(&home, provider.program().unwrap()) else { return 3 };
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread().enable_all().build() else { return 4 };
    match runtime.block_on(explain_with_app(provider, &program, Some(path), &finding, &|_| {})) {
        Ok(answer) => match serde_json::to_string(&answer) {
            Ok(json) if json.len() <= 24_000 => { println!("{json}"); 0 }
            _ => 4,
        },
        Err(_) => 4,
    }
}
