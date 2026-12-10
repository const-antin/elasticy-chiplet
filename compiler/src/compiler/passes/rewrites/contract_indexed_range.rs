//! Fuses the KV-cache address-generation node chains that
//! `step_perf_parser` produces (see `compiler::graph::nodes::{CacheReadAddrGen,
//! CacheWriteAddrGen}`) into single "KV$" mega-nodes, right after parsing and before
//! downtiling.
//!
//! Read side:  `CacheReadAddrGen -> AddressReaderRef (RandomOffChipLoad)`       -> `IndexedRangeReader`
//! Write side: `CacheWriteAddrGen -> RepeatStatic -> RandomAddressWriter (RandomOffChipStore)`
//!             -> `IndexedRangeWriter`
//!
//! Both passes only remove a chain when the intermediate channel(s) have exactly the expected
//! single consumer, so any other producer/consumer of those nodes is left untouched.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{
    AddressReaderRef, CacheReadAddrGen, CacheWriteAddrGen, IndexedRangeReader, IndexedRangeWriter, Node,
    RandomAddressWriter, RepeatStatic,
};
use crate::compiler::graph::tile::SymTileDim;

/// Maps each channel to the index (in `nodes`) of the node that consumes it.
/// KV-cache address-generation channels are internal, single-consumer wires (no fan-out
/// without an explicit `Broadcast`), so a plain last-writer-wins map is sufficient here.
fn consumer_index_map(nodes: &[Box<dyn Node>]) -> HashMap<ChannelID, usize> {
    let mut map = HashMap::new();
    for (i, node) in nodes.iter().enumerate() {
        for input in node.get_inputs() {
            map.insert(input, i);
        }
    }
    map
}

fn drop_fused(nodes: Vec<Box<dyn Node>>, removed: &HashSet<usize>) -> Vec<Box<dyn Node>> {
    nodes
        .into_iter()
        .enumerate()
        .filter_map(|(i, node)| if removed.contains(&i) { None } else { Some(node) })
        .collect()
}

pub struct ContractIndexedRangeReads;

impl ContractIndexedRangeReads {
    /// `CacheReadAddrGen -> AddressReaderRef` => `IndexedRangeReader`.
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let consumer_of = consumer_index_map(&nodes);

        struct Fusion {
            cache_read_idx: usize,
            load_idx: usize,
            fused: IndexedRangeReader,
        }

        let mut fusions = Vec::new();
        for (i, node) in nodes.iter().enumerate() {
            let Some(cache_read) = node.as_any().downcast_ref::<CacheReadAddrGen>() else {
                continue;
            };
            let Some(&j) = consumer_of.get(&cache_read.output) else {
                continue;
            };
            let Some(load) = nodes[j].as_any().downcast_ref::<AddressReaderRef>() else {
                continue;
            };
            if load.input != cache_read.output {
                continue;
            }
            let Ok(owner) = crate::compiler::graph::nodes::merged_chiplet_placement(
                [node.get_meta(), nodes[j].get_meta()]) else { continue; };

            let mut fused = IndexedRangeReader::new(
                cache_read.idx,
                cache_read.seq_len,
                cache_read.row_offset,
                load.output,
                load.file_path_id,
                load.tile_size.clone(),
                load.transposed_read,
                load.tensor_shape_tiled.clone(),
                load.out_shape_tiled.clone(),
                load.stride_tiled.clone(),
                load.dtype,
                load.trigger_rank,
                load.par_offset,
            );
            fused.bsv_base_byte = load.bsv_random_base_byte.unwrap_or(0);
            // `IndexedRangeReader::new` defaults `meta` (including `context`), so without this the
            // fused node loses whatever phase/color `apply_protobuf_colors` assigned to
            // `cache_read`/`load` and instead gets a fresh one from `propagate_contexts`'s BFS
            // over its idx/seq_len address-generation inputs -- which routes through shared
            // KV-cache addressing plumbing, not the phase this read's data actually belongs
            // to. That mismatch is what let all per-chunk KV$read/KV$write instances collapse
            // onto one color, producing spurious (non-existent) cross-phase cycles.
            fused.meta.context = nodes[j].get_meta().context.or(node.get_meta().context);
            fused.meta.chiplet_placement = owner;
            fusions.push(Fusion {
                cache_read_idx: i,
                load_idx: j,
                fused,
            });
        }

        let mut removed = HashSet::new();
        let mut fused_nodes: Vec<Box<dyn Node>> = Vec::with_capacity(fusions.len());
        for f in fusions {
            removed.insert(f.cache_read_idx);
            removed.insert(f.load_idx);
            fused_nodes.push(Box::new(f.fused));
        }

        let n_fused = fused_nodes.len();
        let mut new_nodes = drop_fused(nodes, &removed);
        new_nodes.extend(fused_nodes);
        println!(
            "[contract_kv$_reads] fused {n_fused} CacheReadAddrGen -> RandomOffChipLoad pair(s) into KV$read"
        );
        new_nodes
    }
}

/// bf16 (2 bytes/element) is this codebase's uniform element size (see `Opcode`'s `*_BF16`
/// suffix convention).
const BF16_BYTES: u32 = 2;

/// Byte distance between two consecutive KV heads in the cache
/// (`KVWriteCfg.per_head_stride_byte`): the write tensor's innermost (head-dim) **element**
/// extent, in bytes.
///
/// `tensor_shape_tiled`'s trailing axes are **tile counts**, not element extents (see the
/// doc comment on `Downtiler::downtile_address_reader_shapes`), so the element extent along
/// the innermost axis is `tile_size[1]` (elements per tile along that axis, the `tile_col`
/// the parser reads off `RandomOffChipStore`) times that tile count. Using the tile count
/// alone made a single-tile write stride 2 bytes regardless of the real head dimension,
/// stacking every head on top of the previous one.
///
/// `ContractIndexedRangeWrites` runs right after parsing and *before* downtiling (see
/// `bin/pnr.rs`), so `tile_size` is still the logical/untiled tile the parser recorded and
/// `tensor_shape_tiled` still counts logical tiles — the two multiply to the true element
/// extent. Anything non-static is a hard error rather than a silent `0`: a wrong stride is
/// invisible at codegen time but corrupts every KV head but the first.
fn per_head_stride_byte_of(store: &RandomAddressWriter) -> u32 {
    let static_extent = |dim: &SymTileDim, what: &str| -> u32 {
        match dim {
            SymTileDim::Static(v) => *v as u32,
            SymTileDim::Dynamic(_) => panic!(
                "KV$write (RandomOffChipStore node {}) has a dynamic {what} ({dim}); \
                 per_head_stride_byte must be a static byte count in the generated hardware \
                 config",
                store.id
            ),
        }
    };

    let tile_elems = match store.tile_size.as_ref() {
        Some(ts) => static_extent(&ts[1], "innermost tile_size axis"),
        None => panic!(
            "KV$write (RandomOffChipStore node {}) has no tile_size; per_head_stride_byte \
             needs the per-tile element width of the innermost (head-dim) axis",
            store.id
        ),
    };
    let tile_count = match store.tensor_shape_tiled.last() {
        Some(dim) => static_extent(dim, "innermost tensor_shape_tiled axis"),
        None => panic!(
            "KV$write (RandomOffChipStore node {}) has an empty tensor_shape_tiled; \
             per_head_stride_byte needs the innermost axis' tile count",
            store.id
        ),
    };

    tile_elems * tile_count * BF16_BYTES
}

pub struct ContractIndexedRangeWrites;

impl ContractIndexedRangeWrites {
    /// `CacheWriteAddrGen -> RepeatStatic -> RandomAddressWriter` => `IndexedRangeWriter`.
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let consumer_of = consumer_index_map(&nodes);

        struct Fusion {
            cache_write_idx: usize,
            repeat_idx: Option<usize>,
            store_idx: usize,
            fused: IndexedRangeWriter,
        }

        let mut fusions = Vec::new();
        for (i, node) in nodes.iter().enumerate() {
            let Some(cache_write) = node.as_any().downcast_ref::<CacheWriteAddrGen>() else {
                continue;
            };
            let Some(&j) = consumer_of.get(&cache_write.output) else {
                continue;
            };
            // A per-head idx stream already distinguishes every head. It
            // needs one write per address, with no extra RepeatStatic axis.
            let (repeat_idx, repeat_count, addr, k) = if let Some(repeat) = nodes[j].as_any().downcast_ref::<RepeatStatic>() {
                if repeat.input != cache_write.output { continue; }
                let Some(&k) = consumer_of.get(&repeat.output) else { continue; };
                (Some(j), repeat.count, repeat.output, k)
            } else {
                (None, 1, cache_write.output, j)
            };
            let Some(store) = nodes[k].as_any().downcast_ref::<RandomAddressWriter>() else {
                continue;
            };
            // Parser convention (RandomOffChipStore): input[0] = wdata, input[1] = waddr.
            if store.input.len() != 2 || store.input[1] != addr {
                continue;
            }
            let wdata = store.input[0];
            let mut owners = vec![node.get_meta(), nodes[k].get_meta()];
            if let Some(r) = repeat_idx { owners.push(nodes[r].get_meta()); }
            let Ok(owner) = crate::compiler::graph::nodes::merged_chiplet_placement(owners) else { continue; };

            let per_head_stride_byte = per_head_stride_byte_of(store);

            let mut fused = IndexedRangeWriter::new(
                cache_write.idx,
                cache_write.seq_len,
                cache_write.row_offset,
                repeat_count,
                wdata,
                store.file_path_id,
                store.tile_size.clone(),
                store.tensor_shape_tiled.clone(),
                store.base_addr_byte,
                store.dtype,
                store.scale_row,
                store.scale_col,
                per_head_stride_byte,
            );
            // See the matching comment in `ContractIndexedRangeReads::run`: preserve the original
            // chain's context instead of losing it to `IndexedRangeWriter::new`'s meta default.
            fused.meta.context = nodes[k].get_meta().context
                .or(repeat_idx.and_then(|r| nodes[r].get_meta().context))
                .or(node.get_meta().context);
            fused.meta.chiplet_placement = owner;
            fusions.push(Fusion {
                cache_write_idx: i,
                repeat_idx,
                store_idx: k,
                fused,
            });
        }

        let mut removed = HashSet::new();
        let mut fused_nodes: Vec<Box<dyn Node>> = Vec::with_capacity(fusions.len());
        for f in fusions {
            removed.insert(f.cache_write_idx);
            if let Some(r) = f.repeat_idx { removed.insert(r); }
            removed.insert(f.store_idx);
            fused_nodes.push(Box::new(f.fused));
        }

        let n_fused = fused_nodes.len();
        let mut new_nodes = drop_fused(nodes, &removed);
        new_nodes.extend(fused_nodes);
        println!(
            "[contract_kv$_writes] fused {n_fused} CacheWriteAddrGen -> RepeatStatic -> RandomOffChipStore triple(s) into KV$write"
        );
        new_nodes
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::scalar::Scalar;

    /// `CacheWriteAddrGen -> RepeatStatic -> RandomAddressWriter` with a 64x64 write tile
    /// covering a single tile along the innermost (head-dim) axis.
    fn kv_write_chain(tensor_shape_tiled: Vec<SymTileDim>) -> Vec<Box<dyn Node>> {
        let idx = ChannelID::new();
        let seq_len = ChannelID::new();
        let addr = ChannelID::new();
        let repeated_addr = ChannelID::new();
        let wdata = ChannelID::new();
        let out = ChannelID::new();

        vec![
            Box::new(CacheWriteAddrGen::new(idx, seq_len, 8, addr)),
            Box::new(RepeatStatic::new(addr, 4, repeated_addr)),
            Box::new(RandomAddressWriter::new_with_tile_size(
                // Parser convention (RandomOffChipStore): input[0] = wdata, input[1] = waddr.
                vec![wdata, repeated_addr],
                out,
                /* file_path_id */ 0,
                [SymTileDim::Static(64), SymTileDim::Static(64)],
                /* transposed_write */ false,
                tensor_shape_tiled,
                /* base_addr_byte */ 0,
                Scalar::FP32(0.0),
                None,
                None,
            )),
        ]
    }

    fn fused_stride(tensor_shape_tiled: Vec<SymTileDim>) -> u32 {
        let fused = ContractIndexedRangeWrites::run(kv_write_chain(tensor_shape_tiled));
        fused
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<IndexedRangeWriter>())
            .expect("chain should fuse into a IndexedRangeWriter")
            .per_head_stride_byte
    }

    #[test]
    fn per_head_write_address_fuses_without_repeating_heads() {
        let mut nodes = kv_write_chain(vec![SymTileDim::Static(128), SymTileDim::Static(1)]);
        let repeat = nodes.remove(1);
        let repeat = repeat.as_any().downcast_ref::<RepeatStatic>().unwrap();
        assert!(nodes[1].rewrite_source(repeat.output, vec![repeat.input]));
        let fused = ContractIndexedRangeWrites::run(nodes);
        assert_eq!(fused.len(), 1);
        let write = fused[0].as_any().downcast_ref::<IndexedRangeWriter>().unwrap();
        assert_eq!(write.repeat_count, 1);
        assert_eq!(write.row_offset, 8);
    }

    #[test]
    fn chiplet_ownership_survives_kv_write_fusion_and_prevents_conflicts() {
        use crate::compiler::graph::nodes::ChipletPlacement;
        let make = || kv_write_chain(vec![SymTileDim::Static(1), SymTileDim::Static(1)]);
        let owner = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let mut nodes = make();
        nodes[1].get_meta_mut().chiplet_placement = owner;
        let fused = ContractIndexedRangeWrites::run(nodes);
        assert_eq!(fused.len(), 1);
        assert_eq!(fused[0].get_meta().chiplet_placement, owner);
        for conflicting in [ChipletPlacement { domain: 7, shard: 3, grid_rows: 0, grid_cols: 0 }, ChipletPlacement { domain: 8, shard: 2, grid_rows: 0, grid_cols: 0 }] {
            let mut nodes = make();
            nodes[0].get_meta_mut().chiplet_placement = owner;
            nodes[2].get_meta_mut().chiplet_placement = Some(conflicting);
            let result = ContractIndexedRangeWrites::run(nodes);
            assert_eq!(result.len(), 3, "conflicting ownership cannot be represented by one fused node");
            assert_eq!(result[0].get_meta().chiplet_placement, owner);
            assert_eq!(result[2].get_meta().chiplet_placement, Some(conflicting));
        }
    }

    #[test]
    fn chiplet_ownership_survives_kv_read_fusion_and_prevents_conflicts() {
        use crate::compiler::graph::nodes::ChipletPlacement;
        let owner = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        for conflict in [false, true] {
            let addr = ChannelID::new();
            let mut gen = CacheReadAddrGen::new(ChannelID::new(), ChannelID::new(), 0, addr);
            gen.meta.chiplet_placement = owner;
            let mut reader = AddressReaderRef::new(addr, ChannelID::new(), 0, 1, Scalar::FP32(0.0));
            if conflict { reader.meta.chiplet_placement = Some(ChipletPlacement { domain: 8, shard: 2, grid_rows: 0, grid_cols: 0 }); }
            let result = ContractIndexedRangeReads::run(vec![Box::new(gen), Box::new(reader)]);
            assert_eq!(result.len(), if conflict { 2 } else { 1 });
            assert_eq!(result[0].get_meta().chiplet_placement, owner);
        }
    }

    #[test]
    fn per_head_stride_is_element_extent_not_tile_count() {
        // `tensor_shape_tiled`'s trailing axis is a tile COUNT: one 64-wide tile here.
        // The per-head stride is the element extent (64 elements) in bf16 bytes = 128,
        // not `tile_count * 2` == 2.
        assert_eq!(fused_stride(vec![SymTileDim::Static(1), SymTileDim::Static(1)]), 128);
        // Two tiles along the head axis => 2 * 64 elements * 2 bytes.
        assert_eq!(fused_stride(vec![SymTileDim::Static(1), SymTileDim::Static(2)]), 256);
    }

    #[test]
    #[should_panic(expected = "per_head_stride_byte must be a static byte count")]
    fn per_head_stride_rejects_dynamic_head_extent() {
        // Silently emitting 0 would stack every KV head at the same address.
        fused_stride(vec![
            SymTileDim::Static(1),
            SymTileDim::Dynamic(symbolica::parse!("n")),
        ]);
    }
}
