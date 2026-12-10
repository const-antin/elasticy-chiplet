//! Split wide [`EagerMerge`](crate::compiler::graph::nodes::EagerMerge) nodes into a tree of
//! binary merges so each node matches hardware (`EagerMerge2`: two data ports + `input_offsets`).
//!
//! **Leaf** merges (whose inputs are raw data streams, not child merges) set
//! `input_offsets = [global_idx_0, global_idx_1]` — the global source index for each port.
//!
//! **Inner** merges (whose inputs come from child merges) set `input_offsets = [0, 0]` because
//! the children already tagged every token with its global source index.
//!
//! Selector (index) outputs flow bottom-up: leaf merges emit the global source index directly,
//! and inner merges forward the child's index stream via `selector_inputs`.

use dam::channel::ChannelID;

use crate::compiler::graph::{
    nodes::{next_id, EagerMerge, Node, NodeMeta},
    tile::SymTileDim,
};
use crate::compiler::scalar::Scalar;

pub struct EagerMergeToTreePass {}

impl EagerMergeToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        assert!(max_fanout >= 2, "EagerMergeToTreePass: max_fanout must be >= 2");
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(em) = node.as_any().downcast_ref::<EagerMerge>() {
                if em.inputs.len() > max_fanout {
                    let tree = Self::make_tree(em, max_fanout);
                    new_nodes.extend(tree);
                } else if em.input_offsets.is_none() && em.inputs.len() <= 2 {
                    let n = em.inputs.len();
                    let mut patched = em.clone();
                    let o0 = 0u8;
                    let o1 = if n >= 2 { 1u8 } else { 0u8 };
                    patched.input_offsets = Some([o0, o1]);
                    new_nodes.push(Box::new(patched));
                } else {
                    new_nodes.push(node);
                }
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    fn make_tree(node: &EagerMerge, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut out: Vec<Box<dyn Node>> = Vec::new();
        let global_bases: Vec<usize> = (0..node.inputs.len()).collect();
        debug_assert!(
            global_bases.iter().all(|&b| b < 256),
            "EagerMergeToTreePass: input count > 256 breaks UInt#(8) offsets"
        );

        fn build(
            inputs: Vec<ChannelID>,
            selector_inputs: Vec<Option<ChannelID>>,
            bases: Vec<usize>,
            max_fanout: usize,
            output: ChannelID,
            index_out: ChannelID,
            input_rank: usize,
            dtype: Scalar,
            index_dtype: Scalar,
            tile_size: &Option<[SymTileDim; 2]>,
            index_tile_size: &Option<[SymTileDim; 2]>,
            meta: &NodeMeta,
            out: &mut Vec<Box<dyn Node>>,
        ) {
            let n = inputs.len();
            assert_eq!(n, bases.len());
            assert_eq!(n, selector_inputs.len());

            if n <= max_fanout {
                let is_leaf = selector_inputs.iter().all(|s| s.is_none());
                let offsets = if is_leaf {
                    // Leaves tag tokens with the actual global input index.
                    let o0 = bases[0] as u8;
                    let o1 = if n >= 2 { bases[1] as u8 } else { o0 };
                    [o0, o1]
                } else {
                    // Inner nodes just forward — children already resolved the index.
                    [0, 0]
                };
                out.push(Box::new(EagerMerge {
                    inputs,
                    output,
                    index_output: index_out,
                    selector_inputs,
                    input_rank,
                    dtype,
                    index_dtype,
                    id: next_id(),
                    meta: meta.clone(),
                    tile_size: tile_size.clone(),
                    index_tile_size: index_tile_size.clone(),
                    input_offsets: Some(offsets),
                }));
                return;
            }

            // Recurse: split inputs into chunks, build subtrees, then merge subtrees.
            let mut next_data = Vec::new();
            let mut next_sel = Vec::new();
            let mut next_bases = Vec::new();

            for (ci, chunk) in inputs.chunks(max_fanout).enumerate() {
                let off = ci * max_fanout;
                let chunk_bases = bases[off..off + chunk.len()].to_vec();
                let chunk_sel = selector_inputs[off..off + chunk.len()].to_vec();

                let inter_data = ChannelID::new();
                let inter_idx = ChannelID::new();
                build(
                    chunk.to_vec(), chunk_sel, chunk_bases.clone(),
                    max_fanout, inter_data, inter_idx,
                    input_rank, dtype, index_dtype,
                    tile_size, index_tile_size, meta, out,
                );
                next_data.push(inter_data);
                next_sel.push(Some(inter_idx));
                next_bases.push(chunk_bases[0]);
            }

            build(
                next_data, next_sel, next_bases,
                max_fanout, output, index_out,
                input_rank, dtype, index_dtype,
                tile_size, index_tile_size, meta, out,
            );
        }

        let initial_sel = vec![None; node.inputs.len()];
        build(
            node.inputs.clone(), initial_sel, global_bases,
            max_fanout, node.output, node.index_output,
            node.input_rank, node.dtype, node.index_dtype,
            &node.tile_size, &node.index_tile_size, &node.meta,
            &mut out,
        );
        out
    }
}
