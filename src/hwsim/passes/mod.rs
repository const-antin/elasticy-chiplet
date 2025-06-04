pub mod hop_lower;
pub mod eliminate_zip;
pub mod eliminate_streamify;
pub mod rewrite_flatmap;
pub mod eliminate_promote_flatmap;
pub mod throughput_ilses;
pub mod eliminate_views;
pub mod push_concat;
pub mod construct_reconfigurable_fabric;

use std::collections::HashMap;

use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder};
use eliminate_promote_flatmap::EliminatePromoteFlatMap;
use eliminate_streamify::EliminateStreamify;
use eliminate_views::EliminateViews;
use eliminate_zip::EliminateZips;
use push_concat::PushConcat;
use hop_lower::Lowered;
use rewrite_flatmap::RewriteFlatmap;
use throughput_ilses::ThroughputIsles;
use crate::hwsim::{dot::graph_dot, graph::nodes::{EdgeID, Node}};

use super::{hwlib::{instruction_table::{InstructionIdx, PortIdx}, pmu_utils}, types::ChannelMessage};

// Return type:
// (a) ProgramBuilder with the lowered program
// (b) Map of input stream IDs to (InstructionIdx, PortIdx). The (InstructionIdx, PortIdx) has to be prefixed to the inputs so they are routed correctly.
// (c) Input Ports
// (d) Map of output stream IDs to (Receiver<ChannelMessage>). These are the outputs. Keep in mind that the first output is
//     a instruction, and then the golden data arrives afterwards. 
pub fn run_all_passes<'a>(
    mut nodes: Vec<Box<dyn Node>>, 
    mut program_builder: ProgramBuilder<'a>,
    tile_size: usize,
    dot_path: Option<&str>) -> (ProgramBuilder<'a>, HashMap<EdgeID, (InstructionIdx, PortIdx)>, Vec<Sender<ChannelMessage>>, HashMap<EdgeID, Receiver<ChannelMessage>>) {
 
    if let Some(path) = dot_path {
        graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("{}/pass_{}.dot", path, 0), false);
    }
    // Run throughput isles pass
    let throughput_isles = ThroughputIsles::run(&nodes);
    // Invert the simd_map to create a map<usize, Vec<ChannelID>>
    let mut inverted_simd_map: HashMap<usize, Vec<ChannelID>> = HashMap::new();
    for (channel_id, simd_value) in throughput_isles.iter() {
        inverted_simd_map.entry(*simd_value).or_default().push(*channel_id);
    }
    // println!("Throughput Isles: {:?}", throughput_isles);
 
    // Optimization passes
    let passes = [
        EliminateZips::run,
        EliminateStreamify::run,
        EliminateViews::run,
        PushConcat::run,
        RewriteFlatmap::run,
        EliminatePromoteFlatMap::run];
    for (i, pass) in passes.into_iter().enumerate() {
     
        nodes = pass(nodes);
        let edge_annotations = nodes.iter().flat_map(|node| {
            node.get_inputs().iter().enumerate().map(|(port, channelid)| {
                let text = format!("{:?} (Input Port {})", channelid, port);
                (channelid.clone(), text)
            }).collect::<Vec<_>>()
        }).collect::<HashMap<_, _>>();
        if let Some(path) = dot_path {
            graph_dot::DotGenerator::write_dot_graph(&nodes, Some(&edge_annotations), &format!("{}/pass_{}.dot", path, i+1), false);
        }
    }
    let (hw_config, instruction_table, input_stream_map, output_stream_map) = Lowered::new(&nodes, tile_size);

    println!("Instruction Table: {:#?}", instruction_table);

    let num_pcus = instruction_table.total_pcus;
    let num_pmus = instruction_table.total_pmus;

    assert!(num_pcus > 0, "No PCUs found in the instruction table. Please check your program.");
    assert!(num_pmus > 0, "No PMUs found in the instruction table. Please check your program.");

    let pmu_config = pmu_utils::config::HwConfig { // Also TODO
        num_input_ports: 2,
        num_output_ports: 2,
        num_token_input_ports: 2,
        num_token_output_ports: 2,
    };

    let (receivers, senders) = construct_reconfigurable_fabric::construct_reconfigurable_fabric(
        &mut program_builder,
        input_stream_map.len(),
        output_stream_map.len(),
        instruction_table,
        num_pcus,
        hw_config.clone(),
        num_pmus,
        pmu_config,
    );

    let mut receiver_map = receivers.into_iter().enumerate().map(|(i, receiver)| {(i, receiver) }).collect::<HashMap<_, _>>();
    let outputs = output_stream_map.into_iter().map(|(id, rcv)| (rcv, receiver_map.remove(&(id as usize)).unwrap())).collect::<HashMap<_, _>>();
    assert!(receiver_map.is_empty(), "Not all receivers were consumed: {:?} are left", receiver_map.len());

    (program_builder, 
        input_stream_map,
        senders,
        outputs
    )
}