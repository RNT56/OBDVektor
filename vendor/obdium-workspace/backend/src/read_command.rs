// SPDX-License-Identifier: GPL-3.0-only
/// Normalize a single diagnostic read. The ELM prompt accepts control characters
/// and multiple commands, so validate the entire original input before sending it.
pub fn diagnostic_read(input: &str) -> Option<String> {
    if input.len() > 24 || !input.bytes().all(|b| b.is_ascii_alphanumeric() || b == b' ' || b == b'@') {
        return None;
    }
    let text = input.replace(' ', "").to_ascii_uppercase();
    if matches!(text.as_str(), "ATI" | "ATDP" | "ATDPN" | "ATRV" | "AT@1" | "03" | "07" | "0A") {
        return Some(text);
    }
    if !text.bytes().all(|b| b.is_ascii_hexdigit()) { return None; }
    match (text.get(..2)?, text.len()) {
        ("01" | "06" | "09" | "21", 4) | ("02" | "22", 6) => Some(text),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_single_reads_only() {
        for sample in ["01 0c", "22 F1 90", "020C00", "03", "at rv"] {
            assert!(diagnostic_read(sample).is_some());
        }
        for sample in ["", "04", "010C\r04", "ATE0", "010C\n", "22", "010C04", "2e123400", "ATZ"] {
            assert!(diagnostic_read(sample).is_none());
        }
    }
}
