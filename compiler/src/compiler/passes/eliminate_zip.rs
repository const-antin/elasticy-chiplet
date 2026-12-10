/* This compiler pass eliminates channels that contain zipped data 
 * -----------------------------------------------------------------
 * Example:          this           becomes          this
 *          ┌────────┐     ┌───────┐                      ┌───────┐
 * a  ──────┼        │(a,b)│       │              a  ─────┼       │
 *          │  Zip   ┼─────┼  Map  │                      │  Map  │
 * b  ──────┼        │     │       │              b  ─────┼       │
 *          └────────┘     └───────┘                      └───────┘
 * -----------------------------------------------------------------
 * and                this           becomes          this                                                                
 *          ┌────────┐     ┌───────┐       ┌────────┐  a  ┌───────┐
 *          │        │(a,b)│       │       │        ┼─────┼       │
 * a  ──────┼  Enum  ┼─────┼  Acc  │       │  Enum  │     │  Acc  │
 *          │        │     │       │       │        ┼─────┼       │
 *          └────────┘     └───────┘       └────────┘  b  └───────┘
 *
 * Limitations: I did not encounter an unzip note in an actual STeP
 *              program yet, so it does not support those.         
 */

use std::collections::HashMap;

use dam::channel::ChannelID;
use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::Node};

pub struct EliminateZips {
    id_map: HashMap<ChannelID, Vec<ChannelID>>,
}

impl EliminateZips {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor = EliminateZips {
            id_map: HashMap::new(), 
        };

        // Build map from old channel IDs to now IDs.
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor);
        });

        // Filter out nodes that are zip, unzip.
        let mut nodes: Vec<_> = nodes.into_iter().filter(|node| {
            // Element instanceof Zip
            if let Some(_zip) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Zip>() {
                return false;
            } 
            if let Some(_) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Unzip>() {
                return false;
            }
            return true;
        }).collect();
        
        // Rewrite targets and sources to account for removed zip, unzip nodes.
        nodes.iter_mut().for_each(|node| {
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

        // Right now, nested enumerates are still not transformed properly. 
        // We work our way through the nest from the first enumerates (which only
        // have one input) to the next enumerates (which always have more than one input).
        // Then, we reroute all second enumerate inputs to the end of the chain.
        let (nodes, first_enumerates) = nodes.into_iter().partition::<Vec<_>, _>(|node| {
            if let Some(enumerate) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Enumerate>() {
                if enumerate.inputs.len() == 1 {
                    return false;
                }
            }
            return true;
        });

        let mut nodes = nodes.into_iter().map(|n| (n.get_id(), n)).collect::<HashMap<_, _>>();
        
        let input_channel_to_node = nodes.iter().flat_map(|(id, n)| {
            n.get_inputs().clone().into_iter().map(move |input| (input, id.clone()))
        }).collect::<HashMap<_, _>>();

        first_enumerates.iter().for_each(|f| {
            let mut index_outputs = vec![f.get_outputs()[0]];

            let mut queue = input_channel_to_node.get(&&index_outputs[0]).into_iter().cloned().collect::<Vec<_>>();
            while !queue.is_empty() {
                let current = queue.remove(0);
                let mut node = nodes.remove(&current).unwrap();

                if let Some(enumerate) = node.as_any_mut().downcast_mut::<crate::compiler::graph::nodes::Enumerate>() {
                    // We're in the middle of the chain.
                    // Unhook one of the inputs
                    enumerate.inputs.remove(0);

                    // Add index output to 
                    index_outputs.push(enumerate.outputs[0]);
                    queue.push(input_channel_to_node.get(&enumerate.outputs[0]).unwrap().clone());
                } else {
                    // We're at the end of the chain.
                    node.rewrite_source(*index_outputs.last().unwrap(), index_outputs.clone());
                }

                nodes.insert(node.get_id(), node);
            }
        });

        let nodes = nodes.into_iter().map(|(_, n)| n).chain(first_enumerates.into_iter()).collect::<Vec<_>>();
        nodes
    }
}

impl NodeVisitor for EliminateZips {
    fn visit_enumerate(&mut self, node: &crate::compiler::graph::nodes::Enumerate) -> Box<dyn std::any::Any> {
        // We currently only support enumerating a singular Value.
        // No hierarchical constructs like Zip(Enumerate(xy)) are supported yet.

        if node.outputs.len() > 1 { // Properly constructed enumerate.
            return Box::new(());
        }

        let old_output = node.outputs[0];
        let new_ids = vec![ChannelID::new(), ChannelID::new()];

        self.id_map.insert(old_output, new_ids);
        Box::new(())
    }

    fn visit_unzip(&mut self, _node: &crate::compiler::graph::nodes::Unzip) -> Box<dyn std::any::Any> {
        todo!("I never saw an unzip appear in a graph. Thus I postponed the implementation.");
    }

    fn visit_zip(&mut self, node: &crate::compiler::graph::nodes::Zip) -> Box<dyn std::any::Any> {
        // We currently only support zipping two channels.
        // No hierarchical zipping.
        let old_output = node.output[0];
        let new_ids = vec![node.input1, node.input2];
        self.id_map.insert(old_output, new_ids);
        Box::new(())
    }
}