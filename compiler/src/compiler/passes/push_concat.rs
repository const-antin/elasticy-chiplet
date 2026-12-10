/* STEP IR places concatenate nodes on the reference stream.
 * In hardware, the concatenate node is placed on the data stream.
 * This stream pushes the concatenate node through the bufferize node to the
 * data output.
 *
 *                                                 ┌───────────┐
 *                                                 │           ┼────────────┐
 *                                ┌────────────────┼Concatenate│            │
 *                                │                │           ┼──────────┐ │
 *                                │                └───────────┘          │ │
 *                                │                                       │ │
 *                                │                                       │ │
 *                                │                                       │ │
 *          ┌─────────────────────┼──────────────────────┐                │ │
 *          │                Token Input                 │                │ │
 *          │                                            │                │ │
 * ─────────┼                                            ┼────────────────┼─┘
 *          │Data Input      Bufferize       Token Output│                │
 * ─────────┼                                            ┼────────────────┘
 *          │                                            │
 *          │                Data Output                 │
 *          └─────────────────────┬──────────────────────┘
 *                                │
 *                                │
 *                                │
 * Becomes                        │
 
 *                              ┌───────────────────────────────────────────┐
 *                              │                                           │
 *                              │   ┌─────────────────────────────────────┐ │
 *          ┌───────────────────┼───┼────────────────────┐                │ │
 *          │                Token Input                 │                │ │
 *          │                                            │                │ │
 * ─────────┼                                            ┼────────────────┼─┘
 *          │Data Input      Bufferize       Token Output│                │  
 * ─────────┼                                            ┼────────────────┘  
 *          │                                            │                   
 *          │                Data Output                 │                   
 *          └───────────────────┬───┬────────────────────┘                   
 *                              │   │                                        
 *                              │   │                                        
 *                              │   │                                        
 *                         ┌────┴───┴───┐                                    
 *                         │            │                                    
 *                         │Concatenate │                                    
 *                         │            │                                    
 *                         └──────┬─────┘                                    
 *                                │                                          
 *                                │                                          
 */

use std::collections::HashMap;
use crate::compiler::graph::nodes::{Concatenate, EdgeID, Node, NodeID};

pub struct PushConcat {}

impl PushConcat {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let (nodes, concats): (Vec<Box<dyn Node>>, Vec<Box<dyn Node>>) = nodes.into_iter().partition(|node: &Box<dyn Node>| {
            if let Some(_concat) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Concatenate>() {
                return false;
            } 
            return true;
        });

        let (nodes, bufferizes): (Vec<Box<dyn Node>>, Vec<Box<dyn Node>>) = nodes.into_iter().partition(|node: &Box<dyn Node>| {
            if let Some(_bufferize) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>() {
                return false;
            } 
            return true;
        });

        let bufferize_input_to_bufferize_node = bufferizes.iter()
            .flat_map(|node| {
                let bufferize = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>().unwrap();
                let inputs = bufferize.token_requests.clone();
                inputs.into_iter()
                    .map(|input| {
                        (input, bufferize.id)
                    })
                    .collect::<Vec<_>>()
            })
            .collect::<HashMap<EdgeID, NodeID>>();

        let mut bufferize_id_to_bufferize = bufferizes.into_iter()
            .map(|node| {
                let bufferize = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>().unwrap();
                (bufferize.id, node)
            })
            .collect::<HashMap<NodeID, Box<dyn Node>>>();

        let concats = concats.iter().map(|c| -> Box<dyn Node> {
            let concat = c.as_any().downcast_ref::<crate::compiler::graph::nodes::Concatenate>().unwrap();
            let inputs = concat.inputs.clone();

            println!("Concat inputs: {inputs:?}");

            let output = concat.output.clone();

            println!("Concat output: {output}");

            let buf_node_id = *bufferize_input_to_bufferize_node.get(&output).unwrap_or_else(|| {
                panic!("Concat node {} is wired up incorrectly", concat.id);
            });

            let buf_node = bufferize_id_to_bufferize.get_mut(&buf_node_id).unwrap();
            let bufferize = buf_node.as_any_mut().downcast_mut::<crate::compiler::graph::nodes::Bufferize>().unwrap();

            let old_out_idx = bufferize.data_outputs[bufferize.token_requests.iter().position(|x| *x == output).unwrap()];

            bufferize.rewrite_source(output, inputs);
            
            let mut new_concat = Concatenate::new(
                vec![EdgeID::new(), EdgeID::new()],
                old_out_idx,
                concat.rank
            );
            new_concat.meta = concat.meta.clone();
            bufferize.rewrite_target(old_out_idx, new_concat.inputs.clone());

            Box::new(new_concat) as Box<dyn Node>
        }).collect::<Vec<_>>();

        nodes.into_iter().chain(bufferize_id_to_bufferize.into_values()).chain(concats.into_iter()).collect::<Vec<_>>()
    }
}
