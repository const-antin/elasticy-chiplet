pub mod annotate_buffer_token_promotion;
// pub mod construct_reconfigurable_fabric;  // Removed: depends on hwlib
// pub mod convert_to_static_bluespec_pass;
pub mod binarymap_to_append;
pub mod broadcast_to_tree;
pub mod contract_experts;
pub mod contract_kv_cache;
// pub mod convert_to_dynamic_bluespec_pass;
// pub mod determine_tile_size;
pub mod downtiler;
pub mod flexible_downtiler;
pub mod eliminate_promote_flatmap;
pub mod eliminate_singleton_broadcast;
pub mod eliminate_streamify;
pub mod eliminate_views;
pub mod eliminate_zip;
// pub mod hop_lower;  // Removed: depends on hwlib
pub mod nodetype;
pub mod codegen_config;
pub mod bsv_address_stream;
pub mod packed_codegen;
pub mod operator_dfsim;
pub mod local_stream_ids;
pub mod packing;
pub mod packed_packing;
pub mod partition_to_tree;
pub mod parallelism_adapters;
pub mod port_assignment;
pub mod scan_pmu;
mod prepack_reader_plan;
#[path = "../../../../rustsim/prepack_df_sim.rs"]
pub mod prepack_df_sim;
pub mod push_concat;
pub mod push_transpose;
pub mod reassemble_to_tree;
pub mod rewrite_flatmap;
pub mod eager_merge_to_tree;
pub mod throughput_ilses;
pub mod fabric;
pub mod placer;
pub mod fabric_io;
pub mod fabric_capacity_check;
pub mod exp_taylor_pass;
pub mod exp_silu_pass;
pub mod expand_systolic_array;
pub mod moe_accelerator_placement;
pub mod large_gemm;

use std::collections::HashMap;

use crate::{
    compiler::{
        dot::graph_dot,
        graph::nodes::{AddressReader, AddressWriter, EdgeID, Node},
    },
    // test::tensor_to_step::{tensor_to_step, tiled_tensor_to_step},
};
use dam::{
    channel::{ChannelID, Receiver, Sender},
    simulation::ProgramBuilder,
};
use eliminate_promote_flatmap::EliminatePromoteFlatMap;
use eliminate_streamify::EliminateStreamify;
use eliminate_views::EliminateViews;
use eliminate_zip::EliminateZips;
// use hop_lower::Lowered;  // Removed: depends on hwlib
use push_concat::PushConcat;
use rewrite_flatmap::RewriteFlatmap;
use throughput_ilses::ThroughputIsles;

use super::types::ChannelMessage;

// Removed hwlib types - InstructionIdx, PortIdx - they're no longer available

// Return type:
// (a) ProgramBuilder with the lowered program
// (b) Map of input stream IDs to (usize, usize) - placeholder for removed hwlib types
// (c) Input Ports
// (d) Map of output stream IDs to (Receiver<ChannelMessage>). These are the outputs.
pub fn run_all_passes<'a>(
    mut nodes: Vec<Box<dyn Node>>,
    program_builder: ProgramBuilder<'a>,
    tile_size: usize,
    par_factor: usize,
    dot_path: Option<&str>,
) -> (
    ProgramBuilder<'a>,
    HashMap<EdgeID, (usize, usize)>,
    Vec<Sender<ChannelMessage>>,
    HashMap<EdgeID, Receiver<ChannelMessage>>,
) {
    if let Some(path) = dot_path {
        graph_dot::DotGenerator::write_dot_graph(
            &nodes,
            None,
            &format!("{}/pass_{}.dot", path, 0),
            false,
        );
    }
    // Run throughput isles pass
    let throughput_isles = ThroughputIsles::run(&nodes);
    // Invert the simd_map to create a map<usize, Vec<ChannelID>>
    let mut inverted_simd_map: HashMap<usize, Vec<ChannelID>> = HashMap::new();
    for (channel_id, simd_value) in throughput_isles.iter() {
        inverted_simd_map
            .entry(*simd_value)
            .or_default()
            .push(*channel_id);
    }
    // println!("Throughput Isles: {:?}", throughput_isles);

    // Optimization passes
    let passes = [
        EliminateZips::run,
        EliminateStreamify::run,
        EliminateViews::run,
        PushConcat::run,
        RewriteFlatmap::run,
        EliminatePromoteFlatMap::run,
    ];
    for (i, pass) in passes.into_iter().enumerate() {
        nodes = pass(nodes);
        let edge_annotations = nodes
            .iter()
            .flat_map(|node| {
                let mut edge_annotations = HashMap::new();

                // // Add input port annotations
                // node.get_inputs().iter().enumerate().for_each(|(port, channelid)| {
                //     let text = format!("{:?} (Input Port {})", channelid, port);
                //     edge_annotations.entry(channelid.clone()).or_insert_with(Vec::new).push(text);
                // });

                // Add output port annotations
                node.get_outputs()
                    .iter()
                    .enumerate()
                    .for_each(|(port, channelid)| {
                        let text = format!("{:?} (Output Port {})", channelid, port);
                        edge_annotations
                            .entry(channelid.clone())
                            .or_insert_with(Vec::new)
                            .push(text);
                    });

                edge_annotations
            })
            .collect::<HashMap<_, _>>();

        // Combine multiple annotations for the same channel
        let edge_annotations = edge_annotations
            .into_iter()
            .map(|(k, v)| (k, v.join("\n")))
            .collect::<HashMap<_, _>>();
        if let Some(path) = dot_path {
            graph_dot::DotGenerator::write_dot_graph(
                &nodes,
                Some(&edge_annotations),
                &format!("{}/pass_{}.dot", path, i + 1),
                false,
            );
        }
    }

    println!("Par_factor: {}", par_factor);
    // Retile the graph
    // nodes = retiler::retile(nodes, par_factor);
    let edge_annotations: HashMap<ChannelID, Vec<String>> = HashMap::new();
    /*nodes
            .iter()
            .flat_map(|node| {
                let mut edge_annotations = HashMap::new();

                // // Add input port annotations
                // node.get_inputs().iter().enumerate().for_each(|(port, channelid)| {
                //     let text = format!("{:?} (Input Port {})", channelid, port);
                //     edge_annotations.entry(channelid.clone()).or_insert_with(Vec::new).push(text);
                // });

                // Add output port annotations
                node.get_outputs()
                    .iter()
                    .enumerate()
                    .for_each(|(port, channelid)| {
                        let text = format!("{:?} (Output Port {})", channelid, port);
                        edge_annotations
                            .entry(channelid.clone())
                            .or_insert_with(Vec::new)
                            .push(text);
                    });

                edge_annotations
            })
            .collect::<HashMap<_, _>>();
    */

    let edge_annotations = edge_annotations
        .into_iter()
        .map(|(k, v)| (k, v.join("\n")))
        .collect::<HashMap<_, _>>();
    if let Some(path) = dot_path {
        graph_dot::DotGenerator::write_dot_graph(
            &nodes,
            Some(&edge_annotations),
            &format!("{}/pass_{}.dot", path, passes.len() + 1),
            false,
        );
    }

    to_hardware_and_simulate(program_builder, nodes, tile_size)
}

pub fn to_hardware_and_simulate<'a>(
    program_builder: ProgramBuilder<'a>,
    _nodes: Vec<Box<dyn Node>>,
    _tile_size: usize,
) -> (
    ProgramBuilder<'a>,
    HashMap<EdgeID, (usize, usize)>,
    Vec<Sender<ChannelMessage>>,
    HashMap<EdgeID, Receiver<ChannelMessage>>,
) {
    // hwlib has been removed - this function is now a stub
    // The hardware simulation functionality is no longer available
    panic!("to_hardware_and_simulate is no longer available - hwlib has been removed");
}

// #[context_macro]
// pub struct MergerContext {
//     inputs: Vec<Receiver<ChannelMessage>>,
//     output: Sender<ChannelMessage>
// }

// impl MergerContext {
//     fn new(inputs: Vec<Receiver<ChannelMessage>>, output: Sender<ChannelMessage>) -> Self {
//         let me = Self { inputs, output, context_info: Default::default() };
//         me.inputs.iter().for_each(|input| {
//             input.attach_receiver(&me);
//         });
//         me.output.attach_sender(&me);
//         me
//     }
// }

// impl Context for MergerContext {
//     fn run(&mut self) {
//         loop {
//             for input in self.inputs.iter() {
//                 let data = input.dequeue(&self.time);
//                 match data {
//                     Ok(data) => {
//                         self.output.enqueue(&self.time, data).unwrap();
//                     }
//                     Err(_) => {
//                         return;
//                     }
//                 }
//             }
//         }
//     }
// }

pub mod fold_static_token_loops;

pub mod io_prefetch;
