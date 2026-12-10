//! Insert [`ParallelismRescale`](crate::compiler::graph::nodes::ParallelismRescale) on edges where the
//! producer’s [`NodeMeta::parallel_factor`] (from [`channel_parallelism_lookup`]) differs from the
//! consumer’s `parallel_factor`.
//!
//! ## Why not insert [`Parallelize`] / [`Deparallelize`] here?
//! Those nodes change **fan-in / fan-out**. A [`Map`](crate::compiler::graph::nodes::Map) with two
//! operands must keep two single-stream inputs; literal fan-out would require replicating the
//! consumer or a different lowering. `ParallelismRescale` is a **1:1** edge that records
//! `(from_parallel_factor, to_parallel_factor)` plus logical / physical tile sizes for codegen or
//! a later pass that expands to `Parallelize`/`Deparallelize` subgraphs when valid.

use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::{
    nodes::{channel_parallelism_lookup, Bufferize, Node, NodeMeta, ParallelismRescale},
    tile::SymTileDim,
};

fn logical_pair_from_meta(meta: &NodeMeta) -> Option<[SymTileDim; 2]> {
    meta.out_shape.as_ref().and_then(|v| {
        if v.len() >= 2 {
            let n = v.len();
            Some([v[n - 2].clone(), v[n - 1].clone()])
        } else {
            None
        }
    })
}

fn output_channel_to_producer_idx(nodes: &[Box<dyn Node>]) -> HashMap<ChannelID, usize> {
    let mut m = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for o in n.get_outputs() {
            m.insert(o, i);
        }
    }
    m
}

fn channel_input_refcount(nodes: &[Box<dyn Node>]) -> HashMap<ChannelID, usize> {
    let mut m = HashMap::new();
    for n in nodes {
        for inp in n.get_inputs() {
            *m.entry(inp).or_insert(0) += 1;
        }
    }
    m
}

fn skip_as_consumer(n: &dyn Node) -> bool {
    n.as_any().downcast_ref::<Bufferize>().is_some()
        || n.as_any().downcast_ref::<ParallelismRescale>().is_some()
}

/// Splice [`ParallelismRescale`] nodes, append them to `nodes`, and rewrite consumer inputs.
///
/// - Skips [`Bufferize`] consumers and edges with multiple consumers (e.g. implicit broadcast).
/// - Requires **all** inputs of a consumer to share the same producer `parallel_factor`; otherwise
///   logs a skip (needs an explicit resharding pass first).
/// - Requires exact divisibility between that common input factor and the consumer’s factor.
pub fn insert_parallelism_rescale_nodes(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
    let lookup = channel_parallelism_lookup(&nodes);
    let prod_of = output_channel_to_producer_idx(&nodes);
    let refcount = channel_input_refcount(&nodes);

    let mut pending: Vec<(usize, ChannelID, ChannelID, ParallelismRescale)> = Vec::new();

    for (ci, consumer) in nodes.iter().enumerate() {
        if skip_as_consumer(consumer.as_ref()) {
            continue;
        }

        let cons_pf = consumer.get_meta().parallel_factor;
        if cons_pf == 0 {
            continue;
        }

        let inputs = consumer.get_inputs();
        if inputs.is_empty() {
            continue;
        }

        let in_pfs: Vec<u32> = inputs
            .iter()
            .map(|ch| lookup.get(ch).copied().unwrap_or(1))
            .collect();
        let in_pf = in_pfs[0];
        if !in_pfs.iter().all(|&p| p == in_pf) {
            eprintln!(
                "parallelism_adapters: skip consumer node_id {} — input producer parallelism factors {:?} differ (need explicit resharding)",
                consumer.get_id(),
                in_pfs
            );
            continue;
        }

        if in_pf == cons_pf {
            continue;
        }

        let valid_up = cons_pf > in_pf && cons_pf % in_pf == 0;
        let valid_down = in_pf > cons_pf && in_pf % cons_pf == 0;
        if !valid_up && !valid_down {
            eprintln!(
                "parallelism_adapters: skip consumer {} — pf {} -> {} not an integer rescale",
                consumer.get_id(),
                in_pf,
                cons_pf
            );
            continue;
        }

        for ch in inputs {
            if refcount.get(&ch).copied().unwrap_or(0) != 1 {
                eprintln!(
                    "parallelism_adapters: skip channel {:?} — {} consumers (broadcast not supported)",
                    ch,
                    refcount.get(&ch).copied().unwrap_or(0)
                );
                continue;
            }

            let prod_pf = lookup.get(&ch).copied().unwrap_or(1);
            if prod_pf == cons_pf {
                continue;
            }

            let Some(&pi) = prod_of.get(&ch) else {
                eprintln!("parallelism_adapters: no producer for channel {:?}", ch);
                continue;
            };
            let producer = nodes[pi].as_ref();
            let physical = producer.get_tile_size();
            let logical = logical_pair_from_meta(producer.get_meta()).or_else(|| physical.clone());

            let out_ch = ChannelID::new();
            // The rescaled output carries the same logical edge as `ch`.
            crate::compiler::graph::channel_provenance::inherit(ch, out_ch);
            let mut rescale = ParallelismRescale::new(ch, out_ch, prod_pf, cons_pf, logical, physical);
            rescale.meta.chiplet_placement = producer.get_meta().chiplet_placement;
            rescale.meta.context = producer.get_meta().context;

            pending.push((ci, ch, out_ch, rescale));
        }
    }

    for (consumer_idx, old_ch, new_ch, rescale) in pending {
        let consumer_mut = nodes[consumer_idx].as_mut();
        let ok = consumer_mut.rewrite_source(old_ch, vec![new_ch]);
        debug_assert!(ok, "rewrite_source failed for consumer {}", consumer_idx);
        nodes.push(Box::new(rescale));
    }

    nodes
}
