// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{Partition, Broadcast, Node, NodeMeta};

pub struct PartitionToTreePass {}

impl PartitionToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(part) = node.as_any().downcast_ref::<Partition>() {
                if part.outputs.len() > max_fanout {
                    let tree = PartitionToTreePass::make_tree(part, max_fanout);
                    new_nodes.extend(tree);
                } else {
                    new_nodes.push(node);
                }
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    fn make_tree(node: &Partition, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let outputs = node.outputs.clone();
        let mut nodes_vec = Vec::new();
        let mut id_ctr = node.id;
        let tile_size = node.tile_size.clone();
        let meta = node.meta.clone();
        let input = node.input;
        let sel = node.sel;
        let rank = node.rank;

        // split outputs into groups of at most max_fanout
        let mut partition_inputs = Vec::new();
        let mut partition_selectors = Vec::new();
        for (i, chunk) in outputs.chunks(max_fanout).enumerate() {
            let intermediate_input = ChannelID::new();
            let intermediate_sel = ChannelID::new();
            // Tree relays carry the same logical data / selector streams.
            crate::compiler::graph::channel_provenance::inherit(input, intermediate_input);
            crate::compiler::graph::channel_provenance::inherit(sel, intermediate_sel);
            partition_inputs.push(intermediate_input);
            partition_selectors.push(intermediate_sel);
            nodes_vec.push(Box::new(Partition {
                input: intermediate_input,
                sel: intermediate_sel,
                outputs: chunk.to_vec(),
                rank,
                id: id_ctr,
                meta: meta.clone(),
                tile_size: tile_size.clone(),
                min_sel_idx: i * max_fanout,
            }) as Box<dyn Node>);
            id_ctr += 1;
        }

        // broadcast original input to all partitions
        if partition_inputs.len() > 1 {
            nodes_vec.push(Box::new(Broadcast {
                routing_anchor: false,
                input,
                outputs: partition_inputs,
                id: id_ctr,
                meta: meta.clone(),
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
            id_ctr += 1;
        }

        // broadcast original selector to all partitions
        if partition_selectors.len() > 1 {
            nodes_vec.push(Box::new(Broadcast {
                routing_anchor: false,
                input: sel,
                outputs: partition_selectors,
                id: id_ctr,
                meta: meta.clone(),
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
        }

        nodes_vec
    }
}
