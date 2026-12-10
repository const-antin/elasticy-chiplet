/*
 * This pass eliminates all "View" nodes in the graph.
 * The view node content is propagated to the Bufferize's input and then inlined
 * into the bufferize node. 
 * Supposed to run after streamify elimination.
 */

use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;

use crate::compiler::graph::{function::Operation, node_visitor::NodeVisitor, nodes::{Bufferize, EdgeID, Node, NodeID, NodeMeta, merged_chiplet_placement}};

pub struct EliminateViews {
// This is used to find an implied graph that is cut at streamify and
//  bufferize nodes.
    input_channel_to_output_channel: HashMap<EdgeID, Vec<EdgeID>>,
    path_with_view: HashMap<(EdgeID, EdgeID), (Operation, NodeMeta)>,
    marked_for_deletion: HashSet<NodeID>,
    rewrite_edges: HashMap<EdgeID, EdgeID>
} 

#[cfg(test)]
mod chiplet_metadata_tests {
    use super::*;
    use crate::compiler::graph::{function::{BaseOp, TypelessFunction, ValueType}, nodes::{Map, ChipletPlacement, next_id}};

    fn permute_buffer(conflict: bool) -> Vec<Box<dyn Node>> {
        let mid = ChannelID::new();
        let mut permute = Map::new(vec![ChannelID::new()], mid, TypelessFunction {
            operations: vec![(Operation::Permute { op: BaseOp::Variable(0, ValueType::Float), permute: vec![1, 0], transpose: false }, vec![0])],
            n_inputs: 1, n_outputs: 1,
        });
        permute.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let mut buffer = Bufferize::new_inlined_streamify(vec![mid], vec![ChannelID::new()], vec![ChannelID::new()],
            vec![ChannelID::new()], 1, vec![], false, None, next_id());
        if conflict { buffer.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 3, grid_rows: 0, grid_cols: 0 }); }
        vec![Box::new(permute), Box::new(buffer)]
    }

    #[test]
    fn chiplet_ownership_tagged_permute_moves_into_untagged_bufferize() {
        let nodes = EliminateViews::run(permute_buffer(false));
        assert_eq!(nodes.len(), 1);
        let buffer = nodes[0].as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(buffer.permute, vec![1, 0]);
        assert_eq!(buffer.meta.chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 }));
    }

    #[test]
    #[should_panic(expected = "EliminateViews: incompatible chiplet ownership")]
    fn chiplet_ownership_conflicting_permute_bufferize_is_rejected() {
        EliminateViews::run(permute_buffer(true));
    }
}

    impl EliminateViews {
        pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor_data = EliminateViews {
            input_channel_to_output_channel: HashMap::new(),
            path_with_view: HashMap::new(),
            marked_for_deletion: HashSet::new(),
            rewrite_edges: HashMap::new(),
        };
        
        // Get edges of implied program graph 
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor_data);
        });
        
        // For each path, find the associated view until we reach a
        // bufferize input. 
        // Process the nodes and remove the marked ones

        let mut views_of_channel: HashMap<ChannelID, Vec<(Operation, NodeMeta)>> = HashMap::new();

        let mut queue: Vec<_> = Vec::new();
        visitor_data.path_with_view.iter().for_each(|p| {
            queue.push(p.0.0);
        });

        let mut append_views_to_channel = 
            |old_channel, new_channel: EdgeID| {
                let view_of_node = visitor_data.path_with_view.get(&(old_channel, new_channel.clone())).cloned();
                let incoming_views = views_of_channel.get(&old_channel).cloned().unwrap_or_default();
                
                let total_views = incoming_views.into_iter().chain(view_of_node.into_iter()).collect::<Vec<_>>();

                views_of_channel.insert(new_channel.clone(), total_views);
        };

        while let Some(node) = queue.pop() {
            visitor_data
                .input_channel_to_output_channel
                .get(&node)
                .iter()
                .for_each(|outputs| {
                    outputs.iter().for_each(|o| {
                        append_views_to_channel(node, *o);
                        queue.push(o.clone());
                    })
                }
            );
        }

        println!("Views of channel: {:#?}", views_of_channel);

        // At this point, views have propagated to their bufferize's inputs. 
        let nodes = nodes.into_iter().filter(|node| {
            if visitor_data.marked_for_deletion.get(&node.get_id()).is_some() {
                return false;
            }
            true
        });

        // Remove views, but start with len(1) views first, so the rewiring is
        // correct. Starting in a non-sorted way would lead to unconnected 
        // channels.

        fn get_final_rewrite<'a>(el: &'a EdgeID, rewrite_edges: &'a HashMap<EdgeID, EdgeID>) -> &'a EdgeID {
            if let Some(target_edge) = rewrite_edges.get(el) {
                get_final_rewrite(target_edge, rewrite_edges)
            } else {
                el
            }
        }

        let final_rewrites = visitor_data.rewrite_edges.iter().map(|e| (e.0, get_final_rewrite(e.1, &visitor_data.rewrite_edges))).collect::<HashMap<_, _>>();

        let mut result_nodes = Vec::new();

        for mut node in nodes {
            if let Some(bufferize) = node.as_any_mut().downcast_mut::<Bufferize>() {
                let inputs = bufferize.get_inputs();
                bufferize.permute = Vec::new();

                for input in inputs {
                    let view_ops = views_of_channel.get(&input).cloned().unwrap_or_else(Vec::new);

                    if !view_ops.is_empty() {
                        println!("Bufferize node {} has views: {:?}", bufferize.get_id(), view_ops);
                        for (view, meta) in view_ops {
                            bufferize.meta.chiplet_placement = merged_chiplet_placement([&bufferize.meta, &meta])
                                .expect("EliminateViews: incompatible chiplet ownership in view/Bufferize fusion");
                            match view {
                                Operation::RepeatStatic(_) => {
                                    panic!("RepeatStatic should have already been eliminated while parsing the graph in lib.rs");
                                }
                                Operation::Permute{op: _base_op, permute, transpose} => {
                                    bufferize.permute = permute;
                                    bufferize.transpose = transpose;
                                }
                                _ => {panic!("Not a valid operation for a view");}
                            }
                        }
                    }
                }
            }
            result_nodes.push(node);
        }

        let nodes = result_nodes.into_iter().map(|mut node| {
            // Change input for nodes after the view node.
            for old_input in node.get_inputs() {
                if visitor_data.rewrite_edges.contains_key(&old_input) {
                    let new_input = final_rewrites.get(&old_input).unwrap();
                    node.rewrite_source(old_input, vec![**new_input]);
                }
            }
            node
        });

        nodes.into_iter().collect::<Vec<_>>()
    }
}
 
impl NodeVisitor for EliminateViews {
    // Default behavior: If input stream is a reference, output stream is a reference.
    fn default(&mut self, node: &dyn Node) -> Box<dyn std::any::Any> {
        let inputs = node.get_inputs();
        assert!(inputs.len() == 1, "default() only implements single input nodes.");
        node.get_inputs().iter().for_each(|input| {
            self.input_channel_to_output_channel.insert(input.clone(), node.get_outputs());
        });
        Box::new(())
    }

    fn visit_accum_big_tile(&mut self, _node: &crate::compiler::graph::nodes::AccumBigTile) -> Box<dyn std::any::Any> {
        Box::new(())
    }

    fn visit_accum(&mut self, _node: &crate::compiler::graph::nodes::Accum) -> Box<dyn std::any::Any> {
        Box::new(())
    }

    fn visit_bufferize(&mut self, _node: &crate::compiler::graph::nodes::Bufferize) -> Box<dyn std::any::Any> {
        Box::new(())
    }

    fn visit_concatenate(&mut self, node: &crate::compiler::graph::nodes::Concatenate) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        node.inputs.iter().for_each(|input| {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        });
        Box::new(())
    }

    fn visit_enumerate(&mut self, node: &crate::compiler::graph::nodes::Enumerate) -> Box<dyn std::any::Any> {
        // Reference stream only propagates to first output.
        assert!(node.inputs.len() == 1, "Enumerate node should only have one input.");
        self.input_channel_to_output_channel.insert(node.inputs[0], vec![node.outputs[0].clone()]);
        Box::new(())
    }

    fn visit_flatmap(&mut self, node: &crate::compiler::graph::nodes::FlatMap) -> Box<dyn std::any::Any> {
        if node.in_stream.is_some() {
            // Special case: Two reference streams can propagate differently.
            self.input_channel_to_output_channel.insert(node.in_stream.unwrap().clone(), vec![node.fn_send.unwrap().clone()]);
            self.input_channel_to_output_channel.insert(node.fn_rcv.clone(), vec![node.out_stream.clone()]);
        }
        Box::new(())
    }

    fn visit_map(&mut self, node: &crate::compiler::graph::nodes::Map) -> Box<dyn std::any::Any> {
        // TODO: We could make this here more precise. For instance,
        // the ID_A function only propagates the reference stream from the first input
        for input in node.inputs.iter() {
            self.input_channel_to_output_channel.insert(*input, vec![node.output.clone()]);
        }

        match &node.func.operations[0].0 {
            operation @ (crate::compiler::graph::function::Operation::RepeatStatic(_) 
            | crate::compiler::graph::function::Operation::ExpandStatic(_, _) 
            | crate::compiler::graph::function::Operation::Permute{ .. }) => {
                println!("Found a view node: {:?}", node);

                assert!(node.func.operations.len() == 1);
                self.path_with_view.insert((*node.inputs.iter().next().unwrap(), node.output), (operation.clone(), node.meta.clone()));
                self.marked_for_deletion.insert(node.id);

                assert!(node.inputs.len() == 1, "Map node should only have one input.");
                self.rewrite_edges.insert(node.output, node.inputs[0]);
            }
            _ => {}
        }
        Box::new(())
    }

    fn visit_shuffle(&mut self, node: &crate::compiler::graph::nodes::Shuffle) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input, vec![node.output]);
        Box::new(())
    }

    fn visit_partition(&mut self, node: &crate::compiler::graph::nodes::Partition) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        Box::new(())
    }

    fn visit_reassemble(&mut self, node: &crate::compiler::graph::nodes::Reassemble) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        for input in node.inputs.iter() {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        }
        Box::new(())
    }

    fn visit_repeat(&mut self, node: &crate::compiler::graph::nodes::Repeat) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        Box::new(())
    }

    fn visit_repeat_ref(&mut self, node: &crate::compiler::graph::nodes::RepeatRef) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]); 
        self.input_channel_to_output_channel.insert(node.count.clone(), vec![]); // There is no streamify here, kill.
        Box::new(())
    }

    fn visit_scan(&mut self, _node: &crate::compiler::graph::nodes::Scan) -> Box<dyn std::any::Any> {
        Box::new(())
    }

    fn visit_streamify(&mut self, _node: &crate::compiler::graph::nodes::Streamify) -> Box<dyn std::any::Any> {
        return Box::new(()); // Don't map anything here, since output is not a reference stream.
    }

    fn visit_unzip(&mut self, _node: &crate::compiler::graph::nodes::Unzip) -> Box<dyn std::any::Any> {
        panic!("Pass should run after Eliminate pass. No Unzip nodes should be present.")
    }

    fn visit_zip(&mut self, _node: &crate::compiler::graph::nodes::Zip) -> Box<dyn std::any::Any> {
        panic!("Pass should run after Eliminate pass. No Zip nodes should be present.")
    }

    fn visit_broadcast(&mut self, node: &crate::compiler::graph::nodes::Broadcast) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        Box::new(())
    }

    fn visit_flatten(&mut self, node: &crate::compiler::graph::nodes::Flatten) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        Box::new(())
    }

    fn visit_parallelize(&mut self, node: &crate::compiler::graph::nodes::Parallelize) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        Box::new(())
    }

    fn visit_promote(&mut self, node: &crate::compiler::graph::nodes::Promote) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        Box::new(())
    }

    fn visit_reshape(&mut self, node: &crate::compiler::graph::nodes::Reshape) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        Box::new(())
    }

    fn visit_repeat_static(&mut self, node: &crate::compiler::graph::nodes::RepeatStatic) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        Box::new(())
    }
}
