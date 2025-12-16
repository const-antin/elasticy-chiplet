use std::collections::{HashMap, HashSet, VecDeque};

use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;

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

    // node -> position in its group's node_ids (defines "forward" vs "backedge")
    let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
    for (_gid, (_, node_ids, _)) in groups.iter().enumerate() {
        for (pos, &nid) in node_ids.iter().enumerate() {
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

            let pgid = *node_to_group.get(&pidx).expect("producer not in any group");
            let cgid = *node_to_group.get(&cidx).expect("consumer not in any group");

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

    // Edge-color group edges
    edge_color_bipartite_k(groups.len(), k, &mut edges);

    // Emit mapping for group edges
    let mut ch_to_port: HashMap<ChannelID, u32> = HashMap::new();
    let mut ch_to_dst: HashMap<ChannelID, (usize, u32)> = HashMap::new();

    for e in &edges {
        let Some(ch) = &e.ch else { continue; }; // ignore dummy edges
        let port = e.color.expect("edge not colored");
        ch_to_port.insert(ch.clone(), port);
        ch_to_dst.insert(ch.clone(), (e.v, port));
    }

    // Internal forward edges: assign per-producer-node output ports (0..k-1),
    // distinct per node among *all* its outgoing channels (including those already colored as group edges).
    let mut node_used_out: HashMap<usize, HashSet<u32>> = HashMap::new();

    // Seed with ports already used by that producer node (group edges)
    for (ch, &port) in &ch_to_port {
        let &pidx = ch_producer.get(ch).expect("colored channel missing producer");
        node_used_out.entry(pidx).or_default().insert(port);
    }

    // Now allocate ports for same-group forward edges (ppos < cpos)
    for (pidx, n) in nodes.iter().enumerate() {
        for ch in n.get_outputs() {
            let Some(&cidx) = ch_consumer.get(&ch) else { continue; };

            let pgid = *node_to_group.get(&pidx).expect("producer not in any group");
            let cgid = *node_to_group.get(&cidx).expect("consumer not in any group");
            if pgid != cgid {
                continue; // already handled as group edge
            }

            let ppos = *node_to_pos.get(&pidx).expect("missing producer pos");
            let cpos = *node_to_pos.get(&cidx).expect("missing consumer pos");
            if ppos >= cpos {
                continue; // backedge, already handled as group edge
            }

            if ch_to_port.contains_key(&ch) {
                continue;
            }

            let used = node_used_out.entry(pidx).or_default();
            let mut chosen = None;
            for port in 0..k {
                if !used.contains(&port) {
                    chosen = Some(port);
                    used.insert(port);
                    break;
                }
            }
            let port = chosen.expect("node exceeded usable output ports; violates constraints");

            ch_to_port.insert(ch.clone(), port);
            ch_to_dst.insert(ch.clone(), (pgid, port));
        }
    }

    PortAssignment { ch_to_port, ch_to_dst }
}
