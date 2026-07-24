// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{Broadcast, Node, NodeMeta};

pub struct BroadcastToTreePass {}

impl BroadcastToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(bc) = node.as_any().downcast_ref::<Broadcast>() {
                let tree = BroadcastToTreePass::make_tree(bc, max_fanout);
                new_nodes.extend(tree);
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    fn make_tree(node: &Broadcast, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut outputs = node.outputs.clone();
        let mut nodes_vec = Vec::new();
        let mut id_ctr = node.id;
        let tile_size = node.tile_size.clone();
        let meta = node.meta.clone();
        let input = node.input;

        while outputs.len() > max_fanout {
            let mut moved_outputs = Vec::new();
            for _ in 0..max_fanout {
                moved_outputs.push(outputs.remove(0));
            }
            let intermediate = ChannelID::new();
            // Relay in the broadcast tree carries the same logical stream as `input`.
            crate::hwsim::graph::channel_provenance::inherit(input, intermediate);
            outputs.push(intermediate);
            nodes_vec.push(Box::new(Broadcast {
                input: intermediate,
                outputs: moved_outputs,
                id: id_ctr,
                meta: meta.clone(),
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
            id_ctr += 1;
        }
        nodes_vec.push(Box::new(Broadcast {
            input,
            outputs,
            id: id_ctr,
            meta,
            tile_size,
        }) as Box<dyn Node>);
        nodes_vec
    }
}