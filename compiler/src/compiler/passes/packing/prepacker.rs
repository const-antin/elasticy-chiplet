//! Deterministic greedy prepacker that seeds `annealer::pack` with dense,
//! hardware-legal groups instead of singletons.
//!
//! Every candidate group is validated through `Problem::layouts_ref` (the exact
//! same template, convexity, ownership, context, shared-placement-group and
//! 4-lane port oracle used by the annealer and BSV codegen).

use super::{Group, Problem, SeedUsage};
use crate::compiler::{
    fabric::{node_type_to_tile_type, TileType},
    graph::nodetype::NodeType,
};
use std::collections::{BTreeMap, HashSet};

fn anchor_priority(nt: NodeType) -> u8 {
    match nt {
        NodeType::IO => 0,
        NodeType::Matmul => 1,
        NodeType::PMU => 2,
        NodeType::ElementWise => 3,
        NodeType::Meta => 4,
        NodeType::Collective => 5,
    }
}

fn has_preferred_layout(
    p: &Problem,
    layouts: &[Group],
    allow_io: bool,
    allow_mmu: bool,
) -> bool {
    layouts.iter().any(|g| {
        let ty = p.template_tile_type[g.template];
        (allow_io || ty != TileType::IO) && (allow_mmu || ty != TileType::MMU)
    })
}

fn group_layout_key(
    p: &Problem,
    usage: &SeedUsage,
    g: &Group,
    allow_io: bool,
    allow_mmu: bool,
) -> (usize, u8, usize, usize, usize) {
    let ty = p.template_tile_type[g.template];
    let first = g.nodes[0];
    let phase = p.phase[first];
    let owner = p.node_owner[first];

    let global_used = usage.usage.get(&(phase, ty)).copied().unwrap_or(0);
    let global_cap = p.capacity.get(&ty).copied().unwrap_or(0);
    let mut overflow = usize::from(global_used >= global_cap);

    let pressure_bp = if let Some(o) = owner {
        let owned_used = usage.owned.get(&(phase, o, ty)).copied().unwrap_or(0);
        let owned_cap = p.owner_limit(phase, o, ty);
        if owned_used >= owned_cap {
            overflow += 1;
        }
        if owned_cap == 0 {
            100_000
        } else {
            (owned_used * 10_000) / owned_cap
        }
    } else if global_cap == 0 {
        100_000
    } else {
        (global_used * 10_000) / global_cap
    };

    for &n in &g.nodes {
        if let Some(pg) = p.ctx.graph[n]
            .get_meta()
            .placement_group
            .filter(|pg| p.shared_placement_groups.contains(pg))
        {
            if usage.coloc.get(&pg).is_some_and(|&prev| prev != ty) {
                overflow += 1;
            }
        }
    }

    let unwanted_scarce = if !allow_io && ty == TileType::IO {
        3
    } else if !allow_mmu && ty == TileType::MMU {
        2
    } else if ty == TileType::PMU
        && !g
            .nodes
            .iter()
            .any(|&u| p.ctx.node_types[u] == NodeType::PMU)
    {
        // Prefer CU (COMPUTE_DIRECT) over PMU (PMU_SCAN) for small pure EW/Meta
        // groups that fit CU, keeping scarce PMU tiles free for PMU_SCAN chains
        // and cross-phase boundary buffers in phase_concat.
        1
    } else {
        0
    };

    (
        overflow,
        unwanted_scarce,
        pressure_bp,
        p.template_len[g.template],
        g.template,
    )
}

fn select_best_layout(
    p: &Problem,
    usage: &SeedUsage,
    layouts: &[Group],
    allow_io: bool,
    allow_mmu: bool,
) -> Option<Group> {
    layouts
        .iter()
        .min_by_key(|g| group_layout_key(p, usage, g, allow_io, allow_mmu))
        .cloned()
}

fn external_port_counts(
    p: &Problem,
    nodes: &[usize],
    raw_in_len: &[usize],
    raw_out_len: &[usize],
) -> (usize, usize) {
    let mut ext_in = 0usize;
    let mut ext_out = 0usize;
    for &u in nodes {
        for &(src, _) in &p.in_edges[u] {
            if !nodes.contains(&src) {
                ext_in += 1;
            }
        }
        let total_ins = raw_in_len[u];
        let internal_or_known_ins = p.in_edges[u].len();
        if total_ins > internal_or_known_ins {
            ext_in += total_ins - internal_or_known_ins;
        }
        for &(dst, _) in &p.out_edges[u] {
            if !nodes.contains(&dst) {
                ext_out += 1;
            }
        }
        let total_outs = raw_out_len[u];
        let internal_or_known_outs = p.out_edges[u].len();
        if total_outs > internal_or_known_outs {
            ext_out += total_outs - internal_or_known_outs;
        }
    }
    (ext_in, ext_out)
}

/// Deterministically prepack all nodes not in `assigned` into dense, legal
/// groups appended to `groups`. Preserves `groups[0..reserved_count]` verbatim.
pub(super) fn prepack_initial_groups(
    p: &mut Problem,
    groups: &mut Vec<Group>,
    assigned: &HashSet<usize>,
    seed_usage: &mut SeedUsage,
) -> Result<(), String> {
    let n_nodes = p.ctx.graph.len();
    let reserved_count = groups.len();
    let prev_scan_budget = p.scan_budget;
    // Bounded backtracking keeps prepacking O(N) on 50k-80k node chiplet graphs;
    // layouts cache is cleared on exit so the annealer uses the full budget.
    p.scan_budget = 256;
    let raw_in_len: Vec<usize> = p.ctx.graph.iter().map(|n| n.get_inputs().len()).collect();
    let raw_out_len: Vec<usize> = p.ctx.graph.iter().map(|n| n.get_outputs().len()).collect();
    let mut packed = vec![false; n_nodes];
    for &u in assigned {
        packed[u] = true;
    }

    // Collect unassigned nodes ordered by anchor priority, topological rank, and index.
    let mut seeds: Vec<usize> = (0..n_nodes).filter(|&u| !packed[u]).collect();
    seeds.sort_unstable_by_key(|&u| (anchor_priority(p.ctx.node_types[u]), p.topo_rank[u], u));

    // ---- Stage 1: Anchor-seeded connected greedy growth ----
    let mut trial = Vec::with_capacity(p.max_template_len);
    let mut cand_buf: Vec<(u8, u32, usize)> = Vec::with_capacity(32);

    for seed in seeds {
        if packed[seed] {
            continue;
        }
        let seed_ctx = p.node_context[seed];
        let seed_owner = p.node_owner[seed];
        let seed_ty = p.ctx.node_types[seed];
        let allow_io = seed_ty == NodeType::IO;
        let allow_mmu = seed_ty == NodeType::Matmul;
        let mut has_pmu = seed_ty == NodeType::PMU;

        let mut cur = vec![seed];
        packed[seed] = true;

        while cur.len() < p.max_template_len {
            cand_buf.clear();
            for &u in &cur {
                for &(dst, _) in &p.out_edges[u] {
                    if packed[dst]
                        || p.node_context[dst] != seed_ctx
                        || p.node_owner[dst] != seed_owner
                    {
                        continue;
                    }
                    let nt = p.ctx.node_types[dst];
                    if (!allow_io && nt == NodeType::IO)
                        || (!allow_mmu && nt == NodeType::Matmul)
                        || (has_pmu && !allow_mmu && nt == NodeType::PMU)
                    {
                        continue;
                    }
                    let all_deps_ready = p.in_edges[dst].iter().all(|&(src, _)| packed[src]);
                    let prio = if all_deps_ready { 0 } else { 1 };
                    cand_buf.push((prio, p.topo_rank[dst], dst));
                }
                for &(src, _) in &p.in_edges[u] {
                    if packed[src]
                        || p.node_context[src] != seed_ctx
                        || p.node_owner[src] != seed_owner
                    {
                        continue;
                    }
                    let nt = p.ctx.node_types[src];
                    if (!allow_io && nt == NodeType::IO)
                        || (!allow_mmu && nt == NodeType::Matmul)
                        || (has_pmu && !allow_mmu && nt == NodeType::PMU)
                    {
                        continue;
                    }
                    cand_buf.push((2, p.topo_rank[src], src));
                }
            }
            if cand_buf.is_empty() {
                break;
            }
            cand_buf.sort_unstable();
            // Deduplicate by node id while preserving best priority order.
            let mut added = false;
            let mut tried_nodes: Vec<usize> = Vec::with_capacity(cand_buf.len());
            for &(_, _, c) in &cand_buf {
                if tried_nodes.contains(&c) {
                    continue;
                }
                tried_nodes.push(c);
                trial.clear();
                trial.extend_from_slice(&cur);
                trial.push(c);
                let layouts = p.layouts_ref(&trial).to_vec();
                if has_preferred_layout(p, &layouts, allow_io, allow_mmu) {
                    cur.push(c);
                    packed[c] = true;
                    if p.ctx.node_types[c] == NodeType::PMU {
                        has_pmu = true;
                    }
                    added = true;
                    break;
                }
            }
            if !added {
                break;
            }
        }

        let layouts = p.layouts_ref(&cur).to_vec();
        let Some(g) = select_best_layout(p, seed_usage, &layouts, allow_io, allow_mmu) else {
            return Err(format!(
                "operator {seed} cannot fit any hardware template's slots and ports"
            ));
        };
        seed_usage.append(p, &g);
        groups.push(g);
    }

    // ---- Stage 2: Connected group-to-group coalescing ----
    let mut alive = vec![true; groups.len()];
    let mut node_group = vec![usize::MAX; n_nodes];
    for (gid, g) in groups.iter().enumerate() {
        for &u in &g.nodes {
            node_group[u] = gid;
        }
    }

    let mut nbr_groups: Vec<usize> = Vec::with_capacity(16);
    for _sweep in 0..3 {
        let mut merged_any = false;
        for a in reserved_count..groups.len() {
            if !alive[a] || groups[a].nodes.len() >= p.max_template_len {
                continue;
            }
            let ctx_a = p.node_context[groups[a].nodes[0]];
            let owner_a = p.node_owner[groups[a].nodes[0]];
            let a_io = groups[a]
                .nodes
                .iter()
                .any(|&u| p.ctx.node_types[u] == NodeType::IO);
            let a_mmu = groups[a]
                .nodes
                .iter()
                .any(|&u| p.ctx.node_types[u] == NodeType::Matmul);

            nbr_groups.clear();
            for &u in &groups[a].nodes {
                for &v in &p.neighbors[u] {
                    let b = node_group[v];
                    if b >= reserved_count
                        && b != a
                        && alive[b]
                        && p.node_context[v] == ctx_a
                        && p.node_owner[v] == owner_a
                        && groups[a].nodes.len() + groups[b].nodes.len() <= p.max_template_len
                    {
                        nbr_groups.push(b);
                    }
                }
            }
            if nbr_groups.is_empty() {
                continue;
            }
            nbr_groups.sort_unstable();
            nbr_groups.dedup();

            for &b in &nbr_groups {
                if !alive[b] {
                    continue;
                }
                let b_io = groups[b]
                    .nodes
                    .iter()
                    .any(|&u| p.ctx.node_types[u] == NodeType::IO);
                let b_mmu = groups[b]
                    .nodes
                    .iter()
                    .any(|&u| p.ctx.node_types[u] == NodeType::Matmul);
                if (a_io && b_io) || (a_mmu && b_mmu) {
                    continue;
                }
                let allow_io = a_io || b_io;
                let allow_mmu = a_mmu || b_mmu;
                trial.clear();
                trial.extend_from_slice(&groups[a].nodes);
                trial.extend_from_slice(&groups[b].nodes);
                let layouts = p.layouts_ref(&trial).to_vec();
                if has_preferred_layout(p, &layouts, allow_io, allow_mmu) {
                    if let Some(new_g) = layouts
                        .iter()
                        .filter(|g| {
                            let ty = p.template_tile_type[g.template];
                            (allow_io || ty != TileType::IO) && (allow_mmu || ty != TileType::MMU)
                        })
                        .min_by_key(|g| (p.template_len[g.template], g.template))
                        .cloned()
                    {
                        for &u in &new_g.nodes {
                            node_group[u] = a;
                        }
                        groups[a] = new_g;
                        alive[b] = false;
                        merged_any = true;
                        break;
                    }
                }
            }
        }
        if !merged_any {
            break;
        }
    }

    // Compact after Stage 2.
    let mut write = 0usize;
    for read in 0..groups.len() {
        if alive[read] {
            if write != read {
                groups.swap(write, read);
            }
            write += 1;
        }
    }
    groups.truncate(write);

    // ---- Stage 3: Disconnected same-(context, owner) bin-packing of pure EW/Meta groups ----
    let mut alive = vec![true; groups.len()];
    let mut buckets: BTreeMap<(Option<usize>, Option<usize>), Vec<usize>> = BTreeMap::new();
    for gid in reserved_count..groups.len() {
        let g = &groups[gid];
        let is_pure_ew_meta = g.nodes.iter().all(|&u| {
            matches!(p.ctx.node_types[u], NodeType::ElementWise | NodeType::Meta)
                && !p.is_replay_anchor[u]
                && p.node_shared_pg[u].is_none()
        });
        if !is_pure_ew_meta {
            continue;
        }
        let key = (p.node_context[g.nodes[0]], p.node_owner_id[g.nodes[0]]);
        buckets.entry(key).or_default().push(gid);
    }

    for (_bucket_key, mut gids) in buckets {
        if gids.len() <= 1 {
            continue;
        }
        // First-Fit Decreasing by node count, then deterministic gid order.
        gids.sort_unstable_by_key(|&gid| (std::cmp::Reverse(groups[gid].nodes.len()), gid));
        let mut open_bins: Vec<(usize, usize, usize)> = Vec::new();
        for gid in gids {
            let (g_in, g_out) = external_port_counts(p, &groups[gid].nodes, &raw_in_len, &raw_out_len);
            let g_len = groups[gid].nodes.len();
            let mut placed = false;
            let scan_limit = open_bins.len().min(24);
            for bin_idx in 0..scan_limit {
                let (bin_gid, bin_in, bin_out) = open_bins[bin_idx];
                if bin_in + g_in > 4 || bin_out + g_out > 4 {
                    continue;
                }
                if groups[bin_gid].nodes.len() + g_len > p.max_template_len {
                    continue;
                }
                trial.clear();
                trial.extend_from_slice(&groups[bin_gid].nodes);
                trial.extend_from_slice(&groups[gid].nodes);
                let layouts = p.layouts_ref(&trial).to_vec();
                if let Some(new_g) = layouts
                    .iter()
                    .filter(|g| {
                        let ty = p.template_tile_type[g.template];
                        ty != TileType::IO && ty != TileType::MMU
                    })
                    .min_by_key(|g| (p.template_len[g.template], g.template))
                    .cloned()
                {
                    let (new_in, new_out) =
                        external_port_counts(p, &new_g.nodes, &raw_in_len, &raw_out_len);
                    groups[bin_gid] = new_g;
                    alive[gid] = false;
                    if (new_in >= 4 && new_out >= 4)
                        || groups[bin_gid].nodes.len() >= p.max_template_len
                    {
                        open_bins.swap_remove(bin_idx);
                    } else {
                        open_bins[bin_idx] = (bin_gid, new_in, new_out);
                    }
                    placed = true;
                    break;
                }
            }
            if !placed && !(g_in >= 4 && g_out >= 4) && g_len < p.max_template_len {
                open_bins.push((gid, g_in, g_out));
            }
        }
    }

    // Compact after Stage 3.
    let mut write = 0usize;
    for read in 0..groups.len() {
        if alive[read] {
            if write != read {
                groups.swap(write, read);
            }
            write += 1;
        }
    }
    groups.truncate(write);

    // ---- Stage 4: Capacity-aware template rebalancing (CU vs PMU vs MMU) ----
    let mut balanced_usage = SeedUsage::new(p, &groups[..reserved_count]);
    // Process constrained groups (IO, Matmul, PMU) first so scarce tiles are
    // accounted for before flexible pure EW/Meta groups pick CU vs PMU.
    let mut order: Vec<usize> = (reserved_count..groups.len()).collect();
    order.sort_unstable_by_key(|&gid| {
        let min_prio = groups[gid]
            .nodes
            .iter()
            .map(|&u| anchor_priority(p.ctx.node_types[u]))
            .min()
            .unwrap_or(5);
        (min_prio, gid)
    });
    for gid in order {
        let allow_io = groups[gid]
            .nodes
            .iter()
            .any(|&u| p.ctx.node_types[u] == NodeType::IO);
        let allow_mmu = groups[gid]
            .nodes
            .iter()
            .any(|&u| p.ctx.node_types[u] == NodeType::Matmul);
        let nodes_snapshot = groups[gid].nodes.clone();
        let layouts = p.layouts_ref(&nodes_snapshot).to_vec();
        if let Some(best_g) = select_best_layout(p, &balanced_usage, &layouts, allow_io, allow_mmu) {
            balanced_usage.append(p, &best_g);
            groups[gid] = best_g;
        } else {
            balanced_usage.append(p, &groups[gid]);
        }
    }
    *seed_usage = balanced_usage;
    p.scan_budget = prev_scan_budget;
    p.layouts.clear();

    let _ = node_type_to_tile_type;
    Ok(())
}
