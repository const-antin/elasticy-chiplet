/*
 * This pass inlines the streamify function into its original bufferize
 * node, which contains the data that is supposed to be streamified.
 *
 * Example: Something like this in the graph:
 *
 *     Data In  ┌─────────┐Token     ┌─────────┐ Data Out
 *            ──┼Bufferize┼─── .... ─┼Streamify┼──
 *              └─────────┘          └─────────┘
 *
 * Becomes
 *                      ┌─────────┐
 *     Data In   ───────┼         ┼───────  Token Out   
 *                      │         │
 *                      │Bufferize│
 *                      │         │
 *     Token In  ───────┼         ┼───────  Data Out    
 *                      └─────────┘
 *                                 
 * Limitations: It currently does not support streamify nodes with
 * multiple bufferize sources.                  
 */

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::graph::{node_visitor::NodeVisitor, nodes::{Bufferize, Node}};

pub struct EliminateStreamify {
    input_channel_to_output_channel: HashMap<ChannelID, Vec<ChannelID>>,

    // Contains all channels that can contain tokens produced by a bufferize node
    bufferize_token_output_to_streamify_input: HashMap<ChannelID, Vec<ChannelID>>, 

    // Contains all bufferize node token channels. 
    bufferize_token_outputs: HashSet<ChannelID>, 
}

impl EliminateStreamify {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut annotate_bufferize = EliminateStreamify {
            input_channel_to_output_channel: HashMap::new(),
            bufferize_token_output_to_streamify_input: HashMap::new(),
            bufferize_token_outputs: HashSet::new(),
        };

        // Build Input->Output map and Bufferize Token Output set
        nodes.iter().for_each(|node| {
            node.accept(&mut annotate_bufferize);
        });
 
        // Build Bufferize Output -> Streamify Output map
        for token_output in annotate_bufferize.bufferize_token_outputs.iter() {
            let mut queue = vec![token_output.clone()];
            let mut visited = HashSet::new();
            while !queue.is_empty() {
                let current = queue.pop().unwrap();
                if visited.contains(&current) {
                    continue;
                }
                visited.insert(current.clone());
                

                if let Some(outputs) = annotate_bufferize
                    .input_channel_to_output_channel.get(&current) {
                        for output in outputs.iter() {
                            queue.push(output.clone());
                        }
                } else {
                    // This node does not forward the reference stream. It must be a streamify node.
                    annotate_bufferize
                        .bufferize_token_output_to_streamify_input
                        .entry(token_output.clone())
                        .or_insert(vec![])
                        .append(&mut vec![current.clone()]);

                }
            }
        }

        // Now we know all the streamify outputs associated with a bufferize token output.
        // This information can be used to rewrite the bufferize nodes to include the streamify nodes.
        // We assume that each streamify node is fed by exactly one bufferize node.
        // One bufferize node can feed multiple streamify nodes though.
        
        let mut token_input_to_streamify_output = HashMap::<ChannelID, ChannelID>::new();

        // Now we can remove all streamify nodes. Edit bufferize nodes to include channel ids from streamify nodes. 
        let nodes: Vec<_> = nodes.into_iter().filter(|node| {
            if let Some(s) = node.as_any().downcast_ref::<crate::hwsim::graph::nodes::Streamify>() {
                token_input_to_streamify_output.insert(s.input.clone(), s.output.clone());
                return false;
            }
            return true;
        }).collect();

        // Rewrite bufferize nodes to include ChannelIDs from streamify nodes.
        let nodes = nodes.into_iter().map(|node| {
            match node.as_any().downcast_ref::<crate::hwsim::graph::nodes::Bufferize>() {
                Some(bufferize) => {
                    Box::new(Bufferize {
                        data_input: bufferize.data_input.clone(),
                        token_output: bufferize.token_output.clone(),
                        data_outputs: annotate_bufferize
                            .bufferize_token_output_to_streamify_input
                            .get(&bufferize.token_output)
                            .unwrap().iter()
                            .flat_map(|c| token_input_to_streamify_output.get(c)) 
                            // The token output might go into a RepeatRef, which is not a streamify node. If this is 
                            // the case, we do not need to add another data output.
                            .cloned().collect(),
                        token_requests: annotate_bufferize
                            .bufferize_token_output_to_streamify_input
                            .get(&bufferize.token_output).unwrap().clone(),
                        rank: bufferize.rank,
                        size: bufferize.size,
                    })
                }
                None => node,
            }
        }).collect();
        nodes
    }
}

impl NodeVisitor for EliminateStreamify{
    // Default behavior: If input stream is a reference, output stream is a reference.
    fn default(&mut self, node: &dyn Node) {
        let inputs = node.get_inputs();
        assert!(inputs.len() == 1, "default() only implements single input nodes.");
        node.get_inputs().iter().for_each(|input| {
            self.input_channel_to_output_channel.insert(input.clone(), node.get_outputs());
        });
    }

    fn visit_accum(&mut self, _node: &crate::hwsim::graph::nodes::Accum) {
        return;
    }
    
    fn visit_bufferize(&mut self, node: &crate::hwsim::graph::nodes::Bufferize) {
        self.bufferize_token_outputs.insert(node.token_output.clone());
    }

    fn visit_enumerate(&mut self, node: &crate::hwsim::graph::nodes::Enumerate) {
        // Reference stream only propagates to first output.
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output[0].clone()]);
    }

    fn visit_flatmap(&mut self, node: &crate::hwsim::graph::nodes::FlatMap) {
        // Special case: Two reference streams can propagate differently.
        self.input_channel_to_output_channel.insert(node.in_stream.unwrap().clone(), vec![node.fn_send.unwrap().clone()]);
        self.input_channel_to_output_channel.insert(node.fn_rcv.clone(), vec![node.out_stream.clone()]);
    }

    fn visit_map(&mut self, _node: &crate::hwsim::graph::nodes::Map) {
        return;
    }

    fn visit_partition(&mut self, node: &crate::hwsim::graph::nodes::Partition) {
        // Reference streams are only allowed in Data input.
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
    }

    fn visit_reassemble(&mut self, node: &crate::hwsim::graph::nodes::Reassemble) {
        // Reference streams are only allowed in Data input.
        for input in node.inputs.iter() {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        }
    }

    fn visit_repeat(&mut self, node: &crate::hwsim::graph::nodes::Repeat) {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
    }

    fn visit_repeat_ref(&mut self, node: &crate::hwsim::graph::nodes::RepeatRef) {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]); 
        self.input_channel_to_output_channel.insert(node.count.clone(), vec![]); // There is no streamify here, kill.
    }

    fn visit_scan(&mut self, _node: &crate::hwsim::graph::nodes::Scan) {
        panic!("Not implemented yet. Should scan be able to handle reference streams?")
    }

    fn visit_streamify(&mut self, _node: &crate::hwsim::graph::nodes::Streamify) {
        return; // Don't map anything here, since output is not a reference stream.
    }

    fn visit_unzip(&mut self, _node: &crate::hwsim::graph::nodes::Unzip) {
        panic!("Pass should run after Eliminate pass. No Unzip nodes should be present.")
    }

    fn visit_zip(&mut self, _node: &crate::hwsim::graph::nodes::Zip) {
        panic!("Pass should run after Eliminate pass. No Zip nodes should be present.")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::graph::nodes::{Bufferize, Partition, Repeat, Streamify};

    #[test]
    fn test_simple_annotation() {
        let cids = (0..3).map(|_| ChannelID::new()).collect::<Vec<ChannelID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 0)),
            Box::new(Streamify::new(cids[1].clone(), cids[2].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 1);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().data_outputs[0] == cids[2]);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().token_requests[0] == cids[1]);
    }

    #[test]
    fn test_annotation_with_repeat() {
        let cids = (0..5).map(|_| ChannelID::new()).collect::<Vec<ChannelID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 0)),
            Box::new(Repeat::new(cids[1].clone(), cids[4].clone(), cids[2].clone())),
            Box::new(Streamify::new(cids[2].clone(), cids[3].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 2);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().data_outputs[0] == cids[3]);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().token_requests[0] == cids[2]);
    }

    #[test]
    fn test_annotation_with_partition() {
        let cids = (0..7).map(|_| ChannelID::new()).collect::<Vec<ChannelID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 0)),
            Box::new(Partition::new(cids[1].clone(), cids[6].clone(), vec![cids[2].clone(), cids[3].clone()], 1)),
            Box::new(Streamify::new(cids[2].clone(), cids[4].clone())),
            Box::new(Streamify::new(cids[3].clone(), cids[5].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 2);
        
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().data_outputs[0] == cids[5]);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().data_outputs[1] == cids[4]);
        
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().token_requests[0] == cids[3]);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().token_requests[1] == cids[2]);
    }
}