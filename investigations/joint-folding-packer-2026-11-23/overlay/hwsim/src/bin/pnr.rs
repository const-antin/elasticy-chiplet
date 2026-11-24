//! CLI: Place-and-route a STeP protobuf through the hwsim pipeline.
//!
//! ```text
//! cargo run --bin pnr -- --pb input.pb --out-dir ./output [--dfsim]
//! ```
//!
//! Pipeline: load .pb → downtile → tree passes → pack → honor declared phases
//! (or derive them from `group_id`) → place → codegen (PackedConfigs.bsv)

#[path = "pnr/args.rs"]
mod args;
#[path = "pnr/dfsim.rs"]
mod dfsim;

use std::env;

use hwsim::hwsim::dot::graph_dot::DotGenerator;
use hwsim::hwsim::graph::nodes::Node;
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
    packed_packing::{run_packing_for_phases, write_packing_dot, write_packing_summary},
    partition_to_tree::PartitionToTreePass,
    placer::{self},
    reassemble_to_tree::ReassembleToTreePass,
};
use hwsim::phased_pnr::{
    PackedPhaseGraph, PhaseSpec, apply_protobuf_colors, buffer_reconvergent_fast_paths,
    buffer_scan_fold_streams, compute_group_ctxs, retarget_one_buffer_to_mmu, separate_heavy_meta_streams,
    derive_phases_from_color_dag, phase_concat, phase_declared, read_phases_from_pb, place_packed_phases,
    propagate_contexts, push_straddling_broadcast_to_consumer,
};
use hwsim::simple_step_perf_parser::{
    load_graph_before_downtile_with_groups_and_options, GraphLoadOptions,
};

/// One placeholder phase per distinct `group_id` found on `nodes`, ascending.
/// Only used to drive the pre-downtile boundary-smoothing pass below -- the
/// real phase order (and any merging) is derived later from the packed
/// graph's cross-`group_id` dependency DAG in [`derive_phases_from_color_dag`].
fn group_id_placeholder_phases(nodes: &[Box<dyn Node>]) -> Vec<PhaseSpec> {
    let mut group_ids: Vec<u32> = nodes
        .iter()
        .filter_map(|n| n.get_meta().context)
        .map(|c| c as u32)
        .collect();
    group_ids.sort_unstable();
    group_ids.dedup();
    group_ids
        .into_iter()
        .map(|g| PhaseSpec { name: format!("color_{g}"), group_ids: vec![g] })
        .collect()
}

fn run_pipeline(
    pb_file: &str,
    out_dir: &str,
    dfsim: bool,
    dfsim_only: bool,
    lower_only: bool
) {

    std::env::set_var("HWSIM_PACK_SOURCE_PB",pb_file);
    placer::validate_trace_volume_graph(pb_file);
    let hardware_tile_size = 16;
    let mut declared_phases = read_phases_from_pb(pb_file);

    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    println!("\n========================================");
    println!("PnR: {pb_file}  dfsim={dfsim}");
    println!("========================================");

    // Wall-time diagnostics distinguish compiler work from simulated cycles.
    let mut stage_start=std::time::Instant::now();
    // Graph load and preprocessing
    let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(
        pb_file,
        GraphLoadOptions::default(),
    );
    apply_protobuf_colors(&mut nodes, &op_groups);
    eprintln!("[compiler-stage] load_and_colors seconds={:.6} nodes={}",stage_start.elapsed().as_secs_f64(),nodes.len());
    stage_start=std::time::Instant::now();

    {
        // Write parsed graph dot
        let parsed_dot = format!("{}/graph_parsed.dot", out_dir);
        DotGenerator::write_dot_graph(&nodes, None, &parsed_dot, false);
        println!("Wrote parsed graph → {parsed_dot}");
        eprintln!("[compiler-stage] parsed_dot seconds={:.6}",stage_start.elapsed().as_secs_f64());
        stage_start=std::time::Instant::now();
    }

    {
        // Contract KV cache nodes
        nodes = ContractKvReads::run(nodes);
        nodes = ContractKvWrites::run(nodes);

        // Fuse BinaryMap: RowWiseAppend/ColWiseAppend nodes whose SetOffset input into standalone
        // 3-input RowWiseAppend/ColWiseAppend nodes (tensor, vector, index). See passes::binarymap_to_append.
        nodes = BinaryMapToAppendPass::run(nodes);

        // Push up transposes
        nodes = PushTranspose::push_transpose(nodes);

        // Smooth phase-straddling broadcasts before downtiling. Without
        // declarations, final phase merging follows packing.
        let placeholder_phases = if declared_phases.is_empty() {
            group_id_placeholder_phases(&nodes)
        } else { declared_phases.clone() };
        push_straddling_broadcast_to_consumer(&mut nodes, &placeholder_phases);

        // [T1] Buffer reduce-and-re-expand reconvergences BEFORE downtiling.
        // It has to be here, not later: the BSV codegen wants a 4-channel
        // Bufferize (data in / token out / token req / data out), and that form
        // is what the downtiler BUILDS from a 2-channel Bufferize + Streamify
        // pair. Inserting post-downtile leaves the choice between a
        // codegen-incompatible 2-channel node (`index out of bounds: len is 1
        // but the index is 1` in codegen_config) and the inlined-streamify form,
        // whose self-contained token loop overflows the per-group port budget
        // ("needs at least 5 simultaneously-live lanes" vs usable_ports=4).
        // Pre-downtile the pair expands exactly as the equivalent STeP-level fix
        // does, and rank is the logical 1 (one logical tile) rather than 3.
        // Opt out with HWSIM_NO_RECONV_BUFFER to reproduce the deadlock.
        // OPT-IN: at 7+ sites this overflows the per-group port budget
        // ("needs at least 5 simultaneously-live lanes" vs usable_ports=4).
        // The equivalent STeP-level fix in qkv_gen.py::rms_norm covers the 4
        // dominant sites and places cleanly, so that is the default path.
        if std::env::var("HWSIM_RECONV_BUFFER").is_ok() {
            let n = buffer_reconvergent_fast_paths(&mut nodes);
            println!("[T1] buffered {n} reconvergent fast-path edge(s) pre-downtile");
        }

        // GH#3 [T5] ragged-mask scan-fold slack, pre-downtile variant.
        // MEASURED NOT TO PLACE on the decode layer: the packer groups the
        // 4-channel fused node with neighbours and port assignment panics
        // ("out-degree 5 exceeds usable_ports=4", groups 16/91/92/13). The
        // working path is the packed-level fresh-group splice behind
        // HWSIM_BUFFER_SCAN_FOLD (see phased_pnr.rs). Kept for comparison.
        if std::env::var("HWSIM_BUFFER_SCAN_FOLD_PRE").is_ok() {
            let n = buffer_scan_fold_streams(&mut nodes);
            println!("[scan-fold] buffered {n} Scan rescale operand edge(s) pre-downtile (passthrough)");
        }

        eprintln!("[compiler-stage] pre_downtile_passes seconds={:.6} nodes={}",stage_start.elapsed().as_secs_f64(),nodes.len());
        stage_start=std::time::Instant::now();
        nodes = Downtiler::downtile_heterogeneous(nodes, hardware_tile_size);
        eprintln!("[compiler-stage] downtile seconds={:.6} nodes={}",stage_start.elapsed().as_secs_f64(),nodes.len());
        stage_start=std::time::Instant::now();
        nodes = hwsim::hwsim::passes::fold_static_token_loops::fold_static_token_loops(nodes);

        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = EagerMergeToTreePass::run(nodes, 2);
        nodes = BroadcastToTreePass::run(nodes, max_fan);
        // Must run after BroadcastToTreePass (the last pass that restructures
        // Broadcast fan-out) and before packing, so a singleton Broadcast
        // never occupies a group slot. See the pass's own module doc.
        nodes = EliminateSingletonBroadcastPass::run(nodes);

        propagate_contexts(&mut nodes);

        // Write post-downtile graph dot
        let downtiled_dot = format!("{}/graph_downtiled.dot", out_dir);
        DotGenerator::write_dot_graph(&nodes, None, &downtiled_dot, false);
        println!("Wrote downtiled graph → {downtiled_dot}");
        eprintln!("[compiler-stage] post_downtile_passes_and_dot seconds={:.6} nodes={}",stage_start.elapsed().as_secs_f64(),nodes.len());
        stage_start=std::time::Instant::now();
    }

    // Both hardware hex generation and dfsim consume this post-downtile plan.
    dfsim::write_reader_hex_plan(pb_file, &nodes);
    eprintln!("[compiler-stage] reader_hex_plan seconds={:.6}",stage_start.elapsed().as_secs_f64());
    if lower_only {
        let edges:std::collections::HashSet<_>=nodes.iter().flat_map(|n|n.get_inputs().into_iter().chain(n.get_outputs())).collect();
        let report=serde_json::json!({"scope":"structural_only","source_pb":pb_file,"normalized_nodes":nodes.len(),"normalized_edges":edges.len(),"hardware_tile_size":hardware_tile_size,"complete_lowering":true,"simulation_executed":false,"numeric_validated":false,"physical_fit_verified":false});
        std::fs::write(format!("{out_dir}/lowering-result.json"),serde_json::to_string_pretty(&report).unwrap()+"\n").expect("write lowering evidence");
        println!("Structural lowering complete: {} nodes, {} edges; simulation not executed (--lower-only).",nodes.len(),edges.len());
        return;
    }


    {
        // Optional dfsim (DAM dataflow simulation before packing).
        // The simulation's internal timeout calls process::exit which would kill the
        // whole PnR pipeline, so we run it in a subprocess.  The child re-loads the
        // graph (fast for small models) and is free to exit on timeout without
        // affecting packing / placement / codegen.
        let dfsim_result: Option<String> = if dfsim && !dfsim_only {
            dfsim::run_dfsim_subprocess(pb_file, out_dir)
        } else if dfsim {
            // In-process in --dfsim-only mode. The subprocess exists only so
            // that dfsim's internal timeout (which calls process::exit) cannot
            // kill the rest of the pipeline -- but in dfsim-only mode there IS
            // no rest of the pipeline, we exit immediately below.
            //
            // Going in-process is also REQUIRED here, not just cheaper:
            // unlicensed Symbolica permits exactly one instance per machine,
            // the parent pnr already holds one, so the child aborted on startup
            // with SIGABRT ("Cannot start new unlicensed Symbolica instance").
            // That is why the dfsim stage produced no trace: the flag was never
            // set (fixed in args.rs), and once set, the child could not start.
            dfsim::run_dfsim_only(pb_file, &nodes, hardware_tile_size);
            None
        } else {
            None
        };

        if dfsim_only {
            println!("Exiting after dfsim (--dfsim-only).");
            std::process::exit(0);
        }
    }

    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes before
    // packing (must happen after propagate_contexts so phase tags carry
    // through) -- mirrors derive_phases_from_color_dag's own ordering
    // requirement, now moot since packing happens exactly once, here.
    let mut graph = ExpandSystolicArrayPass::run(nodes);

    // Small immutable inputs can be loaded before QKV into bounded handoff
    // buffers, freeing their IO sites while the KV FIFOs remain reserved.
    if let Ok(path)=std::env::var("HWSIM_EARLY_CONSTANT_READERS") {
        use hwsim::hwsim::graph::{nodes::AddressReader,tile::SymTileDim};
        let required:std::collections::HashSet<usize>=serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        assert!(!declared_phases.is_empty());
        assert!(!graph.iter().any(|n|n.get_meta().context==Some(999)));
        let mut found=std::collections::HashSet::new();
        for n in &mut graph {
            let Some(r)=n.as_any().downcast_ref::<AddressReader>() else {continue;};
            if !required.contains(&r.file_path_id) {continue;}
            let tiles=r.out_shape_tiled.iter().try_fold(1usize,|a,d|match d {
                SymTileDim::Static(v)=>a.checked_mul(*v),_=>None}).expect("static prelude extent");
            assert!(tiles<=16,"prelude must remain a small constant stream");
            assert_eq!(n.get_meta().context,Some(0));
            assert!(found.insert(r.file_path_id));
            n.get_meta_mut().context=Some(999);
        }
        assert_eq!(found,required);
        declared_phases.insert(0,PhaseSpec{name:"constant_prefetch".into(),group_ids:vec![999]});
    }

    let phase_contexts: Vec<Vec<usize>> = declared_phases.iter()
        .map(|p| p.group_ids.iter().map(|&c| c as usize).collect()).collect();
    let (mut all_nodes, mut safe_packed) = run_packing_for_phases(graph, &phase_contexts);
    if let Ok(value) = std::env::var("HWSIM_IO_PREFETCH_TILES") {
        let budget = value.parse().expect("HWSIM_IO_PREFETCH_TILES must be 1..512");
        let context_budgets: std::collections::HashMap<usize, usize> =
            std::env::var("HWSIM_IO_PREFETCH_CONTEXT_TILES").ok()
                .map(|s| serde_json::from_str(&s).expect("HWSIM_IO_PREFETCH_CONTEXT_TILES must map context IDs to tile budgets"))
                .unwrap_or_default();
        let fifo_contexts: std::collections::HashSet<usize> =
            std::env::var("HWSIM_IO_PREFETCH_SINGLETON_FIFO_CONTEXTS").ok()
                .map(|s| serde_json::from_str(&s).expect("HWSIM_IO_PREFETCH_SINGLETON_FIFO_CONTEXTS must be a list of context IDs"))
                .unwrap_or_default();
        let all_fifo_contexts: std::collections::HashSet<usize> =
            std::env::var("HWSIM_IO_PREFETCH_FIFO_CONTEXTS").ok()
                .map(|s| serde_json::from_str(&s).expect("HWSIM_IO_PREFETCH_FIFO_CONTEXTS must be a list of context IDs"))
                .unwrap_or_default();
        let required: std::collections::HashSet<usize> = std::env::var("HWSIM_IO_PREFETCH_REQUIRED_READERS")
            .ok().map(|p| serde_json::from_str(&std::fs::read_to_string(p).expect("required reader manifest"))
                .expect("required readers must be an array of file IDs")).unwrap_or_default();
        let required_budget = std::env::var("HWSIM_IO_PREFETCH_REQUIRED_TILES").ok()
            .map(|s| s.parse().expect("required FIFO capacity must be an integer"))
            .unwrap_or(512);
        let mut report = hwsim::hwsim::passes::io_prefetch::insert_required_fifos(
            &mut all_nodes, &mut safe_packed, &required, required_budget);
        report.extend(hwsim::hwsim::passes::io_prefetch::insert_with_fifo_modes(
            &mut all_nodes, &mut safe_packed, budget, &context_budgets, &fifo_contexts, &all_fifo_contexts));
        println!("[io-prefetch] enabled bounded IO PMUs in {} reader groups", report.len());
        std::fs::write(format!("{out_dir}/io-prefetch.json"), serde_json::to_string_pretty(&report).unwrap()).unwrap();
    }
    if std::env::var_os("HWSIM_JOINT_PACKING_PROBE").is_some() {
        hwsim::folding_probe::run(&all_nodes,&safe_packed,&declared_phases,out_dir);
        return;
    }
    let mut group_ctxs = compute_group_ctxs(&all_nodes, &safe_packed);
    if let Some(value) = std::env::var_os("HWSIM_PMU_ONLY_MMU_CONTEXT") {
        let context = value.to_str().and_then(|s| s.parse::<usize>().ok())
            .expect("HWSIM_PMU_ONLY_MMU_CONTEXT must be a nonnegative context index");
        retarget_one_buffer_to_mmu(&all_nodes, &mut safe_packed, &group_ctxs, context)
            .unwrap_or_else(|e| panic!("PMU-only MMU hand placement failed: {e}"));
    }
    if let Ok(value) = std::env::var("HWSIM_SEPARATE_META_CONTEXT") {
        let context: usize = value.parse().expect("HWSIM_SEPARATE_META_CONTEXT must be a context index");
        let path = std::env::var("HWSIM_PLACER_TRACE_VOLUMES")
            .expect("Meta separation requires pinned exact trace volumes");
        let trace: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let mut volumes = std::collections::HashMap::new();
        for node in &all_nodes {
            for ch in node.get_outputs() {
                if let Some(entry) = trace["channels"].get(format!("{ch:?}")) {
                    assert_eq!(entry["producer_id"].as_u64(),Some(node.get_id() as u64),"stale Meta trace producer for {ch:?}");
                    volumes.insert(ch,entry["tiles"].as_u64().expect("trace tiles must be nonnegative integers"));
                }
            }
        }
        separate_heavy_meta_streams(&all_nodes,&mut safe_packed,&group_ctxs,context,&volumes,2)
            .unwrap_or_else(|e| panic!("Meta separation failed: {e}"));
        group_ctxs=compute_group_ctxs(&all_nodes,&safe_packed);
    }
    let output_name = format!("{out_dir}/graph");
    write_packing_dot(&output_name, &all_nodes, &safe_packed);
    write_packing_summary(&output_name, &safe_packed);

    if std::env::var_os("HWSIM_DUMP_PACKING_DETAILS").is_some() {
        let details: Vec<_> = safe_packed.iter().enumerate().map(|(gid, (name, ids, types))| {
            serde_json::json!({"group": gid, "context": group_ctxs[gid],
                "template": name, "types": format!("{:?}", types),
                "nodes": ids.iter().map(|&id| serde_json::json!({"index": id,
                    "id": all_nodes[id].get_id(), "operator": format!("{:?}", all_nodes[id])}))
                    .collect::<Vec<_>>()})
        }).collect();
        std::fs::write(format!("{out_dir}/packing-details.json"),
            serde_json::to_string_pretty(&details).unwrap()).unwrap();
    }

    let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };

    let fabric_capacity = placer::default_fabric().type_counts();
    let (mut packed, bundles) = if declared_phases.is_empty() {
        let (bundles, packed) = derive_phases_from_color_dag(packed);
        (packed, bundles)
    } else { (packed, declared_phases) };
    let (merged_phases, reservations) = if phase_contexts.is_empty() {
        phase_concat(&mut packed, &bundles, &fabric_capacity)
    } else {
        phase_declared(&mut packed, &bundles, &fabric_capacity)
    };
    println!("[pnr] {} execution phase(s)", merged_phases.len());
    // Include synthesized buffers and their actual shared hosts in artifacts.
    // Keep the pre-boundary dump for diagnosing native packing demand.
    if std::env::var_os("HWSIM_DUMP_PACKING_DETAILS").is_some() {
        let details: Vec<_> = packed.safe_packed.iter().enumerate().map(|(gid, (name, ids, types))| {
            serde_json::json!({"group": gid, "context": packed.group_ctxs[gid],
                "template": name, "types": format!("{:?}", types),
                "nodes": ids.iter().map(|&id| serde_json::json!({"index": id,
                    "id": packed.all_nodes[id].get_id(), "operator": format!("{:?}", packed.all_nodes[id])}))
                    .collect::<Vec<_>>()})
        }).collect();
        std::fs::write(format!("{out_dir}/packing-final-details.json"),
            serde_json::to_string_pretty(&details).unwrap()).unwrap();
    }


    place_packed_phases(packed, &merged_phases, &reservations, out_dir);

    println!("\nDone: {out_dir}");
}

fn main() {
    let args = env::args().collect::<Vec<String>>();
    let parsed = args::parse_args(&args);

    run_pipeline(
        &parsed.pb_file,
        &parsed.out_dir,
        parsed.dfsim,
        parsed.dfsim_only,
        parsed.lower_only
    );
}
