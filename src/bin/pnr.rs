//! CLI: Place-and-route a STeP protobuf through the hwsim pipeline.
//!
//! ```text
//! cargo run --bin pnr -- --pb input.pb --out-dir ./output [--par-factor 1] [--dfsim]
//! ```
//!
//! Pipeline: load .pb → downtile → tree passes → pack → place → codegen (PackedConfigs.bsv)

#[path = "pnr/args.rs"]
mod args;
#[path = "pnr/dfsim.rs"]
mod dfsim;

use std::collections::HashMap;
use std::env;
use std::process;

use hwsim::hwsim::dot::graph_dot::DotGenerator;
use hwsim::hwsim::passes::push_transpose::PushTranspose;
use hwsim::hwsim::passes::{
    binarymap_to_append::BinaryMapToAppendPass,
    broadcast_to_tree::BroadcastToTreePass,
    contract_kv_cache::{ContractKvReads, ContractKvWrites},
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    eliminate_singleton_broadcast::EliminateSingletonBroadcastPass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    expand_systolic_array::ExpandSystolicArrayPass,
    fabric_capacity_check::FabricCapacityCheck,
    partition_to_tree::PartitionToTreePass,
    placer::{self, CgraFabric, TileType},
    reassemble_to_tree::ReassembleToTreePass,
    throughput_ilses::ThroughputIsles,
};
use hwsim::phased_pnr::{
    apply_protobuf_colors, derive_phases_from_color_dag, ensure_port_safe, phase_concat,
    place_packed_phases, propagate_contexts, read_phases_from_pb, run_phased_placement,
};
use hwsim::simple_step_perf_parser::{
    load_graph_before_downtile_with_groups_and_options, run_bluespec_codegen,
    run_packing, run_placement_with_fabric, write_packing_dot, write_packing_summary,
    GraphLoadOptions,
};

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
    let mut nodes = PushTranspose::push_transpose(nodes);

    // Write parsed graph dot
    let parsed_dot = format!("{}/graph_parsed.dot", out_dir);
    DotGenerator::write_dot_graph(&nodes, None, &parsed_dot, false);
    println!("Wrote parsed graph → {parsed_dot}");

    // Right after parsing, before downtiling: fuse the KV-cache address-generation node
    // chains the parser just built (CacheReadAddrGen/CacheWriteAddrGen, still wired to their
    // separate AddressReaderRef/RepeatStatic/RandomAddressWriter neighbors) into single
    // KV$read / KV$write mega-nodes. See passes::contract_kv_cache.
    nodes = ContractKvReads::run(nodes);
    nodes = ContractKvWrites::run(nodes);

    // Fuse BinaryMap: RowWiseAppend/ColWiseAppend nodes whose SetOffset input into standalone
    // 3-input RowWiseAppend/ColWiseAppend nodes (tensor, vector, index). See passes::binarymap_to_append.
    nodes = BinaryMapToAppendPass::run(nodes);

    // Push up transposes
    nodes = PushTranspose::push_transpose(nodes);

    let kv_contracted_dot = format!("{}/graph_kv_contracted.dot", out_dir);
    DotGenerator::write_dot_graph(&nodes, None, &kv_contracted_dot, false);
    println!("Wrote KV$-contracted graph → {kv_contracted_dot}");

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

                // Auto-split fallback: only when the program didn't already
                // declare ProgramGraph.phases (those express deliberate
                // intent and are handled by the phased branch above), and
                // not for --dfsim-only (intentionally always runs the
                // unified single-phase graph regardless of phase splits).
                // --check-fabric-only DOES fall through here: the capacity
                // check just above only proved the graph doesn't fit as one
                // *unsplit* phase, which says nothing about whether the
                // auto-derived (folded) phases fit -- that's the check that
                // actually matters, and run_phased_placement performs it
                // per-phase before stopping early on --check-fabric-only
                // (see its own `if check_fabric_only { return; }`), so this
                // reports the real, folded-graph answer instead of the
                // structurally-guaranteed-to-fail monolithic one.
                if dfsim_only || !phases.is_empty() {
                    process::exit(1);
                }

                println!(
                    "\n[pnr] No ProgramGraph.phases declared and the graph doesn't fit \
                     default_fabric() as one phase: falling back to automatic phase \
                     splitting from the graph's own cross-context dependency DAG ..."
                );
                let (derived_phases, demand_per_color, carry_over, packed) =
                    derive_phases_from_color_dag(pb_file, par_factor, GraphLoadOptions::default());
                let fabric_capacity = fabric_ref.type_counts();
                let merged_phases =
                    phase_concat(&derived_phases, &demand_per_color, &fabric_capacity, &carry_over);
                println!(
                    "[pnr] auto-split into {} phase(s) (from {} raw color(s))",
                    merged_phases.len(),
                    derived_phases.len(),
                );
                // Place directly on `packed` -- the same packed graph
                // `demand_per_color` (and therefore this merge decision)
                // was computed from -- instead of re-deriving packing from
                // `pb_file` a second time via `run_phased_placement`. A
                // second, independent packing run is not guaranteed to
                // produce the same groups as the one the merge decision
                // was based on, which previously let a merge that looked
                // safe get placed against a differently-packed (larger)
                // graph and blow fabric capacity (see `PackedPhaseGraph`).
                place_packed_phases(packed, &merged_phases, out_dir, check_fabric_only);
                return;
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
        dfsim::run_dfsim_only(pb_file, &graph, hardware_tile_size);
        return;
    }

    // Optional dfsim (DAM dataflow simulation before packing).
    // The simulation's internal timeout calls process::exit which would kill the
    // whole PnR pipeline, so we run it in a subprocess.  The child re-loads the
    // graph (fast for small models) and is free to exit on timeout without
    // affecting packing / placement / codegen.
    let dfsim_result: Option<String> = if dfsim {
        dfsim::run_dfsim_subprocess(pb_file, out_dir)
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
    let args = env::args().collect::<Vec<String>>();
    let parsed = args::parse_args(&args);

    run_pipeline(
        &parsed.pb_file,
        &parsed.out_dir,
        parsed.par_factor,
        parsed.dfsim,
        parsed.dfsim_only,
        parsed.throughput_isles_dot,
        parsed.check_fabric_only,
        parsed.skip_fabric_capacity_check,
        parsed.auto_size_fabric,
    );
}
