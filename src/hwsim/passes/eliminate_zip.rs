// This pass eliminates Zipped Channels from IR. 
// Zipped channels can result from Zip and Enumerate operations.
// Unzip is a todo.

use std::collections::HashMap;

use dam::channel::ChannelID;
use hop::hop::graph::{node_visitor::NodeVisitor, nodes::Node};

pub struct EliminateZips {
    id_map: HashMap<ChannelID, Vec<ChannelID>>
}

impl EliminateZips {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor = EliminateZips {
            id_map: HashMap::new()
        };

        // Build map from old channel IDs to now IDs.
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor);
        });

        // Filter out nodes that are zip, unzip.
        let mut nodes: Vec<_> = nodes.into_iter().filter(|node| {
            // Element instanceof Zip
            if let Some(_zip) = node.as_any().downcast_ref::<hop::hop::graph::nodes::Zip>() {
                return false;
            } 
            if let Some(_) = node.as_any().downcast_ref::<hop::hop::graph::nodes::Unzip>() {
                return false;
            }
            return true;
        }).collect();
        
        // Rewrite targets and sources to account for removed zip, unzip nodes.
        nodes.iter_mut().for_each(|node| {
            // Rewrite targets
            for old_output in node.get_outputs() {
                if visitor.id_map.contains_key(&old_output) {
                    let new_outputs = visitor.id_map.get(&old_output).unwrap();
                    node.rewrite_target(old_output, new_outputs.clone());
                }
            }
            
            // Rewrite sources
            for old_input in node.get_inputs() {
                if visitor.id_map.contains_key(&old_input) {
                    let new_inputs = visitor.id_map.get(&old_input).unwrap();
                    node.rewrite_source(old_input, new_inputs.clone());
                }
            }
        });
        nodes
    }
}

impl NodeVisitor for EliminateZips {
    fn visit_accum(&mut self, _node: &hop::hop::graph::nodes::Accum) {
        return;
    }

    fn visit_bufferize(&mut self, _node: &hop::hop::graph::nodes::Bufferize) {
        return;
    }

    fn visit_enumerate(&mut self, node: &hop::hop::graph::nodes::Enumerate) {
        // We currently only support enumerating a singular Value.
        // No hierarchical constructs like Zip(Enumerate(xy)) are supported.

        let old_output = node.output[0];
        let new_ids = vec![ChannelID::new(), ChannelID::new()];
        self.id_map.insert(old_output, new_ids);
    }

    fn visit_flatmap(&mut self, _node: &hop::hop::graph::nodes::FlatMap) {
        return;
    }

    fn visit_flatten(&mut self, _node: &hop::hop::graph::nodes::Flatten) {
        return;
    }

    fn visit_fnblock(&mut self, _node: &hop::hop::graph::nodes::FnBlock) {
        return;
    }

    fn visit_map(&mut self, _node: &hop::hop::graph::nodes::Map) {
        return;
    }

    fn visit_partition(&mut self, _node: &hop::hop::graph::nodes::Partition) {
        return;
    }

    fn visit_promote(&mut self, _node: &hop::hop::graph::nodes::Promote) {
        return;
    }

    fn visit_reassemble(&mut self, _node: &hop::hop::graph::nodes::Reassemble) {
        return;
    }

    fn visit_repeat(&mut self, _node: &hop::hop::graph::nodes::Repeat) {
        return;
    }

    fn visit_reshape(&mut self, _node: &hop::hop::graph::nodes::Reshape) {
        return;
    }

    fn visit_scan(&mut self, _node: &hop::hop::graph::nodes::Scan) {
        return;
    }

    fn visit_unzip(&mut self, _node: &hop::hop::graph::nodes::Unzip) {
        todo!("No eliminate for unzip implemented yet.");
    }

    fn visit_zip(&mut self, node: &hop::hop::graph::nodes::Zip) {
        // We currently only support zipping two channels.
        // No hierarchical zipping.
        let old_output = node.output[0];
        let new_ids = vec![node.input1, node.input2];
        self.id_map.insert(old_output, new_ids);
    }
    
    fn visit_streamify(&mut self, _node: &hop::hop::graph::nodes::Streamify) {
        return;
    }
    
    fn visit_broadcast(&mut self, _node: &hop::hop::graph::nodes::Broadcast) {
        return;
    }
    
    fn visit_repeat_ref(&mut self, _node: &hop::hop::graph::nodes::RepeatRef) {
        return;
    }
}