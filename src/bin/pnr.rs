//! CLI: Place-and-route a STeP protobuf through the hwsim pipeline.
//!
//! ```text
//! cargo run --bin pnr -- --pb input.pb --out-dir ./output [--par-factor 1] [--dfsim]
//! ```
//!
//! Pipeline: load .pb → downtile → tree passes → pack → place → codegen (PackedConfigs.bsv)

use std::collections::HashMap;
use std::env;
use std::path::PathBuf;
use std::process;

use hwsim::hwsim::dot::graph_dot::DotGenerator;
use hwsim::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass,
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    eliminate_singleton_broadcast::EliminateSingletonBroadcastPass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    expand_systolic_array::ExpandSystolicArrayPass,
    fabric_capacity_check::FabricCapacityCheck,
    partition_to_tree::PartitionToTreePass,
    placer::{self, CgraFabric, TileType},
    push_transpose::PushTranspose,
    reassemble_to_tree::ReassembleToTreePass,
    throughput_ilses::ThroughputIsles,
};
use hwsim::phased_pnr::{
    apply_protobuf_colors, propagate_contexts, read_phases_from_pb,
    run_phased_placement,
};
use hwsim::simple_step_perf_parser::{
    ensure_port_safe, load_graph_before_downtile_with_groups_and_options, run_bluespec_codegen,
    run_packing, run_placement_with_fabric, write_packing_dot, write_packing_summary,
    GraphLoadOptions,
};

/// When set (e.g. by `run_flow.py --dfsim-real-hex`), dfsim emits `{id}.hex` from
/// compile-time `.npy` sidecars (including SelectGen multihot masks) instead of random f32.
fn dfsim_real_hex_enabled() -> bool {
    env::var("HWSIM_DFSIM_REAL_HEX")
        .map(|v| {
            let t = v.trim();
            !t.is_empty() && t != "0" && !t.eq_ignore_ascii_case("false")
        })
        .unwrap_or(false)
}

fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric {
    use TileType::*;
    let sw = Reserved;

    let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

    let fits = |nc: usize, nr: usize| -> bool {
        nc * nr >= need(CU)
            && nc * nr >= need(MMU)
            && nc * (2 * nr + 1) >= need(PMU) + need(MU)
            && 2 * nc + nr >= need(IO)
    };

    let mut n_cols = 4usize;
    let mut n_row_pairs = 4usize;
    while !fits(n_cols, n_row_pairs) {
        if n_row_pairs <= n_cols {
            n_row_pairs += 1;
        } else {
            n_cols += 1;
        }
    }

    let width = 1 + 2 * n_cols;

    let mut top_io = vec![sw; width];
    for c in 0..n_cols {
        top_io[1 + 2 * c] = IO;
    }

    let mut bot_io = vec![sw; width];
    for c in 0..n_cols {
        let base = 1 + 2 * c;
        bot_io[base] = IO;
        bot_io[base + 1] = PMU;
    }

    let mut grid = vec![top_io];
    for _ in 0..n_row_pairs {
        let mut row_a = vec![IO; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_a[base] = MMU;
            row_a[base + 1] = PMU;
        }
        let mut row_b = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_b[base] = PMU;
            row_b[base + 1] = CU;
        }
        grid.push(row_a);
        grid.push(row_b);
    }
    grid.push(bot_io);

    let fabric = CgraFabric::new(grid);
    let counts = fabric.type_counts();
    println!(
        "Auto-sized fabric: {}x{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
        fabric.rows(),
        fabric.cols(),
        counts.get(&CU).unwrap_or(&0),
        counts.get(&MMU).unwrap_or(&0),
        counts.get(&PMU).unwrap_or(&0),
        counts.get(&MU).unwrap_or(&0),
        counts.get(&IO).unwrap_or(&0),
    );
    fabric
}

fn run_pipeline(
    pb_file: &str,
    out_dir: &str,
    par_factor: Option<usize>,
    dfsim: bool,
    dfsim_only: bool,
    throughput_isles_dot: bool,
    check_fabric_only: bool,
    skip_fabric_capacity_check: bool,
    auto_size_fabric: bool,
) {
    // Auto-detect phases from the .pb. When present we route through the
    // phased PnR pipeline; otherwise we fall back to the monolithic one.
    // --dfsim-only is intentionally NOT routed through phased mode: dfsim
    // runs the unified post-downtile graph regardless of phase splits
    // (data dependencies between phases naturally serialize the trace).
    let phases = read_phases_from_pb(pb_file);
    // TEMP: HWSIM_FLAT forces the monolithic (flat, single-phase) path even
    // when the .pb declares phases — skips phase splitting AND the
    // phase-boundary rank-3 Bufferize insertion. Used to test whether the
    // phasing machinery is the deadlock culprit.
    let force_flat = std::env::var_os("HWSIM_FLAT").is_some();
    if force_flat {
        println!("[pnr] HWSIM_FLAT set: forcing monolithic (flat) placement, ignoring {} phase(s)", phases.len());
    }
    // When flat is forced, drop phases so the monolithic path below treats the
    // graph as single-phase (no phase-boundary buffers, no per-phase capacity).
    let phases = if force_flat { Vec::new() } else { phases };
    if !phases.is_empty() && !dfsim_only {
        println!(
            "[pnr] detected {} phase(s) in {pb_file}: {:?}",
            phases.len(),
            phases.iter().map(|p| p.name.as_str()).collect::<Vec<_>>()
        );
        // None → honor per-node parallel_factor from the protobuf
        // (heterogeneous downtile, same as the dfsim path).
        run_phased_placement(
            pb_file,
            par_factor,
            &phases,
            GraphLoadOptions::default(),
            out_dir,
            check_fabric_only,
            skip_fabric_capacity_check,
        );
        return;
    }

    let hardware_tile_size = 16;
    let output_name = format!("{}/graph", out_dir);

    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    let par_label = match par_factor {
        Some(pf) => format!("{pf} (uniform override)"),
        None => "per-node (from protobuf)".to_string(),
    };
    println!("\n========================================");
    println!("PnR: {pb_file}  par_factor={par_label}  dfsim={dfsim}");
    println!("========================================");

    // Load. We use the `_with_groups` variant even in monolithic mode so
    // that `meta.context` reflects the protobuf `group_id` on every parsed
    // node; downstream consumers (e.g. `dfsim_graph.json`) can then group
    // by context, which lets the roofline partition work by phase even
    // when phases aren't being honored for placement.
    let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(
        pb_file,
        GraphLoadOptions::default(),
    );
    apply_protobuf_colors(&mut nodes, &op_groups);
    println!("Pre-downtile: {} nodes", nodes.len());

    // Gina can emit non-transposed matmuls; normalize them to MatmulT
    // (flipping the feeding AddressReader/AddressReaderRef to a transposed
    // physical read) before downtiling, which only supports MatmulT. No-op
    // for graphs with no plain Matmul nodes. Matches pb_pnr.rs.
    let nodes = PushTranspose::push_transpose(nodes);

    // Write parsed graph dot
    let parsed_dot = format!("{}/graph_parsed.dot", out_dir);
    DotGenerator::write_dot_graph(&nodes, None, &parsed_dot, false);
    println!("Wrote parsed graph → {parsed_dot}");

    if throughput_isles_dot {
        let isles = ThroughputIsles::run(&nodes);
        let annotations: HashMap<_, _> = isles
            .iter()
            .map(|(ch, g)| (*ch, format!("isle {}", g)))
            .collect();
        let path = format!("{}/graph_throughput_isles_pre_downtile.dot", out_dir);
        DotGenerator::write_dot_graph(&nodes, Some(&annotations), &path, false);
        println!("Wrote throughput-isles (pre-downtile) graph → {path}");
    }

    // Downtile: use per-node parallel_factor from protobuf unless overridden
    let mut graph = match par_factor {
        Some(pf) => Downtiler::downtile(nodes, hardware_tile_size, pf),
        None => Downtiler::downtile_heterogeneous(nodes, hardware_tile_size),
    };
    println!("Post-downtile: {} nodes", graph.len());

    // Cleanup passes
    graph = SiluToExpPass::run(graph);
    graph = ExpToTaylorPass::run(graph);
    let max_fan = 3;
    graph = PartitionToTreePass::run(graph, max_fan);
    graph = ReassembleToTreePass::run(graph, max_fan);
    graph = EagerMergeToTreePass::run(graph, 2);
    graph = BroadcastToTreePass::run(graph, max_fan);
    // Broadcast fan-out can end up with <= 1 live consumer after the tree
    // passes above (e.g. a branch that dead-ends). A Broadcast with one
    // output is a no-op passthrough that still costs a real tile and an
    // extra hop on hardware (mkBroadcast waits for ALL active ports before
    // accepting new input), so collapse those away. Runs last among the
    // Broadcast-shaping passes so it sees final liveness.
    graph = EliminateSingletonBroadcastPass::run(graph);
    // BFS-propagate `meta.context` from protobuf-coloured nodes to nodes
    // synthesized by downtile / tree passes so `dfsim_graph.json` carries
    // a per-node phase tag.
    propagate_contexts(&mut graph);
    println!("Post-passes: {} nodes", graph.len());

    // Pre-pack fabric capacity check. If the .pb declared phases (we only
    // reach this branch when `dfsim_only` forced us out of the phased
    // path), forward them so the check reports per-phase demand instead
    // of summing across phases — otherwise dfsim of any phased program
    // would always fail capacity even though the fabric is sized for
    // serial reconfiguration.
    if skip_fabric_capacity_check {
        println!("Skipping FabricCapacityCheck (--skip-fabric-capacity-check).");
    } else {
        let fabric_ref = placer::default_fabric();
        match FabricCapacityCheck::run_from_default_csv(&graph, &fabric_ref, &phases) {
            Ok(report) => report.print_summary(),
            Err(report) => {
                report.print_summary();
                eprintln!(
                    "FabricCapacityCheck FAILED: {} tile-type shortage(s) on default_fabric()",
                    report.shortages.len()
                );
                process::exit(1);
            }
        }
    }
    if check_fabric_only {
        println!("--check-fabric-only set; stopping after capacity check.");
        return;
    }

    // Write post-downtile graph dot
    let downtiled_dot = format!("{}/graph_downtiled.dot", out_dir);
    DotGenerator::write_dot_graph(&graph, None, &downtiled_dot, false);
    println!("Wrote downtiled graph → {downtiled_dot}");

    // --dfsim-only: run DAM simulation and exit (used by the subprocess path below).
    // process::exit in the DAM timeout is safe here because we ARE the subprocess.
    if dfsim_only {
        println!("\n--- Pre-pack dataflow simulation (dfsim-only mode) ---");
        let dyn_extent =
            hwsim::hwsim::passes::prepack_df_sim::PrepackDfSimConfig::default()
                .reader_dynamic_extent;
        let pb_parent = std::path::Path::new(pb_file)
            .parent()
            .expect("pb file must have a parent directory");
        let real_hex = dfsim_real_hex_enabled();
        let mut plan: Vec<serde_json::Value> = graph
            .iter()
            .filter_map(|n| {
                if let Some(ar) = n.as_any().downcast_ref::<hwsim::hwsim::graph::nodes::AddressReader>() {
                    let walk_shape = ar.out_shape_tiled.as_slice();
                    return Some(serde_json::json!({
                        "file_path_id": ar.file_path_id,
                        "total_tiles": hwsim::hwsim::hwsim_df::operators::linear_address_reader_tile_count(
                            walk_shape,
                            dyn_extent,
                        ),
                        "reader_kind": "address_reader",
                    }));
                }
                if !real_hex {
                    return None;
                }
                let sg = n.as_any().downcast_ref::<hwsim::hwsim::graph::nodes::SelectGen>()?;
                let shape = sg.tensor_shape_tiled.as_ref()?;
                Some(serde_json::json!({
                    "file_path_id": sg.file_path_id,
                    "total_tiles": hwsim::hwsim::hwsim_df::operators::linear_address_reader_tile_count(
                        shape,
                        dyn_extent,
                    ),
                    "reader_kind": "select_gen",
                }))
            })
            .collect();
        plan.sort_by_key(|e| e["file_path_id"].as_u64().unwrap_or(0));
        let plan_path = pb_parent.join("dfsim_reader_hex_plan.json");
        let plan_json = serde_json::to_string_pretty(&plan)
            .unwrap_or_else(|e| panic!("dfsim_reader_hex_plan json: {e}"));
        std::fs::write(&plan_path, &plan_json)
            .unwrap_or_else(|e| panic!("write {}: {e}", plan_path.display()));
        let n_addr = plan.iter().filter(|e| e["reader_kind"] == "address_reader").count();
        let n_sel = plan.iter().filter(|e| e["reader_kind"] == "select_gen").count();
        println!(
            "Wrote dfsim reader hex plan → {} ({} AddressReaders{})",
            plan_path.display(),
            n_addr,
            if real_hex {
                format!(", {n_sel} SelectGens")
            } else {
                String::new()
            },
        );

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
        let cfg = hwsim::hwsim::passes::prepack_df_sim::PrepackDfSimConfig {
            reader_hex_base_dir,
            hardware_tile_size: Some(hardware_tile_size),
            ..Default::default()
        };
        let mut pb = dam::simulation::ProgramBuilder::default();
        match hwsim::hwsim::passes::prepack_df_sim::attach_prepack_df_simulation(
            &mut pb,
            &graph,
            cfg,
        ) {
            Ok(()) => {
                println!("DF sim: attached {} DAM contexts", pb.num_children());
                match hwsim::hwsim::passes::prepack_df_sim::run_prepack_df_simulation(pb) {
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
        return;
    }

    // Optional dfsim (DAM dataflow simulation before packing).
    // The simulation's internal timeout calls process::exit which would kill the
    // whole PnR pipeline, so we run it in a subprocess.  The child re-loads the
    // graph (fast for small models) and is free to exit on timeout without
    // affecting packing / placement / codegen.
    let dfsim_result: Option<String> = if dfsim {
        println!("\n--- Pre-pack dataflow simulation (subprocess) ---");
        let exe = std::env::current_exe().expect("cannot determine pnr executable path");
        let timeout_secs: u64 = std::env::var("HWSIM_DF_SIM_TIMEOUT_SECS")
            .ok()
            .and_then(|v| v.trim().parse().ok())
            .unwrap_or(15);

        let mut child = std::process::Command::new(&exe)
            .args([
                "--pb", pb_file,
                "--out-dir", out_dir,
                "--dfsim-only",
            ])
            .env("HWSIM_DF_SIM_TIMEOUT_SECS", timeout_secs.to_string())
            .spawn()
            .expect("failed to spawn dfsim subprocess");

        // Match child semantics: 0 = no wall-clock cap. Otherwise allow a few seconds
        // past the child's internal deadline before SIGKILL from the parent.
        let soft_deadline: Option<std::time::Duration> = if timeout_secs == 0 {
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
    } else {
        None
    };

    // Pack
    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes so that
    // packing and BSV codegen see the explicit node grid they expect.
    graph = ExpandSystolicArrayPass::run(graph);
    let (nodes, packed_groups) = run_packing(graph);
    let n_packed = packed_groups.len();
    let safe_packed = ensure_port_safe(&nodes, packed_groups);
    println!(
        "Groups after port-safe splitting: {} (was {})",
        safe_packed.len(),
        n_packed
    );
    write_packing_dot(&output_name, &nodes, &safe_packed);
    write_packing_summary(&output_name, &safe_packed);

    // Fabric sizing. Compute the real post-pack tile demand and check it
    // against the ACTUAL physical fabric (loaded via --fabric / HWSIM_FABRIC,
    // or the bundled default_fabric()) before placing. We used to always
    // build a from-scratch synthetic fabric sized purely to fit demand
    // (`build_fabric`, below) — that ignored the real hardware entirely and
    // could produce placements that exceed the real chip's capacity, which
    // elasticy's own build-time validator then rejected downstream. Now we
    // place on the real fabric whenever demand fits, and fail loudly
    // (instead of silently oversizing) when it doesn't.
    let (groups, _) = placer::extract_problem(&nodes, &safe_packed);
    let mut demand: HashMap<TileType, usize> = HashMap::new();
    for g in &groups {
        *demand.entry(g.tile_type).or_insert(0) += 1;
    }
    println!("Tile demand: {:?}", demand);

    let real_fabric = placer::default_fabric();
    let real_counts = real_fabric.type_counts();
    let mut shortages: Vec<String> = Vec::new();
    for (&ty, &need) in &demand {
        if ty == TileType::Reserved {
            continue;
        }
        let have = real_counts.get(&ty).copied().unwrap_or(0);
        if need > have {
            shortages.push(format!("{:?}: need {need}, have {have}", ty));
        }
    }

    let fabric = if shortages.is_empty() {
        println!(
            "Post-pack demand fits the real fabric ({}x{}, {:?}); placing directly on it.",
            real_fabric.rows(),
            real_fabric.cols(),
            real_counts
        );
        real_fabric
    } else if auto_size_fabric {
        eprintln!(
            "warning: post-pack tile demand exceeds the real hardware fabric ({}x{}): {}",
            real_fabric.rows(),
            real_fabric.cols(),
            shortages.join(", "),
        );
        eprintln!(
            "         --auto-size-fabric set: building an unbounded synthetic fabric sized to fit demand. \
             This placement is NOT guaranteed to fit real hardware and elasticy's build-time validator may reject it."
        );
        build_fabric(&demand)
    } else {
        eprintln!(
            "error: post-pack tile demand exceeds the real hardware fabric ({}x{}): {}",
            real_fabric.rows(),
            real_fabric.cols(),
            shortages.join(", "),
        );
        eprintln!(
            "       Refusing to fall back to an unbounded synthetic fabric — elasticy would reject that \
             placement anyway (out-of-bounds tiles / cross-chip-edge overflow). \
             Reduce the graph's tile footprint, or pass --auto-size-fabric to force an oversized \
             synthetic fabric anyway (for exploration only; not guaranteed to be usable on real hardware)."
        );
        process::exit(1);
    };

    // Place
    let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, Some(fabric.clone()));
    let final_fabric = placement.final_fabric.as_ref().unwrap_or(&fabric);
    let (groups, _connections) = placer::extract_problem(&nodes, &safe_packed);
    placement.print_ascii(final_fabric, &groups);

    // Codegen
    let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        run_bluespec_codegen(
            &output_name,
            hardware_tile_size,
            &nodes,
            &safe_packed,
            Some(&placement.state.pos),
        );
    }));
    match codegen_result {
        Ok(_) => println!("Codegen: PackedConfigs.bsv written to {out_dir}/"),
        Err(e) => eprintln!("Codegen failed (non-fatal): {:?}", e),
    }

    if let Some(ref summary) = dfsim_result {
        println!("\n[dfsim summary] {summary}");
    }

    println!("\nDone: {out_dir}");
}

fn main() {
    let args: Vec<String> = env::args().collect();

    let mut pb_file: Option<String> = None;
    let mut out_dir: Option<String> = None;
    let mut par_factor: Option<usize> = None;
    let mut dfsim = false;
    let mut dfsim_only = false;
    let mut throughput_isles_dot = false;
    let mut check_fabric_only = false;
    let mut skip_fabric_capacity_check = false;
    let mut auto_size_fabric = false;
    let mut fabric_path: Option<String> = None;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--pb" => {
                i += 1;
                pb_file = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--pb requires a path");
                    process::exit(1);
                }));
            }
            "--out-dir" => {
                i += 1;
                out_dir = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--out-dir requires a path");
                    process::exit(1);
                }));
            }
            "--par-factor" => {
                i += 1;
                par_factor = Some(args
                    .get(i)
                    .and_then(|s| s.parse().ok())
                    .unwrap_or_else(|| {
                        eprintln!("--par-factor requires an integer");
                        process::exit(1);
                    }));
            }
            "--dfsim" => {
                dfsim = true;
            }
            "--dfsim-only" => {
                dfsim_only = true;
            }
            "--throughput-isles-dot" => {
                throughput_isles_dot = true;
            }
            "--check-fabric-only" => {
                check_fabric_only = true;
            }
            "--skip-fabric-capacity-check" => {
                skip_fabric_capacity_check = true;
            }
            "--auto-size-fabric" => {
                auto_size_fabric = true;
            }
            "--fabric" => {
                i += 1;
                fabric_path = Some(args.get(i).cloned().unwrap_or_else(|| {
                    eprintln!("--fabric requires a path to a fabric JSON file");
                    process::exit(1);
                }));
            }
            "--help" | "-h" => {
                println!(
                    "Usage: pnr --pb <input.pb> --out-dir <dir> [--par-factor N] [--dfsim] \n\
                     [--throughput-isles-dot] [--check-fabric-only] [--skip-fabric-capacity-check]\n\
                     [--auto-size-fabric] [--fabric <path.json>]\n\n\
                     Place-and-route a STeP protobuf through the hwsim pipeline.\n\
                     Outputs PackedConfigs.bsv + placement artifacts to --out-dir.\n\
                     --throughput-isles-dot: also emit graph_throughput_isles_pre_downtile.dot.\n\
                     --check-fabric-only: run downtile + cleanup + fabric-capacity check, then exit.\n\
                     --skip-fabric-capacity-check: skip pre-pack fabric capacity validation.\n\
                     --auto-size-fabric: if post-pack tile demand exceeds the real fabric's capacity,\n\
                       fall back to a from-scratch synthetic fabric sized to fit demand instead of\n\
                       failing. That fallback fabric ignores real hardware entirely and is NOT\n\
                       guaranteed to be usable (elasticy's build-time validator may reject the\n\
                       resulting placement); use only for exploration. Without this flag, pnr exits\n\
                       with an error listing the tile-type shortage(s) instead of placing.\n\
                     --fabric <path.json>: use a custom CGRA fabric instead of the bundled default.\n\
                       (Equivalent to setting the HWSIM_FABRIC env var; child processes inherit it.)"
                );
                process::exit(0);
            }
            other => {
                eprintln!("Unknown argument: {other}");
                process::exit(1);
            }
        }
        i += 1;
    }

    // Propagate --fabric to default_fabric() (and to any spawned subprocesses).
    if let Some(ref p) = fabric_path {
        let abs = PathBuf::from(p)
            .canonicalize()
            .unwrap_or_else(|e| panic!("--fabric path {p}: {e}"));
        env::set_var("HWSIM_FABRIC", abs);
    }

    let pb_file = pb_file.unwrap_or_else(|| {
        eprintln!("error: --pb <input.pb> is required");
        process::exit(1);
    });
    let out_dir = out_dir.unwrap_or_else(|| {
        eprintln!("error: --out-dir <dir> is required");
        process::exit(1);
    });

    if !PathBuf::from(&pb_file).exists() {
        eprintln!("error: file not found: {pb_file}");
        process::exit(1);
    }

    run_pipeline(
        &pb_file,
        &out_dir,
        par_factor,
        dfsim,
        dfsim_only,
        throughput_isles_dot,
        check_fabric_only,
        skip_fabric_capacity_check,
        auto_size_fabric,
    );
}
