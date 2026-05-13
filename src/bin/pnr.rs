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
use hwsim::hwsim::graph::nodes::Node;
use hwsim::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass,
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    nodetype::NodeType,
    packed_packing::node_to_nodetype,
    partition_to_tree::PartitionToTreePass,
    placer::{self, CgraFabric, TileType},
    port_assignment,
    reassemble_to_tree::ReassembleToTreePass,
    throughput_ilses::ThroughputIsles,
};
use hwsim::simple_step_perf_parser::{
    load_graph_before_downtile_with_options, GraphLoadOptions, PackedGroups,
    run_bluespec_codegen, run_packing, run_placement_with_fabric,
    write_packing_dot, write_packing_summary,
};

const MAX_PORTS: u32 = 4;

fn ensure_port_safe(
    nodes: &Vec<Box<dyn Node>>,
    mut groups: PackedGroups,
) -> PackedGroups {
    use dam::channel::ChannelID;

    let group_degrees = |nodes: &[Box<dyn Node>], groups: &PackedGroups| -> (Vec<usize>, Vec<usize>) {
        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gi, (_, nids, _)) in groups.iter().enumerate() {
            for &nid in nids {
                node_to_group.insert(nid, gi);
            }
        }
        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_outputs() {
                ch_producer.insert(ch, i);
            }
        }
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() {
                ch_consumer.insert(ch, i);
            }
        }
        let ng = groups.len();
        let mut deg_in = vec![0usize; ng];
        let mut deg_out = vec![0usize; ng];
        for (i, n) in nodes.iter().enumerate() {
            let my_g = match node_to_group.get(&i) {
                Some(&g) => g,
                None => continue,
            };
            for ch in n.get_inputs() {
                if let Some(&prod) = ch_producer.get(&ch) {
                    if let Some(&pg) = node_to_group.get(&prod) {
                        if pg != my_g {
                            deg_in[my_g] += 1;
                        }
                    }
                }
            }
            for ch in n.get_outputs() {
                if let Some(&cons) = ch_consumer.get(&ch) {
                    if let Some(&cg) = node_to_group.get(&cons) {
                        if cg != my_g {
                            deg_out[my_g] += 1;
                        }
                    }
                }
            }
        }
        (deg_in, deg_out)
    };

    loop {
        let (deg_in, deg_out) = group_degrees(nodes, &groups);
        let port_limit = MAX_PORTS as usize;
        let any_over = deg_in.iter().any(|&d| d > port_limit)
            || deg_out.iter().any(|&d| d > port_limit);
        if !any_over {
            match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
            })) {
                Ok(_) => return groups,
                Err(e) => {
                    let msg = e
                        .downcast_ref::<String>()
                        .map(|s| s.as_str())
                        .or_else(|| e.downcast_ref::<&str>().copied())
                        .unwrap_or("");
                    let fail_gid = msg
                        .split("group ")
                        .nth(1)
                        .and_then(|s| s.split_whitespace().next())
                        .and_then(|s| s.parse::<usize>().ok());
                    if let Some(gid) = fail_gid {
                        if groups[gid].1.len() > 1 {
                            let nids = &mut groups[gid].1;
                            let evicted_nid = nids.pop().unwrap();
                            let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                            let singleton = if matches!(actual_nt, NodeType::Meta) {
                                (
                                    "PMU_3META_COMPUTE".to_string(),
                                    vec![evicted_nid],
                                    vec![
                                        NodeType::PMU,
                                        NodeType::Meta,
                                        NodeType::Meta,
                                        NodeType::Meta,
                                        NodeType::ElementWise,
                                    ],
                                )
                            } else {
                                (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                            };
                            groups.push(singleton);
                            continue;
                        }
                    }
                    std::panic::resume_unwind(e);
                }
            }
        }

        // Trim oversized groups
        let mut changed = false;
        for gi in 0..groups.len() {
            if deg_in[gi] > port_limit || deg_out[gi] > port_limit {
                if groups[gi].1.len() > 1 {
                    let evicted_nid = groups[gi].1.pop().unwrap();
                    let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                    let singleton = if matches!(actual_nt, NodeType::Meta) {
                        (
                            "PMU_3META_COMPUTE".to_string(),
                            vec![evicted_nid],
                            vec![
                                NodeType::PMU,
                                NodeType::Meta,
                                NodeType::Meta,
                                NodeType::Meta,
                                NodeType::ElementWise,
                            ],
                        )
                    } else {
                        (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                    };
                    groups.push(singleton);
                    changed = true;
                }
            }
        }
        if !changed {
            return groups;
        }
    }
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
) {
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

    // Load
    let nodes = load_graph_before_downtile_with_options(pb_file, GraphLoadOptions::default());
    println!("Pre-downtile: {} nodes", nodes.len());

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
    println!("Post-passes: {} nodes", graph.len());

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
        let plan: Vec<serde_json::Value> = graph
            .iter()
            .filter_map(|n| {
                n.as_any()
                    .downcast_ref::<hwsim::hwsim::graph::nodes::AddressReader>()
            })
            .map(|ar| {
                // Must match `attach_prepack_df_simulation`: `LinearAddressReader` walks
                // `tensor_shape_tiled` when non-empty, else `out_shape_tiled`.
                let walk_shape = if !ar.tensor_shape_tiled.is_empty() {
                    ar.tensor_shape_tiled.as_slice()
                } else {
                    ar.out_shape_tiled.as_slice()
                };
                serde_json::json!({
                    "file_path_id": ar.file_path_id,
                    "total_tiles": hwsim::hwsim::hwsim_df::operators::linear_address_reader_tile_count(
                        walk_shape,
                        dyn_extent,
                    ),
                })
            })
            .collect();
        let plan_path = pb_parent.join("dfsim_reader_hex_plan.json");
        let plan_json = serde_json::to_string_pretty(&plan)
            .unwrap_or_else(|e| panic!("dfsim_reader_hex_plan json: {e}"));
        std::fs::write(&plan_path, &plan_json)
            .unwrap_or_else(|e| panic!("write {}: {e}", plan_path.display()));
        println!(
            "Wrote dfsim reader hex plan → {} ({} AddressReaders)",
            plan_path.display(),
            plan.len()
        );

        let workspace_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("CARGO_MANIFEST_DIR must have parent (workspace root)")
            .to_path_buf();
        let emit_script = workspace_root.join("scripts").join("emit_dfsim_reader_hex.py");
        let py = env::var("PYTHON").unwrap_or_else(|_| "python3".into());
        let st = std::process::Command::new(&py)
            .arg(&emit_script)
            .arg("--out-dir")
            .arg(pb_parent.as_os_str())
            .arg("--pb")
            .arg(pb_file)
            .arg("--plan")
            .arg(&plan_path)
            .arg("--random")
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
    let (nodes, packed_groups) = run_packing(graph, "packing_sweep_results_multi_detailed.csv");
    let n_packed = packed_groups.len();
    let safe_packed = ensure_port_safe(&nodes, packed_groups);
    println!(
        "Groups after port-safe splitting: {} (was {})",
        safe_packed.len(),
        n_packed
    );
    write_packing_dot(&output_name, &nodes, &safe_packed);
    write_packing_summary(&output_name, &safe_packed);

    // Fabric sizing
    let (groups, _) = placer::extract_problem(&nodes, &safe_packed);
    let mut demand: HashMap<TileType, usize> = HashMap::new();
    for g in &groups {
        *demand.entry(g.tile_type).or_insert(0) += 1;
    }
    println!("Tile demand: {:?}", demand);
    let fabric = build_fabric(&demand);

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
            "--help" | "-h" => {
                println!(
                    "Usage: pnr --pb <input.pb> --out-dir <dir> [--par-factor N] [--dfsim] [--throughput-isles-dot]\n\n\
                     Place-and-route a STeP protobuf through the hwsim pipeline.\n\
                     Outputs PackedConfigs.bsv + placement artifacts to --out-dir.\n\
                     --throughput-isles-dot: also emit graph_throughput_isles_pre_downtile.dot (channel → equal-throughput isle id on edges)."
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
    );
}
