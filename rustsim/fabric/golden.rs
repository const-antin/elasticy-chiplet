//! Golden-output comparator.
//!
//! BSV reference output is captured by `golden/run_bsv.sh` into
//! `rust-sim/golden/<name>.golden`. These helpers load a golden file, extract
//! the meaningful `$display` lines, and parse a cycle count, so Rust
//! integration tests can compare their produced stream + cycle count against
//! the BSV reference.

use std::path::PathBuf;

/// Absolute path to the `rust-sim/golden/` directory.
pub fn golden_dir() -> PathBuf {
    // CARGO_MANIFEST_DIR = rust-sim/elasticy
    let mut p = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    p.pop(); // rust-sim
    p.push("golden");
    p
}

/// Load the raw golden text for `name`, or `None` if it has not been captured.
pub fn load(name: &str) -> Option<String> {
    let mut p = golden_dir();
    p.push(format!("{name}.golden"));
    std::fs::read_to_string(p).ok()
}

/// Load the recorded BSV exit code for `name`, if captured.
pub fn exit_code(name: &str) -> Option<i32> {
    let mut p = golden_dir();
    p.push(format!("{name}.exit"));
    std::fs::read_to_string(p).ok()?.trim().parse().ok()
}

/// Extract the lines beginning with `prefix` (e.g. a Printer tag) with the
/// prefix stripped, in order. Useful when a test emits a tagged data stream.
pub fn tagged_lines(text: &str, prefix: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| l.trim().strip_prefix(prefix).map(|s| s.trim().to_string()))
        .collect()
}

/// Parse a cycle count from a line like `... cycles: 1234` or `Total cycles 1234`.
pub fn parse_cycle_count(text: &str) -> Option<u64> {
    for line in text.lines() {
        let lower = line.to_lowercase();
        if let Some(idx) = lower.find("cycle") {
            // Take the first integer that appears after the word "cycle".
            let rest = &line[idx..];
            let mut num = String::new();
            for ch in rest.chars() {
                if ch.is_ascii_digit() {
                    num.push(ch);
                } else if !num.is_empty() {
                    break;
                }
            }
            if let Ok(v) = num.parse() {
                return Some(v);
            }
        }
    }
    None
}

/// Assert two cycle counts are within `tolerance` fraction of each other
/// (returns true on match). Used where the FIFO-added latency is bounded.
pub fn cycles_close(rust: u64, bsv: u64, tolerance: f64) -> bool {
    if bsv == 0 {
        return rust == 0;
    }
    let diff = (rust as f64 - bsv as f64).abs();
    diff / (bsv as f64) <= tolerance
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cycle_count() {
        assert_eq!(parse_cycle_count("Total cycles: 4242"), Some(4242));
        assert_eq!(parse_cycle_count("[cycle 17] foo"), Some(17));
        assert_eq!(parse_cycle_count("no number here"), None);
    }

    #[test]
    fn extracts_tagged_lines() {
        let text = "PRINT: 1\nnoise\nPRINT: 2\n";
        assert_eq!(tagged_lines(text, "PRINT:"), vec!["1", "2"]);
    }

    #[test]
    fn cycle_tolerance() {
        assert!(cycles_close(102, 100, 0.05));
        assert!(!cycles_close(120, 100, 0.05));
    }
}
