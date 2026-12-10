// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use dam::channel::ChannelID;

use crate::compiler::graph::{nodes::{Broadcast, Node, NodeMeta, Reassemble}, tile::{SymTileDim}};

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
        let meta = node.meta.clone();
        let sel = node.sel;
        let rank = node.in_stream_rank;

        let mut selector_wires = Vec::new();

        fn build_layer(
            inputs: Vec<ChannelID>,
            start_idx: usize,
            end_idx: usize,
            depth: usize,
            max_fanout: usize,
            output: ChannelID,
            rank: usize,
            id_ctr: &mut usize,
            tile_size: Option<[SymTileDim; 2]>,
            meta: &NodeMeta,
            nodes_vec: &mut Vec<Box<dyn Node>>,
            selector_wires: &mut Vec<ChannelID>,
        ) {
            let this_sel = ChannelID::new();
            selector_wires.push(this_sel);

            let stride = max_fanout.pow(depth as u32);

            if inputs.len() <= max_fanout {
                let partition_indices: Vec<usize> = (1..inputs.len())
                    .map(|i| start_idx + i * stride)
                    .collect();
                
                nodes_vec.push(Box::new(Reassemble {
                    inputs,
                    sel: this_sel,
                    output,
                    in_stream_rank: rank,
                    id: *id_ctr,
                    meta: meta.clone(),
                    tile_size: tile_size.clone(),
                    max_fanin: max_fanout,
                    partition_indices,
                    idx_lo: start_idx,
                    idx_hi: end_idx,
                }) as Box<dyn Node>);
                *id_ctr += 1;
            } else {
                let mut intermediate_outputs = Vec::new();
                
                for (i, chunk) in inputs.chunks(max_fanout).enumerate() {
                    let intermediate_output = ChannelID::new();
                    let chunk_start_idx = start_idx + i * max_fanout * stride;
                    
                    build_layer(
                        chunk.to_vec(),
                        chunk_start_idx,
                        chunk_start_idx + (chunk.len() * stride) - 1,
                        depth,
                        max_fanout,
                        intermediate_output,
                        rank,
                        id_ctr,
                        tile_size.clone(),
                        meta,
                        nodes_vec,
                        selector_wires,
                    );
                    intermediate_outputs.push(intermediate_output);
                }
                
                build_layer(
                    intermediate_outputs,
                    start_idx,
                    end_idx,
                    depth + 1,
                    max_fanout,
                    output,
                    rank,
                    id_ctr,
                    tile_size,
                    meta,
                    nodes_vec,
                    selector_wires,
                );
            }
        }

        build_layer(
            node.inputs.clone(),
            0,
            node.inputs.len() - 1,
            0,
            max_fanout,
            node.output,
            rank,
            &mut id_ctr,
            tile_size.clone(),
            &meta,
            &mut nodes_vec,
            &mut selector_wires,
        );

        nodes_vec.push(Box::new(Broadcast {
            routing_anchor: false,
            input: sel,
            outputs: selector_wires,
            id: id_ctr,
            meta,
            tile_size,
        }) as Box<dyn Node>);

        nodes_vec
    }
}
