// The graph often has combinations of nodes Promote -> FlatMap in the graph.
// The two nodes can form an identity op and can be eliminated.

// This pass eliminates Zipped Channels from IR. 
// Zipped channels can result from Zip and Enumerate operations.
// Unzip is a todo.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use hop::hop::graph::{node_visitor::NodeVisitor, nodes::{FlatMap, Node, Promote}};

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

        // Collect output->input mapping of promote nodes 
        // And input->output mapping of flatmap nodes
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor)
        });

        // Find promote->flatmap connections
        let k1: HashSet<_> = visitor.marked_promotes.keys().collect();
        let k2: HashSet<_> = visitor.marked_flatmaps.keys().collect();
        let connections: HashSet<_> = k1.intersection(&k2).map(|x| **x).collect();
        
        dbg!(&connections);

        // Eliminate promote->flatmap identities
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

        dbg!(&nodes);

        // Rewrite connections to promote to output of FlatMap 
        let rewrites: HashMap<_, _> = connections.iter().map(|x| {
            (visitor.marked_flatmaps.get(x).unwrap().clone(), visitor.marked_promotes.get(x).unwrap().clone())
        }).collect();

        dbg!(&rewrites);

        nodes.iter_mut().for_each(|n| {
            let inputs = n.get_inputs();
            for input in inputs {
                rewrites.get(&input).into_iter().for_each(|new_input| {
                    n.rewrite_source(input, vec![*new_input])
                });
            }
        });

        nodes
    }
}

impl NodeVisitor for EliminatePromoteFlatMap {
    fn visit_promote(&mut self, node: &hop::hop::graph::nodes::Promote) {
        if node.st == 1 {
            self.marked_promotes.insert(node.output, node.input);
        }
    }

    fn visit_flatmap(&mut self, node: &hop::hop::graph::nodes::FlatMap) {
        if node.rank == 2 {
            self.marked_flatmaps.insert(node.fn_rcv, node.out_stream);
        }
    }
}