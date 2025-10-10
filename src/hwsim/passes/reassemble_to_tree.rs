// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{Reassemble, Broadcast, Node};

pub struct ReassembleToTreePass {}

impl ReassembleToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(reassemble) = node.as_any().downcast_ref::<Reassemble>() {
                if reassemble.inputs.len() > max_fanout {
                    let tree = ReassembleToTreePass::make_tree(reassemble, max_fanout);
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

    fn make_tree(node: &Reassemble, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut nodes_vec = Vec::new();
        let mut id_ctr = node.id;
        let tile_size = node.tile_size.clone();
        let sel = node.sel;
        let rank = node.in_stream_rank;

        let mut intermediate_outputs = Vec::new();
        let mut reassemble_selectors = Vec::new();

        // split inputs into groups of at most max_fanout
        for chunk in node.inputs.chunks(max_fanout) {
            let intermediate_output = ChannelID::new();
            let intermediate_sel = ChannelID::new();
            intermediate_outputs.push(intermediate_output);
            reassemble_selectors.push(intermediate_sel);
            nodes_vec.push(Box::new(Reassemble {
                inputs: chunk.to_vec(),
                sel: intermediate_sel,
                output: intermediate_output,
                in_stream_rank: rank,
                id: id_ctr,
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
            id_ctr += 1;
        }

        // broadcast original selector to all new reassembles
        if reassemble_selectors.len() > 1 {
            nodes_vec.push(Box::new(Broadcast {
                input: sel,
                outputs: reassemble_selectors.clone(),
                id: id_ctr,
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
            id_ctr += 1;
        }

        // Collect outputs using a tree of reassembles
        let mut current_outputs = intermediate_outputs;
        while current_outputs.len() > 1 {
            let mut next_outputs = Vec::new();
            let mut next_selectors = Vec::new();
            for chunk in current_outputs.chunks(max_fanout) {
                let next_output = if current_outputs.len() <= max_fanout {
                    node.output // Final output should match the original node's output
                } else {
                    ChannelID::new()
                };
                let next_sel = ChannelID::new();
                next_outputs.push(next_output);
                next_selectors.push(next_sel);
                nodes_vec.push(Box::new(Reassemble {
                    inputs: chunk.to_vec(),
                    sel: next_sel,
                    output: next_output,
                    in_stream_rank: rank,
                    id: id_ctr,
                    tile_size: tile_size.clone(),
                }) as Box<dyn Node>);
                id_ctr += 1;
            }
            current_outputs = next_outputs;
        }
        nodes_vec
    }
}