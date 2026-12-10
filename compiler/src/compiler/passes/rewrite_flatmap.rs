/*
 * This pass rewrites this                      
 *                                              
 *      ┌──────────────┐                        
 * ────►│  FlatMap(f)  ┼───►                    
 *      └───┬──────▲───┘                        
 *        ┌─▼──────┴─┐                          
 *        │ Function │                          
 *        └──────────┘                          
 *                                              
 * into this.                                   
 *                                              
 *     ┌───────┐  ┌───────┐                     
 * ───►│Function ─►FlatMap┼──►                  
 *     └───────┘  └───────┘                     
 *                                              
 * The latter represents the actual dataflow in hardware, while the input graph
 * describes the modeling of a flatmap in STeP                
 */

use std::collections::HashMap;
use dam::channel::ChannelID;
use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::Node};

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
            if let Some(flatmap) = node.as_any()
                .downcast_ref::<crate::compiler::graph::nodes::FlatMap>() {
                    // Remove header input/output
                    let mut new_flatmap = crate::compiler::graph::nodes::FlatMap::new_no_send(
                        flatmap.fn_rcv,
                        flatmap.out_stream,
                        flatmap.rank
                    );
                    new_flatmap.meta = flatmap.meta.clone();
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
                    let new_outputs = visitor
                        .id_map.get(&old_output).unwrap();
                    node.rewrite_target(
                        old_output,
                        new_outputs.clone());
                }
            }
            
            for old_inputs in node.get_inputs() {
                if visitor.id_map.contains_key(&old_inputs) {
                    let new_inputs = visitor
                        .id_map.get(&old_inputs).unwrap();
                    node.rewrite_source(
                        old_inputs,
                        new_inputs.clone());
                }
            }
        });
        nodes
    }
}

impl NodeVisitor for RewriteFlatmap {
    fn visit_flatmap(&mut self, node: &crate::compiler::graph::nodes::FlatMap) -> Box<dyn std::any::Any> {
        // We remove the header portion of flatmap and connect its input
        // directly to the body part.
        if node.in_stream.is_some() {
            let in_stream = node.in_stream.unwrap();
            let fn_send = node.fn_send.unwrap();

            // Connect the input stream to the body of the flatmap.
            self.id_map.insert(in_stream, vec![fn_send]);
        }
        return Box::new(());
    }
}
