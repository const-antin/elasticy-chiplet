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
use crate::hwsim::graph::{node_visitor::NodeVisitor, nodes::Node};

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
            if let Some(_zip) = node.as_any().downcast_ref::<crate::hwsim::graph::nodes::Zip>() {
                return false;
            } 
            if let Some(_) = node.as_any().downcast_ref::<crate::hwsim::graph::nodes::Unzip>() {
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
    fn visit_enumerate(&mut self, node: &crate::hwsim::graph::nodes::Enumerate) {
        // We currently only support enumerating a singular Value.
        // No hierarchical constructs like Zip(Enumerate(xy)) are supported yet.

        let old_output = node.output[0];
        let new_ids = vec![ChannelID::new(), ChannelID::new()];
        self.id_map.insert(old_output, new_ids);
    }

    fn visit_unzip(&mut self, _node: &crate::hwsim::graph::nodes::Unzip) {
        todo!("I never saw an unzip appear in a graph. Thus I postponed the implementation.");
    }

    fn visit_zip(&mut self, node: &crate::hwsim::graph::nodes::Zip) {
        // We currently only support zipping two channels.
        // No hierarchical zipping.
        let old_output = node.output[0];
        let new_ids = vec![node.input1, node.input2];
        self.id_map.insert(old_output, new_ids);
    }
}