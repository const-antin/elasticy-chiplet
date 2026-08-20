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

use std::env;

use hwsim::hwsim::dot::graph_dot::DotGenerator;
use hwsim::hwsim::passes::fabric_capacity_check::FabricCapacityCheck;
use hwsim::hwsim::passes::push_transpose::PushTranspose;
use hwsim::hwsim::passes::{
    binarymap_to_append::BinaryMapToAppendPass,
    broadcast_to_tree::BroadcastToTreePass,
    contract_kv_cache::{ContractKvReads, ContractKvWrites},
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    expand_systolic_array::ExpandSystolicArrayPass,
    partition_to_tree::PartitionToTreePass,
    placer::{self},
    reassemble_to_tree::ReassembleToTreePass,
};
use hwsim::phased_pnr::{
    PackedPhaseGraph, apply_protobuf_colors, compute_group_ctxs, ensure_port_safe, place_packed_phases, propagate_contexts, push_straddling_broadcast_to_consumer, read_phases_from_pb
};
use hwsim::simple_step_perf_parser::{
    load_graph_before_downtile_with_groups_and_options, run_packing,
    write_packing_dot, write_packing_summary, GraphLoadOptions,
};

fn run_pipeline(
    pb_file: &str,
    out_dir: &str,
    dfsim: bool,
    dfsim_only: bool
) {

    let hardware_tile_size = 16;
    let output_name = format!("{}/graph", out_dir);
    let phases = read_phases_from_pb(pb_file);

    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    println!("\n========================================");
    println!("PnR: {pb_file}  dfsim={dfsim}");
    println!("========================================");

    // Graph load and preprocessing
    let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(
        pb_file,
        GraphLoadOptions::default(),
    );
    apply_protobuf_colors(&mut nodes, &op_groups);
    
    {
        // Write parsed graph dot
        let parsed_dot = format!("{}/graph_parsed.dot", out_dir);
        DotGenerator::write_dot_graph(&nodes, None, &parsed_dot, false);
        println!("Wrote parsed graph → {parsed_dot}");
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

        push_straddling_broadcast_to_consumer(&mut nodes, &phases);

        nodes = Downtiler::downtile_heterogeneous(nodes, hardware_tile_size);


        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = EagerMergeToTreePass::run(nodes, 2);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        propagate_contexts(&mut nodes);

        // Write post-downtile graph dot
        let downtiled_dot = format!("{}/graph_downtiled.dot", out_dir);
        DotGenerator::write_dot_graph(&nodes, None, &downtiled_dot, false);
        println!("Wrote downtiled graph → {downtiled_dot}");
    }

    {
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

        if dfsim_only {
            println!("Exiting after dfsim (--dfsim-only).");
            std::process::exit(0);
        }
    }
    
    {   
        let fabric_ref = placer::default_fabric();
        match FabricCapacityCheck::run_from_default_csv(
            &nodes, &fabric_ref, &phases,
        ) {
            Ok(report) => report.print_summary(),
            Err(report) => {
                report.print_summary();
                eprintln!(
                    "FabricCapacityCheck FAILED in phased mode: {} tile-type shortage(s)",
                    report.shortages.len()
                );
                std::process::exit(1);
            }
        }
        {
            let downtiled_dot = format!("{out_dir}/graph_downtiled.dot");
            DotGenerator::write_dot_graph(&nodes, None, &downtiled_dot, false);
            println!("Wrote downtiled graph → {downtiled_dot}");
        }

        let graph = ExpandSystolicArrayPass::run(nodes);

        let (all_nodes, packed_groups) = run_packing(graph);
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
        println!(
            "Groups after port-safe splitting: {} (was {n_packed})",
            safe_packed.len()
        );
        let output_name = format!("{out_dir}/graph");
        write_packing_dot(&output_name, &all_nodes, &safe_packed);
        write_packing_summary(&output_name, &safe_packed);

        let group_ctxs = compute_group_ctxs (&all_nodes, &safe_packed);
        let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };
        place_packed_phases(packed, &phases, out_dir);
    }

    println!("\nDone: {out_dir}");
}

fn main() {
    let args = env::args().collect::<Vec<String>>();
    let parsed = args::parse_args(&args);

    run_pipeline(
        &parsed.pb_file,
        &parsed.out_dir,
        parsed.dfsim,
        parsed.dfsim_only
    );
}
