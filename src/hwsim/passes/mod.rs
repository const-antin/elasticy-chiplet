pub mod annotate_buffer_token_promotion;
pub mod construct_reconfigurable_fabric;
// pub mod convert_to_static_bluespec_pass;
pub mod broadcast_to_tree;
pub mod contract_experts;
// pub mod convert_to_dynamic_bluespec_pass;
// pub mod determine_tile_size;
pub mod downtiler;
pub mod flexible_downtiler;
pub mod eliminate_promote_flatmap;
pub mod eliminate_streamify;
pub mod eliminate_views;
pub mod eliminate_zip;
pub mod hop_lower;
pub mod nodetype;
pub mod packed_codegen;
pub mod packing;
pub mod packing_sweep;
pub mod packed_packing;
pub mod partition_to_tree;
pub mod parallelism_adapters;
pub mod port_assignment;
mod prepack_reader_plan;
pub mod prepack_df_sim;
pub mod push_concat;
pub mod push_transpose;
pub mod reassemble_to_tree;
pub mod rewrite_flatmap;
pub mod eager_merge_to_tree;
pub mod throughput_ilses;
pub mod template_gen;
pub mod placer;
pub mod fabric_io;
pub mod fabric_capacity_check;
pub mod exp_taylor_pass;
pub mod exp_silu_pass;
pub mod expand_systolic_array;
pub mod insert_extra_bufferizes;
pub mod moe_accelerator_placement;
pub mod large_gemm;

use std::collections::HashMap;

use crate::{
    hwsim::{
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
use hop_lower::Lowered;
use push_concat::PushConcat;
use rewrite_flatmap::RewriteFlatmap;
use throughput_ilses::ThroughputIsles;

use super::{
    hwlib::instruction_table::{InstructionIdx, PortIdx},
    types::ChannelMessage,
};

// Return type:
// (a) ProgramBuilder with the lowered program
// (b) Map of input stream IDs to (InstructionIdx, PortIdx). The (InstructionIdx, PortIdx) has to be prefixed to the inputs so they are routed correctly.
// (c) Input Ports
// (d) Map of output stream IDs to (Receiver<ChannelMessage>). These are the outputs. Keep in mind that the first output is
//     a instruction, and then the golden data arrives afterwards.
pub fn run_all_passes<'a>(
    mut nodes: Vec<Box<dyn Node>>,
    program_builder: ProgramBuilder<'a>,
    tile_size: usize,
    par_factor: usize,
    dot_path: Option<&str>,
) -> (
    ProgramBuilder<'a>,
    HashMap<EdgeID, (InstructionIdx, PortIdx)>,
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
    mut program_builder: ProgramBuilder<'a>,
    nodes: Vec<Box<dyn Node>>,
    tile_size: usize,
) -> (
    ProgramBuilder<'a>,
    HashMap<EdgeID, (InstructionIdx, PortIdx)>,
    Vec<Sender<ChannelMessage>>,
    HashMap<EdgeID, Receiver<ChannelMessage>>,
) {
    // Export I/O elements
    let (address_readers, nodes): (Vec<Box<dyn Node>>, Vec<Box<dyn Node>>) = nodes
        .into_iter()
        .partition(|n| n.as_any().downcast_ref::<AddressReader>().is_some());
    let address_readers = address_readers
        .into_iter()
        .map(|n| n.as_any().downcast_ref::<AddressReader>().unwrap().clone())
        .collect::<Vec<_>>();
    let (address_writers, nodes): (Vec<Box<dyn Node>>, Vec<Box<dyn Node>>) = nodes
        .into_iter()
        .partition(|n| n.as_any().downcast_ref::<AddressWriter>().is_some());
    let _address_writers = address_writers
        .into_iter()
        .map(|n| n.as_any().downcast_ref::<AddressWriter>().unwrap().clone())
        .collect::<Vec<_>>();

    let (hw_config, instruction_table, input_stream_map, output_stream_map) =
        Lowered::new(&nodes, tile_size);

    println!("Output Stream Map: {:#?}", output_stream_map);
    println!("Instruction Table: {:#?}", instruction_table);

    let num_pcus = instruction_table.total_pcus + 1;
    let num_pmus = instruction_table.total_pmus;

    let (receivers, senders) = construct_reconfigurable_fabric::construct_reconfigurable_fabric(
        &mut program_builder,
        input_stream_map.len(),
        output_stream_map.len(),
        instruction_table,
        num_pcus,
        hw_config.clone(),
        num_pmus,
    );

    let mut receiver_map = receivers
        .into_iter()
        .enumerate()
        .map(|(i, receiver)| (i, receiver))
        .collect::<HashMap<_, _>>();
    let outputs = output_stream_map
        .into_iter()
        .map(|(id, rcv)| (rcv, receiver_map.remove(&(id as usize)).unwrap()))
        .collect::<HashMap<_, _>>();
    assert!(
        receiver_map.is_empty(),
        "Not all receivers were consumed: {:?} are left",
        receiver_map.len()
    );

    println!("Address Readers: {:#?}", address_readers);
    println!("Input Stream Map: {:#?}", input_stream_map);
    /*
    for address_reader in address_readers.iter().filter(|n| n.data.is_some()) {
        for (port_idx, port) in address_reader.get_outputs().iter().enumerate() {
            let instruction_idx = input_stream_map.remove(port).unwrap();

            let inner_data = tiled_tensor_to_step(
                address_reader.data.as_ref().unwrap().view(),
                format!("address_reader_{:?}", instruction_idx),
            )
            .into_iter()
            .enumerate()
            .filter_map(|(idx, msg)| {
                if idx % address_reader.get_outputs().len() == port_idx {
                    Some(msg)
                } else {
                    None
                }
            })
            .collect::<Vec<_>>();

            let tail = ChannelMessage::End;

            let data: Vec<ChannelMessage> =
                std::iter::once(ChannelMessage::Instruction(instruction_idx))
                    .chain(inner_data)
                    .chain(std::iter::once(tail))
                    .collect();

            println!("Address Reader Port {:?} will send {:?}", port, data);
            program_builder.add_child(GeneratorContext::new(
                move || {
                    Box::new(data.into_iter())
                        as Box<dyn Iterator<Item = ChannelMessage> + Send + Sync>
                },
                senders.remove(0),
            ));
            println!("Added generator for address reader port {:?}", port);
        }
    } */

    // for address_writer in address_writers.iter().filter(|n| n.data.is_none()) {
    //     let (output_snd, output_rcv) = program_builder.unbounded();
    //     let merger = MergerContext::new(
    //         address_writer.get_inputs().iter().map(|port| outputs.remove(&port).unwrap()).collect(),
    //         output_snd,
    //     );
    //     let printer = PrinterContext::new(output_rcv);
    //     program_builder.add_child(merger);
    //     program_builder.add_child(printer);
    // }

    (program_builder, input_stream_map, senders, outputs)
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
