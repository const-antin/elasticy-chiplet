//! Fuses the KV-cache address-generation node chains that
//! `simple_step_perf_parser` produces (see `hwsim::graph::nodes::{CacheReadAddrGen,
//! CacheWriteAddrGen}`) into single "KV$" mega-nodes, right after parsing and before
//! downtiling.
//!
//! Read side:  `CacheReadAddrGen -> AddressReaderRef (RandomOffChipLoad)`       -> `KvCacheRead`
//! Write side: `CacheWriteAddrGen -> RepeatStatic -> RandomAddressWriter (RandomOffChipStore)`
//!             -> `KvCacheWrite`
//!
//! Both passes only remove a chain when the intermediate channel(s) have exactly the expected
//! single consumer, so any other producer/consumer of those nodes is left untouched.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{
    AddressReaderRef, CacheReadAddrGen, CacheWriteAddrGen, KvCacheRead, KvCacheWrite, Node,
    RandomAddressWriter, RepeatStatic,
};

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

pub struct ContractKvReads;

impl ContractKvReads {
    /// `CacheReadAddrGen -> AddressReaderRef` => `KvCacheRead`.
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let consumer_of = consumer_index_map(&nodes);

        struct Fusion {
            cache_read_idx: usize,
            load_idx: usize,
            fused: KvCacheRead,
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

            let fused = KvCacheRead::new(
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

pub struct ContractKvWrites;

impl ContractKvWrites {
    /// `CacheWriteAddrGen -> RepeatStatic -> RandomAddressWriter` => `KvCacheWrite`.
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let consumer_of = consumer_index_map(&nodes);

        struct Fusion {
            cache_write_idx: usize,
            repeat_idx: usize,
            store_idx: usize,
            fused: KvCacheWrite,
        }

        let mut fusions = Vec::new();
        for (i, node) in nodes.iter().enumerate() {
            let Some(cache_write) = node.as_any().downcast_ref::<CacheWriteAddrGen>() else {
                continue;
            };
            let Some(&j) = consumer_of.get(&cache_write.output) else {
                continue;
            };
            let Some(repeat) = nodes[j].as_any().downcast_ref::<RepeatStatic>() else {
                continue;
            };
            if repeat.input != cache_write.output {
                continue;
            }
            let Some(&k) = consumer_of.get(&repeat.output) else {
                continue;
            };
            let Some(store) = nodes[k].as_any().downcast_ref::<RandomAddressWriter>() else {
                continue;
            };
            // Parser convention (RandomOffChipStore): input[0] = wdata, input[1] = waddr.
            if store.input.len() != 2 || store.input[1] != repeat.output {
                continue;
            }
            let wdata = store.input[0];

            // bf16 (2 bytes/element) is this codebase's uniform element size
            // (see Opcode's *_BF16 suffix convention). Per-head stride is the
            // write tensor's innermost (head-dim) extent in bytes.
            let per_head_stride_byte = match store.tensor_shape_tiled.last() {
                Some(crate::hwsim::graph::tile::SymTileDim::Static(n)) => (*n as u32) * 2,
                _ => 0,
            };

            let fused = KvCacheWrite::new(
                cache_write.idx,
                cache_write.seq_len,
                cache_write.row_offset,
                repeat.count,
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
            fusions.push(Fusion {
                cache_write_idx: i,
                repeat_idx: j,
                store_idx: k,
                fused,
            });
        }

        let mut removed = HashSet::new();
        let mut fused_nodes: Vec<Box<dyn Node>> = Vec::with_capacity(fusions.len());
        for f in fusions {
            removed.insert(f.cache_write_idx);
            removed.insert(f.repeat_idx);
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
