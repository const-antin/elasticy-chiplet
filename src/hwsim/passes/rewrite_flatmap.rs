// This pass eliminates Zipped Channels from IR. 
// Zipped channels can result from Zip and Enumerate operations.
// Unzip is a todo.

use std::collections::HashMap;

use dam::channel::ChannelID;
use hop::hop::graph::{node_visitor::NodeVisitor, nodes::Node};

pub struct RewriteFlatmap {
    id_map: HashMap<ChannelID, Vec<ChannelID>>
}

impl RewriteFlatmap {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor = RewriteFlatmap {
            id_map: HashMap::new()
        };

        // Build map from old channel IDs to now IDs.
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor);
        });

        // Remove header input/output from flatmap nodes.
        let mut nodes: Vec<_> = nodes.into_iter().map(move |node| {
            // If node is flatmap
            if let Some(flatmap) = node.as_any().downcast_ref::<hop::hop::graph::nodes::FlatMap>() {
                // Remove header input/output
                let new_flatmap = hop::hop::graph::nodes::FlatMap {
                    in_stream: None,
                    fn_send: None,
                    fn_rcv: flatmap.fn_rcv,
                    out_stream: flatmap.out_stream,
                    rank: flatmap.rank,
                };
                Box::new(new_flatmap)
            } else {
                node
            }
        }).collect();

        // Rewrite targets and sources to account for removed flatmap headers.
        nodes.iter_mut().for_each(|node| {
            // Rewrite targets
            for old_output in node.get_outputs() {
                if visitor.id_map.contains_key(&old_output) {
                    let new_outputs = visitor.id_map.get(&old_output).unwrap();
                    node.rewrite_target(old_output, new_outputs.clone());
                }
            }
            
            for old_inputs in node.get_inputs() {
                if visitor.id_map.contains_key(&old_inputs) {
                    let new_inputs = visitor.id_map.get(&old_inputs).unwrap();
                    node.rewrite_source(old_inputs, new_inputs.clone());
                }
            }
        });
        nodes
    }
}

impl NodeVisitor for RewriteFlatmap {
    fn visit_accum(&mut self, _node: &hop::hop::graph::nodes::Accum) {
        return;
    }

    fn visit_bufferize(&mut self, _node: &hop::hop::graph::nodes::Bufferize) {
        return;
    }

    fn visit_enumerate(&mut self, _node: &hop::hop::graph::nodes::Enumerate) {
        return;
    }

    fn visit_flatmap(&mut self, node: &hop::hop::graph::nodes::FlatMap) {
        // We remove the header portion of flatmap and connect its input directly to the body part.
        let in_stream = node.in_stream.unwrap();
        let fn_send = node.fn_send.unwrap();

        // Connect the input stream to the body of the flatmap.
        self.id_map.insert(in_stream, vec![fn_send]);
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
        return;
    }

    fn visit_zip(&mut self, _node: &hop::hop::graph::nodes::Zip) {
        return;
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