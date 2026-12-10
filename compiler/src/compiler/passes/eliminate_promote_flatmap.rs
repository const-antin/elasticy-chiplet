/**
 * This compiler pass eliminates this identity operation                      
 *                                                                            
 *              ┌────────┐               ┌────────┐                           
 *              │Promote │output  fn_rcv │FlatMap │                           
 * input  ──────┤(rank=1)┼───────────────┼(rank=2)┼────── out_stream          
 *              └────────┘               └────────┘                           
 *                                                                            
 * TODO: This can prob. be generalized to rank i promotes and rank i+1 flatmaps
 */

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::{FlatMap, Node, Promote}};

pub struct EliminatePromoteFlatMap {
    marked_promotes: HashMap<ChannelID, ChannelID>,
    marked_flatmaps: HashMap<ChannelID, ChannelID>
}

impl EliminatePromoteFlatMap {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor = EliminatePromoteFlatMap {
            marked_promotes: HashMap::new(),
            marked_flatmaps: HashMap::new()
        };

        // Collect hashmap with map[output] = input for promote nodes
        // Collect hashmap with map[input] = output for flatmap nodes
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor);
        });

        // Find promote->flatmap connections
        let k1: HashSet<_> = visitor.marked_promotes.keys().collect();
        let k2: HashSet<_> = visitor.marked_flatmaps.keys().collect();
        let connections: HashSet<_> = k1.intersection(&k2).map(|x| **x).collect();
        
        // Eliminate promote->flatmap identity ops
        let mut nodes: Vec<Box<dyn Node>> = nodes.into_iter().flat_map(|node| {
            if let Some(prom) = node.as_any().downcast_ref::<Promote>() {
                if connections.contains(&prom.output) {
                    return None
                } 
            }
            if let Some(fm) = node.as_any().downcast_ref::<FlatMap>() {
                if connections.contains(&fm.fn_rcv) {
                    return None
                } 
            }
            Some(node)
        }).collect();

        // Rewire the input connection to each promote to output of the associated FlatMap 
        let rewrites: HashMap<_, _> = connections.iter().map(|x| {
            (visitor.marked_flatmaps.get(x).unwrap().clone(), visitor.marked_promotes.get(x).unwrap().clone())
        }).collect();

        nodes.iter_mut().for_each(|n| {
            let inputs = n.get_inputs();
            for input in inputs {
                rewrites.get(&input).into_iter().for_each(|new_input| {
                    n.rewrite_source(input, vec![*new_input]);
                });
            }
        });

        nodes
    }
}

impl NodeVisitor for EliminatePromoteFlatMap {
    fn visit_promote(&mut self, node: &crate::compiler::graph::nodes::Promote) -> Box<dyn std::any::Any> {
        if node.rank == 1 {
            self.marked_promotes.insert(node.output, node.input);
        }
        return Box::new(());
    }

    fn visit_flatmap(&mut self, node: &crate::compiler::graph::nodes::FlatMap) -> Box<dyn std::any::Any> {
        if node.rank == 2 {
            self.marked_flatmaps.insert(node.fn_rcv, node.out_stream);
        }
        return Box::new(());
    }
}