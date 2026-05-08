//! Parse a **smallermixtral_32**-style export directory: a protobuf IR (`graph.pb` or `graph_moe_32.pb`)
//! plus optional address-reader sidecars `NNN.hex` and `NNN_metadata.hex` (see [`AddressReader`](crate::hwsim::graph::nodes::AddressReader) file naming in `nodes.rs`).
//!
//! Typical layout (checked-in example: `examples/moe_8_expert_resource_sharing/`):
//! - `graph.pb` — compiled graph (same loader as `mixtral_moe_graph`)
//! - `2.hex`, `2_metadata.hex`, `62.hex`, `62_metadata.hex`, …
//! - optional `*.svg` — ignored by this parser (listed for visibility only)
//!
//! To generate **fresh `.dot` files** from an export directory’s `graph.pb`, use
//! [`emit_mixtral_dots_from_export_dir`] or the `emit_mixtral_export_dots` binary.

use std::fs;
use std::path::{Path, PathBuf};

use crate::simple_step_perf_parser::load_graph_before_downtile_with_groups;

/// One `file_path_id` tensor sidecar next to a protobuf export.
#[derive(Debug, Clone)]
pub struct HexSidecar {
    pub file_path_id: usize,
    pub data_path: PathBuf,
    pub metadata_path: PathBuf,
    /// Raw bytes from concatenated hex lines in `NNN.hex`.
    pub data_bytes: Vec<u8>,
    /// One `u32` per non-empty line in `NNN_metadata.hex` (hex word, big-endian text).
    pub metadata_words: Vec<u32>,
}

/// Result of loading [`HexSidecar`] files under a directory.
#[derive(Debug, Clone)]
pub struct ParsedHexBundle {
    pub sidecars: Vec<HexSidecar>,
}

/// Full parse of an export folder: protobuf IR + hex sidecars.
#[derive(Debug, Clone)]
pub struct ParsedSmallermixtralExport {
    pub directory: PathBuf,
    pub graph_pb: PathBuf,
    pub ir_node_count: usize,
    pub op_groups: std::collections::HashMap<u32, u32>,
    pub hex: ParsedHexBundle,
    /// Other files in the directory (names only), e.g. `.svg`.
    pub other_files: Vec<String>,
}

/// Decode a `.hex` file: each line is an even-length hex string; all lines are concatenated into bytes.
pub fn decode_hex_data_file(path: &Path) -> Result<Vec<u8>, String> {
    let s = fs::read_to_string(path).map_err(|e| format!("read {}: {e}", path.display()))?;
    decode_hex_lines(&s)
}

fn decode_hex_lines(text: &str) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if line.len() % 2 != 0 {
            return Err(format!("odd hex line length in data hex: {line:?}"));
        }
        for i in (0..line.len()).step_by(2) {
            let b = u8::from_str_radix(&line[i..i + 2], 16)
                .map_err(|e| format!("invalid hex pair in {line:?}: {e}"))?;
            out.push(b);
        }
    }
    Ok(out)
}

/// Parse `NNN_metadata.hex`: one 8-hex-digit word per line → `u32` (common in this codebase’s exports).
pub fn decode_metadata_hex_file(path: &Path) -> Result<Vec<u32>, String> {
    let s = fs::read_to_string(path).map_err(|e| format!("read {}: {e}", path.display()))?;
    let mut words = Vec::new();
    for line in s.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let v = u32::from_str_radix(line, 16)
            .map_err(|e| format!("metadata line {line:?}: {e}"))?;
        words.push(v);
    }
    Ok(words)
}

/// Find `graph.pb` or `graph_moe_32.pb`, else the lexicographically first `*.pb` in `dir`.
pub fn resolve_graph_pb_in_dir(dir: &Path) -> Result<PathBuf, String> {
    let mut pb_files: Vec<PathBuf> = Vec::new();
    for ent in fs::read_dir(dir).map_err(|e| format!("read_dir {}: {e}", dir.display()))? {
        let ent = ent.map_err(|e| e.to_string())?;
        let p = ent.path();
        if p.extension().and_then(|x| x.to_str()) == Some("pb") {
            pb_files.push(p);
        }
    }
    if pb_files.is_empty() {
        return Err(format!("no .pb file in {}", dir.display()));
    }
    pb_files.sort_by(|a, b| a.file_name().cmp(&b.file_name()));
    for prefer in ["graph.pb", "graph_moe_32.pb"] {
        if let Some(p) = pb_files.iter().find(|p| p.file_name().and_then(|s| s.to_str()) == Some(prefer)) {
            return Ok(p.clone());
        }
    }
    Ok(pb_files[0].clone())
}

/// Discover `NNN.hex` + `NNN_metadata.hex` pairs (`NNN` is numeric).
pub fn discover_hex_sidecars(dir: &Path) -> Result<Vec<(usize, PathBuf, PathBuf)>, String> {
    let mut pairs = Vec::new();
    for ent in fs::read_dir(dir).map_err(|e| format!("read_dir {}: {e}", dir.display()))? {
        let ent = ent.map_err(|e| e.to_string())?;
        let path = ent.path();
        let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
        if !name.ends_with(".hex") || name.ends_with("_metadata.hex") {
            continue;
        }
        let stem = name
            .strip_suffix(".hex")
            .ok_or_else(|| format!("unexpected .hex name: {name}"))?;
        if stem.contains('_') {
            continue;
        }
        let id: usize = stem
            .parse()
            .map_err(|_| format!("expected numeric stem for {name}"))?;
        let meta = dir.join(format!("{stem}_metadata.hex"));
        if !meta.is_file() {
            continue;
        }
        pairs.push((id, path, meta));
    }
    pairs.sort_by_key(|(id, _, _)| *id);
    Ok(pairs)
}

/// Load all discovered hex pairs under `dir`.
pub fn load_hex_bundle(dir: &Path) -> Result<ParsedHexBundle, String> {
    let mut sidecars = Vec::new();
    for (file_path_id, data_path, metadata_path) in discover_hex_sidecars(dir)? {
        let data_bytes = decode_hex_data_file(&data_path)?;
        let metadata_words = decode_metadata_hex_file(&metadata_path)?;
        sidecars.push(HexSidecar {
            file_path_id,
            data_path,
            metadata_path,
            data_bytes,
            metadata_words,
        });
    }
    Ok(ParsedHexBundle { sidecars })
}

fn list_other_files(dir: &Path) -> Result<Vec<String>, String> {
    let mut names = Vec::new();
    for ent in fs::read_dir(dir).map_err(|e| e.to_string())? {
        let ent = ent.map_err(|e| e.to_string())?;
        let p = ent.path();
        let ext = p.extension().and_then(|s| s.to_str()).unwrap_or("");
        if ext == "pb" || ext == "hex" {
            continue;
        }
        if let Some(n) = p.file_name().and_then(|s| s.to_str()) {
            names.push(n.to_string());
        }
    }
    names.sort();
    Ok(names)
}

/// Load protobuf IR and hex sidecars from a smallermixtral-style export directory.
pub fn parse_smallermixtral_export_directory(dir: &Path) -> Result<ParsedSmallermixtralExport, String> {
    let directory = dir.to_path_buf();
    let graph_pb = resolve_graph_pb_in_dir(dir)?;
    let (nodes, op_groups) = load_graph_before_downtile_with_groups(graph_pb.to_str().ok_or("utf8 path")?);
    let ir_node_count = nodes.len();
    let hex = load_hex_bundle(dir)?;
    let other_files = list_other_files(dir)?;
    Ok(ParsedSmallermixtralExport {
        directory,
        graph_pb,
        ir_node_count,
        op_groups,
        hex,
        other_files,
    })
}

/// Print a human-readable report to stdout (used by the `parse_smallermixtral_export` binary).
pub fn print_export_report(r: &ParsedSmallermixtralExport) {
    println!("Directory: {}", r.directory.display());
    println!("Graph PB:  {}", r.graph_pb.display());
    println!("IR nodes:  {}", r.ir_node_count);
    println!("Proto op_groups entries: {}", r.op_groups.len());
    if !r.other_files.is_empty() {
        println!("Other files: {}", r.other_files.join(", "));
    }
    println!("Hex sidecars: {}", r.hex.sidecars.len());
    for s in &r.hex.sidecars {
        println!(
            "  file_path_id={}  data_bytes={}  metadata_words={}  {}",
            s.file_path_id,
            s.data_bytes.len(),
            s.metadata_words.len(),
            s.data_path.display()
        );
        if !s.metadata_words.is_empty() {
            let preview: Vec<String> = s.metadata_words.iter().take(8).map(|w| format!("{w:#x}")).collect();
            println!("    metadata[0..{}]: {}", preview.len(), preview.join(", "));
        }
    }
}

/// Paths and node counts after writing DOTs with [`emit_mixtral_dots_from_export_dir`].
#[derive(Debug, Clone)]
pub struct EmitMixtralDotsResult {
    pub graph_pb: PathBuf,
    pub pre_downtile_dot: PathBuf,
    pub pre_downtile_phases_dot: PathBuf,
    /// Present when downtile + post-passes completed (same names as in-repo examples).
    pub post_passes_dot: Option<PathBuf>,
    pub post_passes_phases_dot: Option<PathBuf>,
    pub nodes_pre_downtile: usize,
    pub nodes_post_passes: Option<usize>,
    /// Set when the post-pipeline panics or fails (e.g. unsupported shape in downtiler).
    pub post_passes_error: Option<String>,
}

/// Write Graphviz `.dot` files next to the resolved `graph.pb` / `graph_moe_32.pb`:
/// always `graph_pre_downtile.dot` and `graph_pre_downtile_phases.dot`;
/// when possible, also `graph_p1_post_passes.dot` and `graph_p1_post_passes_phases.dot`
/// (same pipeline as [`crate::mixtral_moe_graph`]). Differently compiled graphs may not
/// downtile — then post files are omitted and [`EmitMixtralDotsResult::post_passes_error`] is set.
pub fn emit_mixtral_dots_from_export_dir(
    export_dir: &Path,
    only_struct_names: bool,
) -> Result<EmitMixtralDotsResult, String> {
    let graph_pb = resolve_graph_pb_in_dir(export_dir)?;
    let pb = graph_pb
        .to_str()
        .ok_or_else(|| format!("graph path must be UTF-8: {}", graph_pb.display()))?;
    let pre_downtile_dot = export_dir.join("graph_pre_downtile.dot");
    let pre_downtile_phases_dot = export_dir.join("graph_pre_downtile_phases.dot");
    let post_passes_dot = export_dir.join("graph_p1_post_passes.dot");
    let post_passes_phases_dot = export_dir.join("graph_p1_post_passes_phases.dot");

    let pre = pre_downtile_dot
        .to_str()
        .ok_or("graph_pre_downtile.dot path utf-8")?;
    let pre_ph = pre_downtile_phases_dot
        .to_str()
        .ok_or("graph_pre_downtile_phases.dot path utf-8")?;
    let post = post_passes_dot
        .to_str()
        .ok_or("graph_p1_post_passes.dot path utf-8")?;
    let post_ph = post_passes_phases_dot
        .to_str()
        .ok_or("graph_p1_post_passes_phases.dot path utf-8")?;

    let nodes_pre_downtile =
        crate::mixtral_moe_graph::write_pre_downtile_dot(pb, pre, only_struct_names);
    let _ = crate::mixtral_moe_graph::write_pre_downtile_dot_phases(pb, pre_ph, only_struct_names);

    let post_run = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        crate::mixtral_moe_graph::write_post_passes_dot(
            pb,
            post,
            post_ph,
            16,
            1,
            only_struct_names,
            true,
            true,
        )
    }));

    match post_run {
        Ok(n) => Ok(EmitMixtralDotsResult {
            graph_pb,
            pre_downtile_dot,
            pre_downtile_phases_dot,
            post_passes_dot: Some(post_passes_dot),
            post_passes_phases_dot: Some(post_passes_phases_dot),
            nodes_pre_downtile,
            nodes_post_passes: Some(n),
            post_passes_error: None,
        }),
        Err(e) => {
            let msg = match e.downcast::<String>() {
                Ok(s) => *s,
                Err(e) => match e.downcast::<&'static str>() {
                    Ok(s) => (*s).to_string(),
                    Err(_) => "downtile/post-passes panicked (this graph may need downtiler fixes; pre-downtile DOTs are still valid). Try RUST_BACKTRACE=1".to_string(),
                },
            };
            Ok(EmitMixtralDotsResult {
                graph_pb,
                pre_downtile_dot,
                pre_downtile_phases_dot,
                post_passes_dot: None,
                post_passes_phases_dot: None,
                nodes_pre_downtile,
                nodes_post_passes: None,
                post_passes_error: Some(msg),
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn example_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("examples/smallermixtral_32")
    }

    #[test]
    fn load_hex_sidecars_from_example_dir() {
        let dir = example_dir();
        if !dir.join("2.hex").is_file() || !dir.join("2_metadata.hex").is_file() {
            return;
        }
        let b = load_hex_bundle(&dir).expect("hex bundle");
        assert!(!b.sidecars.is_empty());
        let s = &b.sidecars[0];
        assert!(!s.data_bytes.is_empty());
        assert!(!s.metadata_words.is_empty());
    }

    /// Loads protobuf + IR; may link heavy parsers — run with `cargo test full_export_parse -- --ignored`.
    #[test]
    #[ignore]
    fn full_export_parse_example_pb() {
        let dir = example_dir();
        let r = parse_smallermixtral_export_directory(&dir).expect("parse");
        assert!(r.ir_node_count > 0);
    }
}
