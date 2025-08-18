// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{Broadcast, Node};

pub struct BroadcastToTreePass {}

impl BroadcastToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(bc) = node.as_any().downcast_ref::<Broadcast>() {
                let tree = BroadcastToTreePass::make_tree(bc);
                new_nodes.extend(tree);
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    fn make_tree(node: &Broadcast) -> Vec<Box<dyn Node>> {
        let mut outputs = node.outputs.clone();
        let mut nodes_vec = Vec::new();
        let mut input = node.input;
        let mut id_ctr = node.id;
        let tile_size = node.tile_size.clone();

        while outputs.len() > 2 {
            let out1 = outputs.pop().unwrap();
            let out2 = outputs.pop().unwrap();
            let intermediate = ChannelID::new();
            nodes_vec.push(Box::new(Broadcast {
                input,
                outputs: vec![out1, out2],
                id: id_ctr,
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
            input = intermediate;
            outputs.insert(0, intermediate);
            id_ctr += 1;
        }
        nodes_vec.push(Box::new(Broadcast {
            input,
            outputs,
            id: id_ctr,
            tile_size,
        }) as Box<dyn Node>);
        nodes_vec
    }
}