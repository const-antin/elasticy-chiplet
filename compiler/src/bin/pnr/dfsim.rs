use std::env;
use std::path::PathBuf;
use std::process;

/// Advisory queue-depth override; this does not model physical transport queues.
fn parse_channel_capacity(value: Option<&str>, default: usize) -> Result<usize, String> {
    match value {
        None => Ok(default),
        Some(text) => text.trim().parse::<usize>().ok().filter(|n| *n > 0)
            .ok_or_else(|| format!("HWSIM_DF_CHANNEL_CAPACITY must be a positive integer, got {text:?}")),
    }
}

pub fn dfsim_real_hex_enabled() -> bool {
    env::var("HWSIM_DFSIM_REAL_HEX")
        .map(|v| {
            let t = v.trim();
            !t.is_empty() && t != "0" && !t.eq_ignore_ascii_case("false")
        })
        .unwrap_or(false)
}

fn static_dims(dims: &[compiler::compiler::graph::tile::SymTileDim]) -> Vec<Option<usize>> {
    dims.iter().map(|d| match d { compiler::compiler::graph::tile::SymTileDim::Static(n)=>Some(*n), _=>None }).collect()
}

fn build_reader_hex_plan(
    graph: &[Box<dyn compiler::compiler::graph::nodes::Node>],
    dyn_extent: usize,
) -> Vec<serde_json::Value> {
    let mut plan: Vec<serde_json::Value> = graph
        .iter()
        .filter_map(|n| {
            if let Some(ar) = n
                .as_any()
                .downcast_ref::<compiler::compiler::graph::nodes::AddressReader>()
            {
                let walk_shape = ar.out_shape_tiled.as_slice();
                return Some(serde_json::json!({
                    "file_path_id": ar.file_path_id,
                    "total_tiles": compiler::compiler::df::operators::linear_address_reader_tile_count(
                        walk_shape,
                        dyn_extent,
                    ),
                    "reader_kind": "address_reader",
                    "out_shape_tiled": static_dims(&ar.out_shape_tiled),
                    "stride_tiled": static_dims(&ar.stride_tiled),
                    "par_offset": ar.par_offset,
                    "transposed_read": ar.transposed_read,
                }));
            }
            let sg = n
                .as_any()
                .downcast_ref::<compiler::compiler::graph::nodes::SelectGen>()?;
            let shape = sg.tensor_shape_tiled.as_ref()?;
            let reader_kind = if sg.is_meta { "metadata_gen" } else { "select_gen" };
            Some(serde_json::json!({
                "file_path_id": sg.file_path_id,
                "total_tiles": compiler::compiler::df::operators::linear_address_reader_tile_count(
                    shape,
                    dyn_extent,
                ),
                "reader_kind": reader_kind,
            }))
        })
        .collect();
    plan.sort_by_key(|e| e["file_path_id"].as_u64().unwrap_or(0));
    plan
}

/// Emit the input-file plan independently of the optional dataflow simulator.
/// Hardware encoding needs the current graph's readers even when dfsim cannot
/// attach one of that graph's operators.
pub fn write_reader_hex_plan(
    pb_file: &str,
    graph: &[Box<dyn compiler::compiler::graph::nodes::Node>],
) {
    let dyn_extent =
        compiler::compiler::passes::prepack_df_sim::PrepackDfSimConfig::default()
            .reader_dynamic_extent;
    let pb_parent = std::path::Path::new(pb_file)
        .parent()
        .expect("pb file must have a parent directory");
    let plan = build_reader_hex_plan(graph, dyn_extent);
    let plan_path = pb_parent.join("dfsim_reader_hex_plan.json");
    let plan_json = serde_json::to_string_pretty(&plan)
        .unwrap_or_else(|e| panic!("dfsim_reader_hex_plan json: {e}"));
    std::fs::write(&plan_path, &plan_json)
        .unwrap_or_else(|e| panic!("write {}: {e}", plan_path.display()));
    println!("Wrote reader hex plan → {} ({} readers)", plan_path.display(), plan.len());
}

fn dfsim_uses_bluesim() -> bool {
    matches!(
        env::var("HWSIM_DFSIM_BACKEND").as_deref(),
        Ok("bluesim" | "hardware")
    )
}

pub fn run_dfsim_only(
    pb_file: &str,
    graph: &[Box<dyn compiler::compiler::graph::nodes::Node>],
    hardware_tile_size: usize,
) {
    if dfsim_uses_bluesim() {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("CARGO_MANIFEST_DIR must have parent (workspace root)")
            .to_path_buf();
        let directory = env::var_os("HWSIM_OPERATOR_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(pb_file)
                    .parent()
                    .unwrap()
                    .join("operator-dfsim")
            });
        compiler::compiler::passes::config_gen::operator_dfsim::export(graph, &directory, hardware_tile_size)
            .unwrap_or_else(|e| {
                eprintln!("Hardware dfsim: {e}");
                process::exit(1)
            });
        if env::var("HWSIM_OPERATOR_EXPORT_ONLY").as_deref() == Ok("1") {
            return;
        }
        let status = std::process::Command::new(
            env::var("PYTHON").unwrap_or_else(|_| "python3".into()),
        )
        .arg(root.join("hardware/sim/operators/run.py"))
        .arg(directory.join("graph.json"))
        .arg("--data-dir")
        .arg(PathBuf::from(pb_file).parent().unwrap())
        .status()
        .expect("launch hardware operator dfsim");
        if !status.success() {
            process::exit(status.code().unwrap_or(1));
        }
        return;
    }
    println!("\n--- Pre-pack dataflow simulation (dfsim-only mode) ---");
    let pb_parent = std::path::Path::new(pb_file)
        .parent()
        .expect("pb file must have a parent directory");
    let plan_path = pb_parent.join("dfsim_reader_hex_plan.json");
    let real_hex = dfsim_real_hex_enabled();

    let workspace_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("CARGO_MANIFEST_DIR must have parent (workspace root)")
        .to_path_buf();
    let emit_script = workspace_root.join("scripts").join("emit_dfsim_reader_hex.py");
    let py = env::var("PYTHON").unwrap_or_else(|_| "python3".into());
    let mut emit_cmd = std::process::Command::new(&py);
    emit_cmd
        .arg(&emit_script)
        .arg("--out-dir")
        .arg(pb_parent.as_os_str())
        .arg("--pb")
        .arg(pb_file)
        .arg("--plan")
        .arg(&plan_path);
    if real_hex {
        // Tensor readers default to random data unless explicitly requested.
        emit_cmd.arg("--from-npy");
        println!("emit_dfsim_reader_hex: loading compile-time .npy sidecars");
    } else {
        emit_cmd.arg("--random");
    }
    let st = emit_cmd
        .status()
        .unwrap_or_else(|e| panic!("spawn emit_dfsim_reader_hex.py: {e}"));
    if !st.success() {
        eprintln!("emit_dfsim_reader_hex.py failed: {st}");
        process::exit(1);
    }

    let reader_hex_base_dir =
        std::path::Path::new(pb_file).parent().map(|p| p.to_path_buf());
    let defaults = compiler::compiler::passes::prepack_df_sim::PrepackDfSimConfig::default();
    let override_value = env::var("HWSIM_DF_CHANNEL_CAPACITY").ok();
    let channel_capacity = parse_channel_capacity(override_value.as_deref(), defaults.channel_capacity)
        .unwrap_or_else(|error| { eprintln!("{error}"); process::exit(1) });
    println!("DF sim: graph channel capacity = {channel_capacity}");
    let cfg = compiler::compiler::passes::prepack_df_sim::PrepackDfSimConfig {
        reader_hex_base_dir,
        hardware_tile_size: Some(hardware_tile_size),
        channel_capacity,
        ..defaults
    };
    let mut pb = dam::simulation::ProgramBuilder::default();
    match compiler::compiler::passes::prepack_df_sim::attach_prepack_df_simulation(
        &mut pb,
        &graph,
        cfg,
    ) {
        Ok(()) => {
            println!("DF sim: attached {} DAM contexts", pb.num_children());
            match compiler::compiler::passes::prepack_df_sim::run_prepack_df_simulation(pb) {
                Ok(cycles) => println!("DF sim: elapsed cycles = {:?}", cycles),
                Err(e) => {
                    eprintln!("DF sim run failed: {:?}", e);
                    process::exit(1);
                }
            }
        }
        Err(e) => {
            eprintln!("DF sim attach failed: {}", e);
            process::exit(1);
        }
    }
}

pub fn run_dfsim_subprocess(pb_file: &str, out_dir: &str) -> Option<String> {
    println!("\n--- Pre-pack dataflow simulation (subprocess) ---");
    let exe = std::env::current_exe().expect("cannot determine pnr executable path");
    let hardware = dfsim_uses_bluesim();
    let timeout_secs: u64 = std::env::var("HWSIM_DF_SIM_TIMEOUT_SECS")
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(if hardware { 600 } else { 15 });

    let mut child = std::process::Command::new(&exe)
        .args([
            "--pb", pb_file,
            "--out-dir", out_dir,
            "--dfsim-only",
        ])
        .env("HWSIM_DF_SIM_TIMEOUT_SECS", timeout_secs.to_string())
        .spawn()
        .expect("failed to spawn dfsim subprocess");

    let soft_deadline: Option<std::time::Duration> = if hardware || timeout_secs == 0 {
        None
    } else {
        Some(std::time::Duration::from_secs(timeout_secs.saturating_add(5)))
    };
    let start = std::time::Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break Some(s),
            Ok(None) => {
                if soft_deadline.is_some_and(|dl| start.elapsed() > dl) {
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
                std::thread::sleep(std::time::Duration::from_millis(200));
            }
            Err(e) => {
                eprintln!("dfsim subprocess error: {e}");
                break None;
            }
        }
    };

    let elapsed = start.elapsed();
    let msg = match status {
        Some(s) if s.success() => {
            format!("DF sim subprocess finished in {:.1}s (exit 0)", elapsed.as_secs_f64())
        }
        Some(s) => {
            format!("DF sim subprocess exited with {} in {:.1}s", s, elapsed.as_secs_f64())
        }
        None => {
            format!("DF sim subprocess killed after {:.1}s soft deadline", elapsed.as_secs_f64())
        }
    };
    println!("{msg}");
    Some(msg)
}

#[cfg(test)]
mod tests {
    #[test]
    fn channel_capacity_override_keeps_default_and_rejects_invalid_depths() {
        assert_eq!(super::parse_channel_capacity(None, 4096), Ok(4096));
        assert_eq!(super::parse_channel_capacity(Some(" 16 "), 4096), Ok(16));
        assert_eq!(super::parse_channel_capacity(Some("1"), 4096), Ok(1));
        for value in ["0", "", "-2", "3.5", "sixteen", "999999999999999999999999999999"] {
            assert!(super::parse_channel_capacity(Some(value), 4096).is_err(), "{value:?}");
        }
    }

    use dam::channel::ChannelID;
    use compiler::compiler::graph::nodes::{AddressReader, Broadcast, Node, SelectGen};
    use compiler::compiler::graph::tile::SymTileDim;
    use compiler::compiler::scalar::Scalar;

    #[test]
    fn reader_hex_plan_skips_unrelated_graph_nodes() {
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(Broadcast::new(ChannelID::new(), vec![ChannelID::new()])),
            Box::new(SelectGen::new_with_tile_size(
                ChannelID::new(),
                9,
                tile.clone(),
                vec![SymTileDim::Static(2), SymTileDim::Static(3)],
                false,
            )),
            Box::new(SelectGen::new_with_tile_size(
                ChannelID::new(),
                10,
                tile.clone(),
                vec![SymTileDim::Static(4)],
                true,
            )),
            Box::new(AddressReader::new_with_tile_size(
                ChannelID::new(),
                4,
                tile,
                vec![SymTileDim::Static(5)],
                vec![SymTileDim::Static(5)],
                vec![SymTileDim::Static(5)],
                false,
                Scalar::FP32(0.0),
            )),
        ];

        let plan = super::build_reader_hex_plan(&graph, 8);

        assert_eq!(
            plan,
            vec![
                serde_json::json!({
                    "file_path_id": 4,
                    "total_tiles": 5,
                    "reader_kind": "address_reader",
                    "out_shape_tiled": [5], "stride_tiled": [5],
                    "par_offset": 0, "transposed_read": false,
                }),
                serde_json::json!({
                    "file_path_id": 9,
                    "total_tiles": 6,
                    "reader_kind": "select_gen",
                }),
                serde_json::json!({
                    "file_path_id": 10,
                    "total_tiles": 4,
                    "reader_kind": "metadata_gen",
                }),
            ]
        );
    }
}
