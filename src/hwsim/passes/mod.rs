pub mod hop_lower;
pub mod eliminate_zip;
pub mod eliminate_streamify;
pub mod rewrite_flatmap;
pub mod eliminate_promote_flatmap;
pub mod throughput_ilses;
pub mod eliminate_views;
pub mod push_concat;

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
use crate::hwsim::{dot::graph_dot, graph::nodes::{EdgeID, Node}, types::ScalarVec};

use super::dot::hw_dot;


pub fn run_all_passes(
    mut nodes: Vec<Box<dyn Node>>, 
    program_builder: &mut ProgramBuilder, 
    simd_map: &mut HashMap<ChannelID, usize>,
    dot_path: Option<&str>) -> (HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>, HashMap<EdgeID, ChannelID>) {
    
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

        if let Some(path) = dot_path {
            graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("{}/pass_{}.dot", path, i+1), false);
        }
    }

    let lowered = Lowered::new(&nodes, program_builder, simd_map);
    let hardware = lowered.0;
    let interface = (lowered.1, lowered.2, lowered.3);

    if let Some(path) = dot_path {
        let mut gen = hw_dot::DotGenerator::new(false);
        gen.add_hardware(&hardware.pcus, &hardware.pmus);
        gen.write_dot_graph(&format!("{}/pass_{}_hw.dot", path, passes.len()+1));
    }

    hardware.pcus.into_iter().for_each(|pcu| {
       program_builder.add_child(pcu);
    });

    hardware.pmus.into_iter().for_each(|pmu| {
        program_builder.add_child(pmu);
    });

    interface
    
}