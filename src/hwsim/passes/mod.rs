// pub mod hop_lower;
pub mod eliminate_zip;
pub mod eliminate_streamify;
pub mod rewrite_flatmap;
pub mod eliminate_promote_flatmap;
pub mod throughput_ilses;
pub mod eliminate_views;
pub mod push_concat;

// use std::collections::HashMap;

// use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder};
// use eliminate_promote_flatmap::EliminatePromoteFlatMap;
// use eliminate_streamify::EliminateStreamify;
// use eliminate_views::EliminateViews;
// use eliminate_zip::EliminateZips;
// use push_concat::PushConcat;
// use hop_lower::Lowered;
// use rewrite_flatmap::RewriteFlatmap;
// use throughput_ilses::ThroughputIsles;
// use crate::hwsim::{dot::graph_dot, graph::nodes::{EdgeID, Node}, types::ScalarVec};

// pub fn run_all_passes<'a>(
//     mut nodes: Vec<Box<dyn Node>>, 
//     program_builder: ProgramBuilder<'a>, 
//     simd_map: &mut HashMap<ChannelID, usize>,
//     dot_path: Option<&str>) -> (ProgramBuilder<'a>, HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>, HashMap<EdgeID, ChannelID>) {
    
//     if let Some(path) = dot_path {
//         graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("{}/pass_{}.dot", path, 0), false);
//     }

//     // Run throughput isles pass
//     let throughput_isles = ThroughputIsles::run(&nodes);
//     // Invert the simd_map to create a map<usize, Vec<ChannelID>>
//     let mut inverted_simd_map: HashMap<usize, Vec<ChannelID>> = HashMap::new();
//     for (channel_id, simd_value) in throughput_isles.iter() {
//         inverted_simd_map.entry(*simd_value).or_default().push(*channel_id);
//     }

//     // println!("Throughput Isles: {:?}", throughput_isles);
    
//     // Optimization passes
//     let passes = [
//         EliminateZips::run,
//         EliminateStreamify::run,
//         EliminateViews::run,
//         PushConcat::run,
//         RewriteFlatmap::run,
//         EliminatePromoteFlatMap::run];
//     for (i, pass) in passes.into_iter().enumerate() {
        
//         nodes = pass(nodes);

//         let edge_annotations = nodes.iter().flat_map(|node| {
//             node.get_inputs().iter().enumerate().map(|(port, channelid)| {
//                 let text = format!("{:?} (Input Port {})", channelid, port);
//                 (channelid.clone(), text)
//             }).collect::<Vec<_>>()
//         }).collect::<HashMap<_, _>>();

//         if let Some(path) = dot_path {
//             graph_dot::DotGenerator::write_dot_graph(&nodes, Some(&edge_annotations), &format!("{}/pass_{}.dot", path, i+1), false);
//         }
//     }

//     Lowered::new(&nodes, program_builder, simd_map)
// }