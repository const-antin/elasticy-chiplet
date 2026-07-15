use std::collections::{HashMap, HashSet, VecDeque};

use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;
use crate::hwsim::passes::packed_packing::node_to_nodetype;

/// Reorders a group's `node_ids` to match its ACTUAL fixed physical
/// pipeline stage sequence, per `nts` (the group's canonical role-type
/// sequence, e.g. `[PMU, Meta, Meta, Meta, ElementWise]` for a
/// PMU_3META_COMPUTE tile). See `Reconfigurable_PMU_3META_COMPUTE.bsv`:
/// pmu1/mu1/mu2/mu3/cu1 are wired as a FIXED 5-stage pipeline
/// (`internal_fifos[0]->pmu1->[1]->mu1->[2]->mu2->[3]->mu3->[4]->cu1->[5]`),
/// regardless of the order nodes were inserted into the group during
/// packing.
///
/// `node_ids`' own order reflects packing-time insertion order (the anchor
/// node first, then whichever slot got filled next -- see
/// `packed_packing::build_group_for_anchor`) -- NOT the hardware's stage
/// order. This buckets `node_ids` by `NodeType` (preserving each bucket's
/// relative order) and re-emits them in the order `nts` visits each type,
/// exactly mirroring how `packed_codegen.rs` pulls from per-type queues
/// (q_pmu/q_meta/q_cu/...) to fill the pmu1/mu1/mu2/mu3/cu1 template
/// fields. Every position-sensitive computation in `assign_ports` (which
/// port is "occupied" when, what a forward edge may safely reuse) must
/// agree with this same order, or it reasons about the wrong stage.
pub fn canonical_stage_order(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    nts: &[NodeType],
) -> Vec<usize> {
    let mut by_type: HashMap<NodeType, Vec<usize>> = HashMap::new();
    for &nid in node_ids {
        by_type.entry(node_to_nodetype(&nodes[nid])).or_default().push(nid);
    }
    let mut cursors: HashMap<NodeType, usize> = HashMap::new();
    let mut order = Vec::with_capacity(node_ids.len());
    for &t in nts {
        let cursor = cursors.entry(t).or_insert(0);
        if let Some(&nid) = by_type.get(&t).and_then(|b| b.get(*cursor)) {
            order.push(nid);
            *cursor += 1;
        }
    }
    assert_eq!(
        order.len(), node_ids.len(),
        "canonical_stage_order: {} of {} nodes in this group have a NodeType \
         not present in its template's role sequence {:?}",
        node_ids.len() - order.len(), node_ids.len(), nts,
    );
    order
}

pub struct PortAssignment {
    /// Channel -> chosen port index.
    /// - For group-port edges (cross-group + intra-group backedges): this is the group output port.
    /// - For internal forward edges: this is the producer node's output port.
    pub ch_to_port: HashMap<ChannelID, u32>,

    /// Channel -> (dest_group_id, dest_group_port).
    /// - For internal forward edges: (same_gid, producer_out_port).
    pub ch_to_dst: HashMap<ChannelID, (usize, u32)>,
}

#[derive(Clone)]
struct Edge {
    u: usize,              // left vertex  = producer group id
    v: usize,              // right vertex = consumer group id
    ch: Option<ChannelID>, // None for dummy edges
    color: Option<u32>,
}

fn hopcroft_karp(
    n_left: usize,
    n_right: usize,
    adj: &[Vec<usize>], // per-left list of edge indices
    edges: &[Edge],
    active: &[bool],
) -> Vec<Option<usize>> {
    let mut match_l: Vec<Option<usize>> = vec![None; n_left];
    let mut match_r: Vec<Option<usize>> = vec![None; n_right];
    let mut dist: Vec<i32> = vec![-1; n_left];

    let bfs = |match_l: &Vec<Option<usize>>,
               match_r: &Vec<Option<usize>>,
               dist: &mut Vec<i32>|
     -> bool {
        let mut q = VecDeque::new();
        for u in 0..n_left {
            if match_l[u].is_none() {
                dist[u] = 0;
                q.push_back(u);
            } else {
                dist[u] = -1;
            }
        }

        let mut found_free = false;
        while let Some(u) = q.pop_front() {
            for &eidx in &adj[u] {
                if !active[eidx] {
                    continue;
                }
                let v = edges[eidx].v;
                if let Some(mu) = match_r[v] {
                    if dist[mu] < 0 {
                        dist[mu] = dist[u] + 1;
                        q.push_back(mu);
                    }
                } else {
                    found_free = true;
                }
            }
        }
        found_free
    };

    fn dfs(
        u: usize,
        adj: &[Vec<usize>],
        edges: &[Edge],
        active: &[bool],
        dist: &[i32],
        match_l: &mut [Option<usize>],
        match_r: &mut [Option<usize>],
        seen: &mut [bool],
    ) -> bool {
        if seen[u] {
            return false;
        }
        seen[u] = true;

        for &eidx in &adj[u] {
            if !active[eidx] {
                continue;
            }
            let v = edges[eidx].v;

            if let Some(mu) = match_r[v] {
                if dist[mu] == dist[u] + 1 && dfs(mu, adj, edges, active, dist, match_l, match_r, seen) {
                    match_l[u] = Some(v);
                    match_r[v] = Some(u);
                    return true;
                }
            } else {
                match_l[u] = Some(v);
                match_r[v] = Some(u);
                return true;
            }
        }
        false
    }

    while bfs(&match_l, &match_r, &mut dist) {
        let mut seen = vec![false; n_left];
        for u in 0..n_left {
            if match_l[u].is_none() {
                let _ = dfs(u, adj, edges, active, &dist, &mut match_l, &mut match_r, &mut seen);
            }
        }
    }

    match_l
}

/// k-edge-coloring for bipartite multigraph with max degree <= k:
/// 1) add dummy edges to make it k-regular
/// 2) peel k perfect matchings (colors 0..k-1)
fn edge_color_bipartite_k(n: usize, k: u32, edges: &mut Vec<Edge>) {
    let k = k as usize;

    // degree check + stubs
    let mut deg_l = vec![0usize; n];
    let mut deg_r = vec![0usize; n];
    for e in edges.iter() {
        deg_l[e.u] += 1;
        deg_r[e.v] += 1;
    }
    for i in 0..n {
        assert!(deg_l[i] <= k, "group {} out-degree {} exceeds k={}", i, deg_l[i], k);
        assert!(deg_r[i] <= k, "group {} in-degree {} exceeds k={}", i, deg_r[i], k);
    }

    // add dummy edges to make k-regular
    let mut left_stubs = Vec::new();
    let mut right_stubs = Vec::new();
    for i in 0..n {
        for _ in deg_l[i]..k {
            left_stubs.push(i);
        }
        for _ in deg_r[i]..k {
            right_stubs.push(i);
        }
    }
    assert_eq!(left_stubs.len(), right_stubs.len());
    for (u, v) in left_stubs.into_iter().zip(right_stubs.into_iter()) {
        edges.push(Edge {
            u,
            v,
            ch: None,
            color: None,
        });
    }

    // adjacency
    let m = edges.len();
    let mut adj: Vec<Vec<usize>> = vec![Vec::new(); n];
    for (idx, e) in edges.iter().enumerate() {
        adj[e.u].push(idx);
    }

    let mut active = vec![true; m];

    // peel matchings
    for color in 0..k {
        let match_l = hopcroft_karp(n, n, &adj, edges, &active);

        for u in 0..n {
            let v = match_l[u].expect("no perfect matching; violated degree assumptions");

            // pick an active edge realizing (u,v)
            let mut picked = None;
            for &eidx in &adj[u] {
                if !active[eidx] {
                    continue;
                }
                if edges[eidx].v == v {
                    picked = Some(eidx);
                    break;
                }
            }
            let eidx = picked.expect("matched (u,v) has no active parallel edge");
            edges[eidx].color = Some(color as u32);
            active[eidx] = false;
        }
    }
}

/// Edge-color a directed multigraph with **shared ports**.
///
/// Each edge u→v occupies one port at u (output side) and one port at v (input
/// side).  Because every group lane is bidirectional, we must ensure that ALL
/// edges incident to a vertex — regardless of direction — receive distinct
/// colors.  Self-loops consume a single color at their vertex.
///
/// Uses a greedy algorithm that processes the most constrained edges first.
#[allow(dead_code)]
fn edge_color_shared_ports(n: usize, k: u32, edges: &mut Vec<Edge>) {
    let real: Vec<usize> = (0..edges.len())
        .filter(|&i| edges[i].ch.is_some())
        .collect();

    if real.is_empty() { return; }

    let mut deg = vec![0usize; n];
    for &i in &real {
        if edges[i].u == edges[i].v {
            deg[edges[i].u] += 1;
        } else {
            deg[edges[i].u] += 1;
            deg[edges[i].v] += 1;
        }
    }
    for v in 0..n {
        assert!(
            deg[v] <= k as usize,
            "group {} total port-degree {} exceeds usable_ports={}",
            v, deg[v], k
        );
    }

    let mut order = real.clone();
    order.sort_by(|&a, &b| {
        let da = deg[edges[a].u] + if edges[a].u != edges[a].v { deg[edges[a].v] } else { 0 };
        let db = deg[edges[b].u] + if edges[b].u != edges[b].v { deg[edges[b].v] } else { 0 };
        db.cmp(&da)
    });

    let mut used: Vec<Vec<bool>> = vec![vec![false; k as usize]; n];

    for &ei in &order {
        let u = edges[ei].u;
        let v = edges[ei].v;

        let mut chosen = None;
        for c in 0..k as usize {
            if !used[u][c] && !used[v][c] {
                chosen = Some(c as u32);
                break;
            }
        }

        let color = chosen.unwrap_or_else(|| {
            panic!(
                "Cannot assign port for edge {:?} ({} -> {}); \
                 ports used at {}: {:?}, ports used at {}: {:?}",
                edges[ei].ch, u, v,
                u, (0..k).filter(|&c| used[u][c as usize]).collect::<Vec<_>>(),
                v, (0..k).filter(|&c| used[v][c as usize]).collect::<Vec<_>>(),
            )
        });

        edges[ei].color = Some(color);
        used[u][color as usize] = true;
        if u != v {
            used[v][color as usize] = true;
        }
    }
}

/// Detect and resolve temporal conflicts after bipartite edge coloring.
///
/// A temporal conflict occurs at a group when an outgoing edge (produced at
/// position P) and an incoming edge (consumed at position C) share the same
/// port, and P < C.  In this case the outgoing write clobbers the incoming
/// data before the consumer reads it.
///
/// Resolution: pick an alternative color for the outgoing edge that avoids
/// the conflict, then propagate via Kempe-chain swaps to keep the bipartite
/// coloring valid.
fn resolve_temporal_conflicts(
    edges: &mut Vec<Edge>,
    k: u32,
    _nodes: &[Box<dyn Node>],
    _groups: &[(String, Vec<usize>, Vec<NodeType>)],
    ch_producer: &HashMap<ChannelID, usize>,
    ch_consumer: &HashMap<ChannelID, usize>,
    node_to_pos: &HashMap<usize, usize>,
) {
    let n_groups = _groups.len();
    let max_rounds = n_groups * k as usize;

    for _round in 0..max_rounds {
        // ---- detect first conflict ----
        // (gid, port, out_edge_idx, in_edge_idx)
        let mut conflict: Option<(usize, u32, usize, usize)> = None;

        'outer: for gid in 0..n_groups {
            let mut in_port: HashMap<u32, (usize, usize)> = HashMap::new();  // port -> (edge_idx, consumer_pos)
            let mut out_port: HashMap<u32, (usize, usize)> = HashMap::new(); // port -> (edge_idx, producer_pos)

            for (eidx, e) in edges.iter().enumerate() {
                if e.ch.is_none() { continue; }
                let port = e.color.unwrap();
                let ch = e.ch.as_ref().unwrap();

                if e.v == gid && e.u != gid {
                    if let Some(&cid) = ch_consumer.get(ch) {
                        in_port.insert(port, (eidx, node_to_pos[&cid]));
                    }
                }
                if e.u == gid && e.v != gid {
                    if let Some(&pid) = ch_producer.get(ch) {
                        out_port.insert(port, (eidx, node_to_pos[&pid]));
                    }
                }
            }

            for (&port, &(in_eidx, consumer_pos)) in &in_port {
                if let Some(&(out_eidx, producer_pos)) = out_port.get(&port) {
                    if producer_pos < consumer_pos {
                        conflict = Some((gid, port, out_eidx, in_eidx));
                        break 'outer;
                    }
                }
            }
        }

        let Some((gid, c, out_eidx, in_eidx)) = conflict else { return; };

        // Try to resolve by re-coloring either the outgoing or incoming edge.
        let snapshot: Vec<Option<u32>> = edges.iter().map(|e| e.color).collect();
        let mut resolved = false;

        // Attempt A: re-color the outgoing edge
        {
            let dest_gid = edges[out_eidx].v;
            let mut out_colors_at_src: HashSet<u32> = HashSet::new();
            let mut in_colors_at_dest: HashSet<u32> = HashSet::new();
            let mut in_info_at_src: HashMap<u32, usize> = HashMap::new();

            for (eidx, e) in edges.iter().enumerate() {
                if e.ch.is_none() || eidx == out_eidx { continue; }
                let port = e.color.unwrap();
                if e.u == gid { out_colors_at_src.insert(port); }
                if e.v == dest_gid { in_colors_at_dest.insert(port); }
                if e.v == gid && e.u != gid {
                    let ch = e.ch.as_ref().unwrap();
                    if let Some(&cid) = ch_consumer.get(ch) {
                        in_info_at_src.insert(port, node_to_pos[&cid]);
                    }
                }
            }

            let producer_pos = {
                let ch = edges[out_eidx].ch.as_ref().unwrap();
                node_to_pos[&ch_producer[ch]]
            };

            // Direct reassignment (no chain)
            let d = (0..k).find(|&q| {
                if q == c { return false; }
                if out_colors_at_src.contains(&q) { return false; }
                if in_colors_at_dest.contains(&q) { return false; }
                if let Some(&cp) = in_info_at_src.get(&q) {
                    if producer_pos < cp { return false; }
                }
                true
            });

            if let Some(d) = d {
                edges[out_eidx].color = Some(d);
                resolved = true;
            } else {
                // Kempe chain fallback
                for q in 0..k {
                    if q == c { continue; }
                    if out_colors_at_src.contains(&q) { continue; }
                    if let Some(&cp) = in_info_at_src.get(&q) {
                        if producer_pos < cp { continue; }
                    }
                    for (i, col) in snapshot.iter().enumerate() {
                        edges[i].color = *col;
                    }
                    kempe_chain_swap(edges, out_eidx, c, q);
                    if !has_temporal_conflict(edges, k, n_groups, ch_producer, ch_consumer, node_to_pos) {
                        resolved = true;
                        break;
                    }
                }
            }
        }

        // Attempt B: re-color the incoming edge instead
        if !resolved {
            for (i, col) in snapshot.iter().enumerate() {
                edges[i].color = *col;
            }

            let src_gid = edges[in_eidx].u;
            let mut in_colors_at_gid: HashSet<u32> = HashSet::new();
            let mut out_colors_at_src: HashSet<u32> = HashSet::new();
            let mut out_info_at_gid: HashMap<u32, usize> = HashMap::new();

            for (eidx, e) in edges.iter().enumerate() {
                if e.ch.is_none() || eidx == in_eidx { continue; }
                let port = e.color.unwrap();
                if e.v == gid { in_colors_at_gid.insert(port); }
                if e.u == src_gid { out_colors_at_src.insert(port); }
                if e.u == gid && e.v != gid {
                    let ch = e.ch.as_ref().unwrap();
                    if let Some(&pid) = ch_producer.get(ch) {
                        out_info_at_gid.insert(port, node_to_pos[&pid]);
                    }
                }
            }

            let consumer_pos = {
                let ch = edges[in_eidx].ch.as_ref().unwrap();
                node_to_pos[&ch_consumer[ch]]
            };

            // Direct reassignment
            let d = (0..k).find(|&q| {
                if q == c { return false; }
                if in_colors_at_gid.contains(&q) { return false; }
                if out_colors_at_src.contains(&q) { return false; }
                if let Some(&pp) = out_info_at_gid.get(&q) {
                    if pp < consumer_pos { return false; }
                }
                true
            });

            if let Some(d) = d {
                edges[in_eidx].color = Some(d);
                resolved = true;
            } else {
                // Kempe chain fallback
                for q in 0..k {
                    if q == c { continue; }
                    if in_colors_at_gid.contains(&q) { continue; }
                    if let Some(&pp) = out_info_at_gid.get(&q) {
                        if pp < consumer_pos { continue; }
                    }
                    for (i, col) in snapshot.iter().enumerate() {
                        edges[i].color = *col;
                    }
                    kempe_chain_swap(edges, in_eidx, c, q);
                    if !has_temporal_conflict(edges, k, n_groups, ch_producer, ch_consumer, node_to_pos) {
                        resolved = true;
                        break;
                    }
                }
            }
        }

        if !resolved {
            for (i, col) in snapshot.iter().enumerate() {
                edges[i].color = *col;
            }
            panic!(
                "Cannot resolve temporal conflict at group {} port {} \
                 (no safe alternative port among 0..{})",
                gid, c, k
            );
        }
    }

    panic!("temporal conflict resolution did not converge");
}

fn has_temporal_conflict(
    edges: &[Edge],
    k: u32,
    n_groups: usize,
    ch_producer: &HashMap<ChannelID, usize>,
    ch_consumer: &HashMap<ChannelID, usize>,
    node_to_pos: &HashMap<usize, usize>,
) -> bool {
    for gid in 0..n_groups {
        let mut in_port: HashMap<u32, usize> = HashMap::new();
        let mut out_port: HashMap<u32, usize> = HashMap::new();

        for e in edges.iter() {
            if e.ch.is_none() { continue; }
            let port = e.color.unwrap();
            let ch = e.ch.as_ref().unwrap();

            if e.v == gid && e.u != gid {
                if let Some(&cid) = ch_consumer.get(ch) {
                    in_port.insert(port, node_to_pos[&cid]);
                }
            }
            if e.u == gid && e.v != gid {
                if let Some(&pid) = ch_producer.get(ch) {
                    out_port.insert(port, node_to_pos[&pid]);
                }
            }
        }

        for (&port, &consumer_pos) in &in_port {
            if let Some(&producer_pos) = out_port.get(&port) {
                if producer_pos < consumer_pos {
                    return true;
                }
            }
        }
    }
    false
}

/// Swap colors `c` and `d` along the alternating Kempe chain starting at
/// `start_eidx` (which currently has color `c` and will become `d`).
fn kempe_chain_swap(edges: &mut Vec<Edge>, start_eidx: usize, c: u32, d: u32) {
    assert_eq!(edges[start_eidx].color, Some(c));
    edges[start_eidx].color = Some(d);

    let mut prev = start_eidx;
    let mut vertex = edges[start_eidx].v;
    let mut looking_for = d;
    let mut replace_with = c;
    let mut on_consumer_side = true;

    loop {
        // Include dummy edges in the chain to maintain the full bipartite
        // coloring invariant; skipping them can leave two real edges at the
        // same vertex with the same color.
        let next = edges.iter().enumerate().find(|(i, e)| {
            if *i == prev { return false; }
            if on_consumer_side {
                e.v == vertex && e.color == Some(looking_for)
            } else {
                e.u == vertex && e.color == Some(looking_for)
            }
        }).map(|(i, _)| i);

        let Some(next_eidx) = next else { break; };

        edges[next_eidx].color = Some(replace_with);

        prev = next_eidx;
        vertex = if on_consumer_side {
            edges[next_eidx].u
        } else {
            edges[next_eidx].v
        };
        on_consumer_side = !on_consumer_side;
        std::mem::swap(&mut looking_for, &mut replace_with);
    }
}

/// Left-edge liveness check: within each group, no two distinct channels
/// sharing a port number may have overlapping liveness intervals -- i.e. no
/// two unrelated values may ever be driven onto the same physical port at
/// overlapping times.
///
/// A channel's interval is [start, end] in terms of its group's stage
/// order (`stage_order`, NOT raw node_ids -- see `canonical_stage_order`):
///   - If the consumer is a different node in the same group, the interval
///     is [producer_pos, consumer_pos] (freed exactly when consumed,
///     reusable from then on) -- or, for a backedge (producer_pos >=
///     consumer_pos, a genuine cross-activation wraparound), the pair
///     [0, consumer_pos] and [producer_pos, last].
///   - Otherwise (no consumer, or consumer outside this group) the value is
///     "forwarded all the way to the output": [producer_pos, last].
///
/// This runs unconditionally (not just under `debug_assertions`) as part of
/// the normal pass, so a future regression is caught immediately rather
/// than silently miscompiled.
fn validate_port_intervals(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    stage_order: &[Vec<usize>],
    ch_to_port: &HashMap<ChannelID, u32>,
    ch_consumer: &HashMap<ChannelID, usize>,
    node_to_group: &HashMap<usize, usize>,
    node_to_pos: &HashMap<usize, usize>,
) {
    for (gid, order) in stage_order.iter().enumerate() {
        if order.is_empty() { continue; }
        let last = order.len() - 1;
        let gname = &groups[gid].0;

        let mut intervals: Vec<(u32, usize, usize, ChannelID)> = Vec::new();
        for &nid in order {
            let ppos = node_to_pos[&nid];
            for ch in nodes[nid].get_outputs() {
                let Some(&port) = ch_to_port.get(&ch) else { continue; };
                match ch_consumer.get(&ch) {
                    Some(&cidx) if node_to_group.get(&cidx) == Some(&gid) => {
                        let cpos = node_to_pos[&cidx];
                        if ppos < cpos {
                            intervals.push((port, ppos, cpos, ch));
                        } else {
                            // Backedge: wraps from this cycle's tail to the next cycle's head.
                            intervals.push((port, 0, cpos, ch.clone()));
                            intervals.push((port, ppos, last, ch));
                        }
                    }
                    _ => intervals.push((port, ppos, last, ch)),
                }
            }
        }

        let mut by_port: HashMap<u32, Vec<(usize, usize, ChannelID)>> = HashMap::new();
        for (port, s, e, ch) in intervals {
            by_port.entry(port).or_default().push((s, e, ch));
        }

        for (port, ivs) in by_port {
            for i in 0..ivs.len() {
                for j in (i + 1)..ivs.len() {
                    let (s0, e0, ref ch0) = ivs[i];
                    let (s1, e1, ref ch1) = ivs[j];
                    if ch0 == ch1 { continue; }
                    if s0 < e1 && s1 < e0 {
                        panic!(
                            "port_assignment: group {} ({}) port {} has overlapping channels \
                             {:?} [{}..{}] and {:?} [{}..{}] -- two unrelated values would be \
                             driven onto the same physical port at overlapping times",
                            gid, gname, port, ch0, s0, e0, ch1, s1, e1,
                        );
                    }
                }
            }
        }
    }
}

pub fn assign_ports(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    usable_ports: u32, // e.g. 4
) -> PortAssignment {
    assert!(usable_ports > 0, "usable_ports must be > 0");
    let k = usable_ports;

    // node -> group id
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }

    // Each group's node_ids reordered to match its actual fixed hardware
    // pipeline stage sequence (see `canonical_stage_order`) -- every
    // position-sensitive computation below uses THIS order, never the raw
    // `node_ids` insertion order.
    let stage_order: Vec<Vec<usize>> = groups.iter()
        .map(|(_, node_ids, nts)| canonical_stage_order(nodes, node_ids, nts))
        .collect();

    // node -> position in its group's stage order (defines "forward" vs "backedge")
    let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
    for order in &stage_order {
        for (pos, &nid) in order.iter().enumerate() {
            node_to_pos.insert(nid, pos);
        }
    }

    // Channel -> consumer (single-consumer enforced)
    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            if ch_consumer.insert(ch.clone(), i).is_some() {
                panic!(
                    "Channel {:?} has multiple consumers; expected single-consumer graph.",
                    ch
                );
            }
        }
    }

    // Channel -> producer (single-producer enforced)
    let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_outputs() {
            if ch_producer.insert(ch.clone(), i).is_some() {
                panic!(
                    "Channel {:?} has multiple producers; expected single-producer graph.",
                    ch
                );
            }
        }
    }

    // Build bipartite edges for group-port-consuming channels:
    // - cross-group edges
    // - same-group backedges (producer position >= consumer position)
    let mut edges: Vec<Edge> = Vec::new();

    for (pidx, n) in nodes.iter().enumerate() {
        for ch in n.get_outputs() {
            let Some(&cidx) = ch_consumer.get(&ch) else {
                continue; // sink output
            };

            let Some(&pgid) = node_to_group.get(&pidx) else { continue; };
            let Some(&cgid) = node_to_group.get(&cidx) else { continue; };

            if pgid != cgid {
                edges.push(Edge {
                    u: pgid,
                    v: cgid,
                    ch: Some(ch.clone()),
                    color: None,
                });
                continue;
            }

            // same group: backedge consumes group ports, forward edge is internal-only
            let ppos = *node_to_pos.get(&pidx).expect("missing producer pos");
            let cpos = *node_to_pos.get(&cidx).expect("missing consumer pos");
            if ppos >= cpos {
                edges.push(Edge {
                    u: pgid,
                    v: cgid,
                    ch: Some(ch.clone()),
                    color: None,
                });
            }
        }
    }

    // Degree cap check for group ports (both in/out) against k
    {
        let mut deg_out = vec![0usize; groups.len()];
        let mut deg_in = vec![0usize; groups.len()];
        for e in &edges {
            deg_out[e.u] += 1;
            deg_in[e.v] += 1;
        }
        for g in 0..groups.len() {
            assert!(
                deg_out[g] <= k as usize,
                "group {} out-degree {} exceeds usable_ports={}",
                g,
                deg_out[g],
                k
            );
            assert!(
                deg_in[g] <= k as usize,
                "group {} in-degree {} exceeds usable_ports={}",
                g,
                deg_in[g],
                k
            );
        }
    }

    // Edge-color group edges (bipartite coloring)
    edge_color_bipartite_k(groups.len(), k, &mut edges);

    // Post-process: fix temporal conflicts where an outgoing edge's
    // producer writes to a port before an incoming edge's consumer reads
    // from the same port (clobbering the external data on that lane).
    resolve_temporal_conflicts(
        &mut edges, k, nodes, groups,
        &ch_producer, &ch_consumer, &node_to_pos,
    );

    // Safety: verify no two outgoing real edges from the same group share a color
    if cfg!(debug_assertions) {
        let mut out_colors: Vec<HashMap<u32, ChannelID>> = vec![HashMap::new(); groups.len()];
        for e in edges.iter() {
            let Some(ch) = &e.ch else { continue };
            let color = e.color.expect("real edge not colored after port assignment");
            if let Some(prev) = out_colors[e.u].insert(color, ch.clone()) {
                panic!(
                    "port_assignment: group {} has two outgoing edges with color {}: {:?} and {:?}",
                    e.u, color, prev, ch
                );
            }
        }
    }

    // Emit mapping for group edges
    let mut ch_to_port: HashMap<ChannelID, u32> = HashMap::new();
    let mut ch_to_dst: HashMap<ChannelID, (usize, u32)> = HashMap::new();

    for e in &edges {
        let Some(ch) = &e.ch else { continue; }; // ignore dummy edges
        let port = e.color.expect("edge not colored");
        ch_to_port.insert(ch.clone(), port);
        ch_to_dst.insert(ch.clone(), (e.v, port));
    }

    // Internal forward edges: simulate sequential execution per group
    // to assign ports without liveness conflicts.
    //
    // A forward internal value on port X must survive from the producer
    // to the consumer. No intermediate node may read from or write to
    // port X (group-level I/O), otherwise the value is consumed or
    // overwritten. We pre-compute which ports each position "touches"
    // via group-level edges and forbid those for forward internal edges
    // that span across them.
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        // Shadow the raw insertion-order node_ids with this group's actual
        // hardware stage order for every position-sensitive computation
        // below (see `canonical_stage_order`).
        let node_ids = &stage_order[gid];

        // Pre-compute group-level I/O ports per position within the group.
        // These are ports committed by the bipartite coloring that cannot
        // be moved. A forward internal edge from pos P to pos C must not
        // use a port that any node at positions (P, C) exclusive touches.
        let mut group_level_ports: Vec<HashSet<u32>> = Vec::with_capacity(node_ids.len());
        for &nid in node_ids {
            let mut ports = HashSet::new();
            for ch in nodes[nid].get_outputs() {
                if let Some(&port) = ch_to_port.get(&ch) {
                    ports.insert(port);
                }
            }
            for ch in nodes[nid].get_inputs() {
                if let Some(&port) = ch_to_port.get(&ch) {
                    let prod_gid = ch_producer.get(&ch).and_then(|&p| node_to_group.get(&p).copied());
                    let is_cross = prod_gid.map_or(true, |pg| pg != gid);
                    let is_backedge = !is_cross && {
                        let ppos = node_to_pos[ch_producer.get(&ch).unwrap()];
                        let cpos = node_to_pos[&nid];
                        ppos >= cpos
                    };
                    if is_cross || is_backedge {
                        ports.insert(port);
                    }
                }
            }
            group_level_ports.push(ports);
        }

        // occupied: port -> channel currently in that FIFO slot
        let mut occupied: HashMap<u32, ChannelID> = HashMap::new();

        // Load group-level inputs (external + backedge) into their ports
        for &nid in node_ids {
            for ch in nodes[nid].get_inputs() {
                if let Some(&port) = ch_to_port.get(&ch) {
                    let prod_gid = ch_producer.get(&ch).and_then(|&p| node_to_group.get(&p).copied());
                    let is_cross = prod_gid.map_or(true, |pg| pg != gid);
                    let is_backedge = !is_cross && {
                        let ppos = node_to_pos[ch_producer.get(&ch).unwrap()];
                        let cpos = node_to_pos[&nid];
                        ppos >= cpos
                    };
                    if is_cross || is_backedge {
                        occupied.insert(port, ch);
                    }
                }
            }
        }

        // Simulate execution in group order
        for (cur_pos, &nid) in node_ids.iter().enumerate() {
            // Consume inputs: free those ports
            for ch in nodes[nid].get_inputs() {
                if let Some(&port) = ch_to_port.get(&ch) {
                    if occupied.get(&port) == Some(&ch) {
                        occupied.remove(&port);
                    }
                }
            }

            // Collect which ports this node already has assigned (group edges)
            let mut node_ports_used: HashSet<u32> = HashSet::new();
            for ch in nodes[nid].get_outputs() {
                if let Some(&port) = ch_to_port.get(&ch) {
                    node_ports_used.insert(port);
                }
            }

            for ch in nodes[nid].get_outputs() {
                if ch_to_port.contains_key(&ch) {
                    let port = ch_to_port[&ch];
                    occupied.insert(port, ch);
                    continue;
                }

                let Some(&cidx) = ch_consumer.get(&ch) else { continue; };
                let Some(&cgid) = node_to_group.get(&cidx) else { continue; };
                if cgid != gid { continue; }

                let ppos = cur_pos;
                let cpos = node_to_pos[&cidx];
                if ppos >= cpos { continue; }

                // Collect ports that intermediate nodes touch via group-level I/O
                let mut forbidden = HashSet::<u32>::new();
                for s in (ppos + 1)..cpos {
                    for &p in &group_level_ports[s] {
                        forbidden.insert(p);
                    }
                }

                let mut chosen = None;
                for port in 0..k {
                    if !occupied.contains_key(&port)
                        && !node_ports_used.contains(&port)
                        && !forbidden.contains(&port)
                    {
                        chosen = Some(port);
                        break;
                    }
                }
                let port = chosen.expect(
                    &format!("node {} in group {} exceeded usable ports during simulation", nid, gid)
                );

                ch_to_port.insert(ch.clone(), port);
                ch_to_dst.insert(ch.clone(), (gid, port));
                occupied.insert(port, ch);
                node_ports_used.insert(port);
            }
        }
    }

    validate_port_intervals(
        nodes, groups, &stage_order, &ch_to_port, &ch_consumer, &node_to_group, &node_to_pos,
    );

    PortAssignment { ch_to_port, ch_to_dst }
}
