//! Optional simulation trace: channel traffic and graph export helpers.
//!
//! ## Environment
//! - `HWSIM_DF_TRACE=1` or `text` — human-readable line per [`crate::hwsim::hwsim_df::operators::helpers::enqueue_now`].
//! - `HWSIM_DF_TRACE=jsonl` — one JSON object per line (see repo `tools/visualize_df_sim.py`).
//! - Error lines use `"dir":"error"` with optional `graph_node_id` (matches graph JSON) for viz.

use std::{
    io::Write,
    str::FromStr,
    sync::{Mutex, OnceLock},
};

use serde_json::json;

use dam::channel::ChannelID;

use crate::hwsim::hwsim_df::data::Message;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DfTraceMode {
    Off,
    Text,
    Jsonl,
}

static TRACE_MODE: OnceLock<DfTraceMode> = OnceLock::new();
static TRACE_FILE: OnceLock<Option<String>> = OnceLock::new();
static TRACE_FILE_MX: Mutex<()> = Mutex::new(());

fn trace_mode() -> DfTraceMode {
    *TRACE_MODE.get_or_init(|| {
        let Ok(v) = std::env::var("HWSIM_DF_TRACE") else {
            return DfTraceMode::Off;
        };
        let v = v.trim();
        if v.is_empty() || v == "0" {
            return DfTraceMode::Off;
        }
        match v.to_ascii_lowercase().as_str() {
            "1" | "true" | "yes" | "text" => DfTraceMode::Text,
            "jsonl" => DfTraceMode::Jsonl,
            _ => DfTraceMode::Text,
        }
    })
}

fn trace_file_path() -> Option<&'static str> {
    TRACE_FILE
        .get_or_init(|| std::env::var("HWSIM_DF_TRACE_FILE").ok().filter(|s| !s.trim().is_empty()))
        .as_deref()
}

/// Numeric DAM channel index for logs / graph JSON (stable for one run).
pub fn dam_channel_index(ch: ChannelID) -> u64 {
    let s = format!("{}", ch);
    if let Some(i) = s.strip_prefix("Channel(").and_then(|r| r.strip_suffix(')')) {
        if let Ok(n) = u64::from_str(i) {
            return n;
        }
    }
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    ch.hash(&mut h);
    h.finish()
}

/// Tile payload as JSON string: fixed `0x` + 32 lowercase hex digits (128-bit).
fn tile_data_hex_json(data: u128) -> String {
    format!("\"0x{:032x}\"", data)
}

fn message_json_summary(m: &Message) -> String {
    match m {
        Message::Tile(t) => format!(
            r#"{{"kind":"Tile","st":{},"t_st":{},"end":{},"data":{}}}"#,
            t.st,
            t.t_st,
            t.end,
            tile_data_hex_json(t.tile.data)
        ),
        Message::Ref(r) => format!(
            r#"{{"kind":"Ref","id":{},"st":{},"t_st":{},"stop":{},"end":{},"dealloc":{}}}"#,
            r.id, r.st, r.t_st, r.stop, r.end, r.dealloc
        ),
        Message::End => r#"{"kind":"End"}"#.to_string(),
    }
}

fn message_text_summary(m: &Message) -> String {
    match m {
        Message::Tile(t) => format!(
            "Tile(st={},end={},data=0x{:032x})",
            t.st, t.end, t.tile.data
        ),
        Message::Ref(r) => format!(
            "Ref(id={},st={},stop={},end={},dealloc={})",
            r.id, r.st, r.stop, r.end, r.dealloc
        ),
        Message::End => "End".to_string(),
    }
}

fn emit_line(line: &str) {
    let _lk = TRACE_FILE_MX.lock().unwrap();
    if let Some(path) = trace_file_path() {
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
            let _ = writeln!(f, "{}", line);
            let _ = f.flush();
        }
    }
    eprintln!("{}", line);
}

/// Simulation-time error marker for DF trace / HTML viz (`dir: "error"`).
///
/// No-op when tracing is off. When JSONL tracing is on, emits one line before a possible panic.
pub fn trace_df_error(tick: u64, graph_node_id: Option<u64>, code: &str, detail: &str) {
    let mode = trace_mode();
    if mode == DfTraceMode::Off {
        return;
    }
    match mode {
        DfTraceMode::Text => {
            let line = format!(
                "[hwsim-df-trace] tick={} ERROR code={} graph_node_id={:?} {}",
                tick, code, graph_node_id, detail
            );
            emit_line(&line);
        }
        DfTraceMode::Jsonl => {
            let line = serde_json::to_string(&json!({
                "tick": tick,
                "dir": "error",
                "code": code,
                "detail": detail,
                "graph_node_id": graph_node_id,
            }))
            .unwrap_or_else(|_| "{}".into());
            emit_line(&line);
        }
        DfTraceMode::Off => {}
    }
}

/// Called from [`super::helpers::enqueue_now`] for every token sent on a channel.
pub fn trace_channel_send(tick: u64, ch: ChannelID, msg: &Message) {
    let mode = trace_mode();
    if mode == DfTraceMode::Off {
        return;
    }
    let cid = dam_channel_index(ch);
    match mode {
        DfTraceMode::Text => {
            let line = format!(
                "[hwsim-df-trace] tick={} ch={} ({}) send {}",
                tick,
                cid,
                ch,
                message_text_summary(msg)
            );
            emit_line(&line);
        }
        DfTraceMode::Jsonl => {
            let line = format!(
                r#"{{"tick":{},"dir":"send","ch":{},"msg":{}}}"#,
                tick,
                cid,
                message_json_summary(msg)
            );
            emit_line(&line);
        }
        DfTraceMode::Off => {}
    }
}
