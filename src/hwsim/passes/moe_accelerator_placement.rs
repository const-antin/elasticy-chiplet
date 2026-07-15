//! Placement metadata for Mixture-of-Experts style graphs on the CGRA:
//! - **Bridge bufferizes** after partition fan-out co-locate the router/input
//!   tile with each expert branch via matching `placement_group` across contexts.
//! - **Merge / reassemble subtree** (Reassemble and downstream reduction) is
//!   tagged with `merge_isolated_region` and a dedicated `context` so the
//!   placer keeps it on tiles disjoint from expert compute.

use std::collections::{HashMap, HashSet, VecDeque};

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{Bufferize, Node, Partition, Reassemble};

/// Context id for the partition / router side of each expert bridge (input program).
pub const MOE_INPUT_ROUTER_CONTEXT: usize = 0;

/// Base for `placement_group` ids tying partition-side producers to branch bufferizes.
/// Large to avoid collisions with per-node indices from `pb_pnr::apply_protobuf_colors`.
pub const MOE_BRIDGE_PLACEMENT_GROUP_BASE: usize = 990_000;

/// After all post-load passes, stamp MoE accelerator placement hints on `graph`.
///
/// Call **after** downtile and tree passes (e.g. end of `write_post_passes_dot`).
/// No-op if the graph does not look like an 8-way expert MoE (missing structures).
pub fn annotate_mixtral_moe_accelerator_placement(graph: &mut [Box<dyn Node>]) -> Option<(usize, usize)> {
    let producers = channel_producers(graph);
    let consumers = channel_consumers(graph);
    let ch_depth = channel_depth_from_partition_outputs(graph, &consumers);

    let mut pre_reassemble_buf: Vec<(usize, ChannelID)> = Vec::new();
    for (i, n) in graph.iter().enumerate() {
        let Some(buf) = n.as_any().downcast_ref::<Bufferize>() else {
            continue;
        };
        let Some(&ch_out) = buf.data_outputs.first() else {
            continue;
        };
        let Some(cons_list) = consumers.get(&ch_out) else {
            continue;
        };
        if cons_list.iter().any(|&c| graph[c].as_any().downcast_ref::<Reassemble>().is_some()) {
            let Some(&ch_in) = buf.data_inputs.first() else {
                continue;
            };
            pre_reassemble_buf.push((i, ch_in));
        }
    }
    if pre_reassemble_buf.len() != 8 {
        return None;
    }

    let all_buf_out: Vec<(usize, ChannelID)> = graph
        .iter()
        .enumerate()
        .filter_map(|(i, n)| {
            n.as_any()
                .downcast_ref::<Bufferize>()
                .and_then(|b| b.data_outputs.first().copied().map(|o| (i, o)))
        })
        .collect();

    let mut bridge_pairs: Vec<(usize, usize, usize)> = Vec::new();
    for (e_idx, ch_end) in pre_reassemble_buf {
        let bwd = backward_nodes(graph, &producers, &[ch_end]);
        let mut best: Option<(usize, ChannelID, usize)> = None;
        for &(b_idx, ch_out) in &all_buf_out {
            if !bwd.contains(&b_idx) {
                continue;
            }
            let Some(&d) = ch_depth.get(&ch_out) else {
                continue;
            };
            let fwd = forward_nodes(graph, &consumers, &[ch_out]);
            if !fwd.contains(&e_idx) {
                continue;
            }
            match best {
                None => best = Some((b_idx, ch_out, d)),
                Some((_, _, bd)) if d < bd => best = Some((b_idx, ch_out, d)),
                _ => {}
            }
        }
        let Some((s_idx, _ch_start, _d)) = best else {
            return None;
        };
        let Some(buf) = graph[s_idx].as_any().downcast_ref::<Bufferize>() else {
            return None;
        };
        let Some(&first_in) = buf.data_inputs.first() else {
            continue;
        };
        let Some(&p_idx) = producers.get(&first_in) else {
            continue;
        };
        let k = bridge_pairs.len();
        bridge_pairs.push((p_idx, s_idx, k));
    }
    if bridge_pairs.len() != 8 {
        return None;
    }

    let merge_ctx = graph
        .iter()
        .filter_map(|n| n.get_meta().context)
        .max()
        .map(|m| m.saturating_add(1))
        .unwrap_or(MOE_INPUT_ROUTER_CONTEXT.saturating_add(1))
        .max(16);

    for (p_idx, s_idx, k) in &bridge_pairs {
        let branch_ctx = graph[*s_idx]
            .get_meta()
            .context
            .unwrap_or_else(|| MOE_INPUT_ROUTER_CONTEXT + 1 + *k);
        let pg = MOE_BRIDGE_PLACEMENT_GROUP_BASE + *k;
        graph[*p_idx].get_meta_mut().context = Some(MOE_INPUT_ROUTER_CONTEXT);
        graph[*p_idx].get_meta_mut().placement_group = Some(pg);
        graph[*s_idx].get_meta_mut().context = Some(branch_ctx);
        graph[*s_idx].get_meta_mut().placement_group = Some(pg);
    }

    let merge_nodes = forward_closure_from_reassembles(graph, &consumers);
    for &i in &merge_nodes {
        let m = graph[i].get_meta_mut();
        m.context = Some(merge_ctx);
        m.merge_isolated_region = true;
    }

    Some((bridge_pairs.len(), merge_nodes.len()))
}

fn channel_producers(graph: &[Box<dyn Node>]) -> HashMap<ChannelID, usize> {
    let mut m = HashMap::new();
    for (i, n) in graph.iter().enumerate() {
        for o in n.get_outputs() {
            m.insert(o, i);
        }
    }
    m
}

fn channel_consumers(graph: &[Box<dyn Node>]) -> HashMap<ChannelID, Vec<usize>> {
    let mut m: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (i, n) in graph.iter().enumerate() {
        for inp in n.get_inputs() {
            m.entry(inp).or_default().push(i);
        }
    }
    m
}

fn forward_nodes(
    graph: &[Box<dyn Node>],
    consumers: &HashMap<ChannelID, Vec<usize>>,
    start_channels: &[ChannelID],
) -> HashSet<usize> {
    let mut visited_ch = HashSet::new();
    let mut visited_n = HashSet::new();
    let mut stack: Vec<ChannelID> = start_channels.to_vec();
    while let Some(ch) = stack.pop() {
        if !visited_ch.insert(ch) {
            continue;
        }
        for &cons in consumers.get(&ch).into_iter().flatten() {
            visited_n.insert(cons);
            for o in graph[cons].get_outputs() {
                stack.push(o);
            }
        }
    }
    visited_n
}

fn backward_nodes(
    graph: &[Box<dyn Node>],
    producers: &HashMap<ChannelID, usize>,
    end_channels: &[ChannelID],
) -> HashSet<usize> {
    let mut visited_ch = HashSet::new();
    let mut visited_n = HashSet::new();
    let mut stack: Vec<ChannelID> = end_channels.to_vec();
    while let Some(ch) = stack.pop() {
        if !visited_ch.insert(ch) {
            continue;
        }
        if let Some(&prod) = producers.get(&ch) {
            visited_n.insert(prod);
            for i in graph[prod].get_inputs() {
                stack.push(i);
            }
        }
    }
    visited_n
}

fn channel_depth_from_partition_outputs(
    graph: &[Box<dyn Node>],
    consumers: &HashMap<ChannelID, Vec<usize>>,
) -> HashMap<ChannelID, usize> {
    let mut depth: HashMap<ChannelID, usize> = HashMap::new();
    let mut q = VecDeque::new();
    for n in graph.iter() {
        let Some(p) = n.as_any().downcast_ref::<Partition>() else {
            continue;
        };
        for &och in &p.outputs {
            if depth.insert(och, 0).is_none() {
                q.push_back(och);
            }
        }
    }
    while let Some(ch) = q.pop_front() {
        let d = depth[&ch];
        for &cons in consumers.get(&ch).into_iter().flatten() {
            let nd = d.saturating_add(1);
            for o in graph[cons].get_outputs() {
                if depth.get(&o).map_or(true, |&od| nd < od) {
                    depth.insert(o, nd);
                    q.push_back(o);
                }
            }
        }
    }
    depth
}

/// All nodes reachable forward from every [`Reassemble`] node's outputs (merge + downstream).
fn forward_closure_from_reassembles(
    graph: &[Box<dyn Node>],
    consumers: &HashMap<ChannelID, Vec<usize>>,
) -> HashSet<usize> {
    let mut seeds = Vec::new();
    for (i, n) in graph.iter().enumerate() {
        if n.as_any().downcast_ref::<Reassemble>().is_some() {
            seeds.push(i);
        }
    }
    let mut seen = HashSet::new();
    let mut stack: Vec<usize> = seeds;
    while let Some(i) = stack.pop() {
        if !seen.insert(i) {
            continue;
        }
        for o in graph[i].get_outputs() {
            for &c in consumers.get(&o).into_iter().flatten() {
                stack.push(c);
            }
        }
    }
    seen
}
