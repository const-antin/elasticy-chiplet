use std::collections::HashMap;

use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;
use crate::hwsim::passes::packed_packing::node_to_nodetype;
use crate::hwsim::passes::codegen_config::internal_pmu_token_channels;

/// Reorders a group's `node_ids` to match its ACTUAL fixed physical
/// pipeline stage sequence, per `nts` (the group's canonical role-type
/// sequence, e.g. `[PMU, Meta, Meta, Meta, ElementWise]` for a
/// PMU_3META_COMPUTE tile). See `Reconfigurable_PMU_3META_COMPUTE.bsv`:
/// pmu1/mu1/mu2/mu3/cu1 are wired as a FIXED 5-stage pipeline
/// (`internal_fifos[0]->pmu1->[1]->mu1->[2]->mu2->[3]->mu3->[4]->cu1->[5]`),
/// regardless of the order nodes were inserted into the group during
/// packing.
///
/// Callers can supply nodes in graph order rather than hardware stage order.
/// This buckets `node_ids` by `NodeType` (preserving each bucket's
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
    /// Channel -> the producer's chosen output-port lane.
    /// - Cross-group / backedge out edge: the producer group's output port
    ///   (used to index `targets[out_port]` in codegen).
    /// - Internal forward edge: the producer node's output lane (equal to the
    ///   consumer's input lane, since the value never leaves the tile).
    pub ch_to_port: HashMap<ChannelID, u32>,

    /// Channel -> (consumer_group_id, the consumer's chosen input-port lane).
    /// - Cross-group / backedge in edge: the consumer group's input port
    ///   (the lane the consumer reads from, i.e. its `input_idx`).
    /// - Internal forward edge: `(same_gid, internal lane)`, equal to
    ///   `ch_to_port`.
    ///
    /// For a cross-group edge the output-port lane (`ch_to_port`) and the
    /// input-port lane (`ch_to_dst`.1) are chosen INDEPENDENTLY. The
    /// interconnect routes `targets[out_port] = GlobalPortID{ dst_sid, pid }`
    /// with an arbitrary destination `pid`, so a value need not leave the
    /// source on the same port number it arrives on at the destination.
    /// Port assignment is therefore a purely *local*, per-group problem --
    /// there is no global coupling between the two endpoints of an edge.
    pub ch_to_dst: HashMap<ChannelID, (usize, u32)>,
}

/// Test one candidate group with the same stage ordering and lane allocator as
/// codegen. Everything outside the candidate is a boundary, regardless of how
/// those other nodes are packed. Unlike assign_ports, infeasibility is normal
/// here: packing can try another host rather than catching a panic.
pub fn group_fits_ports(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
) -> bool {
    group_fits_ports_with_cuts(nodes, node_ids, types, usable_ports, &[])
}

/// Check a proposed boundary-buffer insertion without mutating the graph.
/// Cutting an internal edge makes two external lane lifetimes instead of one
/// internal lifetime. Multiple cuts are checked together, not independently.
pub fn group_fits_ports_with_cuts(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
    cuts: &[ChannelID],
) -> bool {
    CandidatePortChecker::new(nodes).fits_with_cuts(node_ids, types, usable_ports, cuts)
}

/// Candidate groups share an immutable graph. Build its channel incidence once;
/// only candidate membership and stage positions vary during packing search.
/// This retains the same lane requests and interval coloring as code generation.
pub(crate) struct CandidatePortChecker<'a> {
    nodes: &'a [Box<dyn Node>],
    node_to_group: HashMap<usize, usize>,
    producers: HashMap<ChannelID, usize>,
    consumers: HashMap<ChannelID, usize>,
}

impl<'a> CandidatePortChecker<'a> {
    pub(crate) fn new(nodes: &'a [Box<dyn Node>]) -> Self {
        let mut producers = HashMap::new();
        let mut consumers = HashMap::new();
        for (i, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() { producers.insert(ch, i); }
            for ch in node.get_inputs() { consumers.insert(ch, i); }
        }
        Self { nodes, producers, consumers,
               node_to_group: (0..nodes.len()).map(|i| (i, 1)).collect() }
    }

    pub(crate) fn fits(&mut self, node_ids: &[usize], types: &[NodeType], usable_ports: u32) -> bool {
        self.fits_with_cuts(node_ids, types, usable_ports, &[])
    }

    fn fits_with_cuts(&mut self, node_ids: &[usize], types: &[NodeType], usable_ports: u32,
                      cuts: &[ChannelID]) -> bool {
        let order = canonical_stage_order(self.nodes, node_ids, types);
        let mut node_to_pos = HashMap::new();
        for (pos, &nid) in order.iter().enumerate() {
            self.node_to_group.insert(nid, 0);
            node_to_pos.insert(nid, pos);
        }
        let mut reqs = lane_requests_for_group(self.nodes, 0, &order, &self.node_to_group,
            &node_to_pos, &self.producers, &self.consumers);
        // Restore membership before evaluating cuts/coloring, so a failed
        // candidate cannot affect the next one.
        for &nid in &order { self.node_to_group.insert(nid, 1); }
        for ch in cuts {
            if let Some(i) = reqs.iter().position(|r| r.ch == *ch && r.role == LaneRole::Internal) {
                let old = reqs.remove(i);
                reqs.push(LaneReq { ch: *ch, role: LaneRole::Out, start: old.start, end: order.len() + 1 });
                reqs.push(LaneReq { ch: *ch, role: LaneRole::In, start: 0, end: old.end });
            }
        }
        color_lane_requests(&reqs).iter().all(|&lane| lane < usable_ports)
    }
}

#[cfg(test)]
fn full_graph_port_reference(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
    cuts: &[ChannelID],
) -> bool {
    let order = canonical_stage_order(nodes, node_ids, types);
    let mut node_to_group: HashMap<usize, usize> = (0..nodes.len()).map(|i| (i, 1)).collect();
    let mut node_to_pos = HashMap::new();
    for (pos, &nid) in order.iter().enumerate() {
        node_to_group.insert(nid, 0);
        node_to_pos.insert(nid, pos);
    }
    let mut producers = HashMap::new();
    let mut consumers = HashMap::new();
    for (i, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() { producers.insert(ch, i); }
        for ch in node.get_inputs() { consumers.insert(ch, i); }
    }
    let mut reqs = lane_requests_for_group(nodes, 0, &order, &node_to_group,
        &node_to_pos, &producers, &consumers);
    for ch in cuts {
        if let Some(i) = reqs.iter().position(|r| r.ch == *ch && r.role == LaneRole::Internal) {
            let old = reqs.remove(i);
            reqs.push(LaneReq { ch: *ch, role: LaneRole::Out, start: old.start, end: order.len() + 1 });
            reqs.push(LaneReq { ch: *ch, role: LaneRole::In, start: 0, end: old.end });
        }
    }
    color_lane_requests(&reqs).iter().all(|&lane| lane < usable_ports)
}

/// What a lane is being used for within a single group.
#[derive(Clone, Copy, PartialEq)]
enum LaneRole {
    /// Value produced in this group that leaves it (cross-group out edge, or
    /// the outgoing half of a same-group backedge). Sets `ch_to_port`.
    Out,
    /// Value consumed in this group that entered it (cross-group in edge, or
    /// the incoming half of a same-group backedge). Sets `ch_to_dst`.
    In,
    /// Value produced and consumed inside this group on a single lane.
    /// Sets both `ch_to_port` and `ch_to_dst`.
    Internal,
}

/// A single lane-occupancy request within one group. The value occupies one
/// of the group's `k` FIFO lanes for the closed interval `[start, end]`
/// (measured in the group's canonical stage order). Two requests conflict iff
/// their intervals overlap (`s0 < e1 && s1 < e0`); touching endpoints do NOT
/// conflict, because a lane is freed exactly when its value is consumed and
/// may be reused from that stage on.
struct LaneReq {
    ch: ChannelID,
    role: LaneRole,
    start: usize,
    end: usize,
}

/// Build the lane-occupancy requests for a single group `gid`.
///
/// Positions are shifted into a coordinate system that separates the group's
/// static boundary *ports* from its internal pipeline stages: a real stage
/// position `p` in `0..n` maps to `p + 1`, leaving `entry = 0` strictly before
/// the first stage and `exit = n + 1` strictly after the last. Every cross-group
/// IN edge runs from `entry` to its consumer, and every OUT edge from its
/// producer to `exit`. Because all IN edges then share the `entry` point and all
/// OUT edges share the `exit` point, any two IN (resp. OUT) edges of a group
/// always overlap and are therefore forced onto DISTINCT input (resp. output)
/// ports. That is required: a group port routes to a single static destination
/// (`targets[out_port]`), so it can never be time-multiplexed between two edges
/// -- unlike an internal FIFO lane, which is freed the moment its value is
/// consumed and may be reused. Without this separation a producer sitting at the
/// group's last stage (in particular any singleton group, where `last == 0`)
/// would emit zero-length `[last, last]` OUT intervals that the strict overlap
/// test deems non-conflicting, silently collapsing a fan-out onto one port.
///
/// Each request is attributed to exactly the group where that lane physically
/// lives, so the requests of different groups are fully independent:
///   - internal forward edge (both endpoints in `gid`, producer before
///     consumer): one `Internal` request `[ppos, cpos]`, from the producer;
///   - same-group backedge (producer at/after consumer): an `Out` request
///     `[ppos, exit]` plus an `In` request `[entry, cpos]`, from the producer;
///   - cross-group out edge: one `Out` request `[ppos, exit]`, from the
///     producer;
///   - cross-group in edge: one `In` request `[entry, cpos]`, from the consumer.
/// (all positions in the shifted coordinate system described above.)
fn lane_requests_for_group(
    nodes: &[Box<dyn Node>],
    gid: usize,
    order: &[usize],
    node_to_group: &HashMap<usize, usize>,
    node_to_pos: &HashMap<usize, usize>,
    ch_producer: &HashMap<ChannelID, usize>,
    ch_consumer: &HashMap<ChannelID, usize>,
) -> Vec<LaneReq> {
    let mut reqs = Vec::new();
    let internal_tokens = internal_pmu_token_channels(nodes, order);
    if order.is_empty() {
        return reqs;
    }
    // Boundary points sit strictly outside the real stage range 1..=n.
    let n = order.len();
    let entry = 0usize;
    let exit = n + 1;

    for &nid in order {
        // Real stage position, shifted so entry (0) precedes every stage.
        let ppos = node_to_pos[&nid] + 1;

        // Outgoing edges: internal forward, backedge, or cross-group out.
        for ch in nodes[nid].get_outputs() {
            if internal_tokens.contains(&ch) { continue; }
            let Some(&cidx) = ch_consumer.get(&ch) else { continue; }; // sink output
            let Some(&cgid) = node_to_group.get(&cidx) else { continue; };
            if cgid == gid {
                let cpos = node_to_pos[&cidx] + 1;
                if ppos < cpos {
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Internal, start: ppos, end: cpos });
                } else {
                    // Backedge: wraps from this activation's tail to the next
                    // activation's head. Out half survives to the output port,
                    // in half is live from the input port until consumed.
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Out, start: ppos, end: exit });
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::In, start: entry, end: cpos });
                }
            } else {
                reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Out, start: ppos, end: exit });
            }
        }

        // Incoming edges: only CROSS-group ins are attributed here. Same-group
        // edges (internal/backedge) are already emitted from their producer's
        // output side above, so skip them to avoid double counting.
        for ch in nodes[nid].get_inputs() {
            if internal_tokens.contains(&ch) { continue; }
            let Some(&pidx) = ch_producer.get(&ch) else { continue; }; // external source
            if node_to_group.get(&pidx).copied() == Some(gid) {
                continue;
            }
            let cpos = node_to_pos[&nid] + 1;
            reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::In, start: entry, end: cpos });
        }
    }

    reqs
}

/// Left-edge interval-graph coloring: assign each request a lane in `0..`,
/// reusing a lane as soon as its previous occupant's interval has ended.
/// Interval graphs are perfect, so greedy left-edge uses exactly the maximum
/// simultaneous overlap -- the true minimum number of lanes. Returns the lane
/// chosen per request (parallel to `reqs`).
fn color_lane_requests(reqs: &[LaneReq]) -> Vec<u32> {
    // Process in order of interval start (stable sort, so equal-start requests
    // keep their build order -- assignment is deterministic).
    let mut idx: Vec<usize> = (0..reqs.len()).collect();
    idx.sort_by(|&a, &b| {
        reqs[a].start.cmp(&reqs[b].start).then(reqs[a].end.cmp(&reqs[b].end))
    });

    let mut lane_end: Vec<usize> = Vec::new(); // per-lane end of last interval
    let mut out = vec![0u32; reqs.len()];

    for &i in &idx {
        let start = reqs[i].start;
        let end = reqs[i].end;
        // Lowest-numbered lane whose previous occupant is gone by `start`.
        let lane = (0..lane_end.len()).find(|&l| lane_end[l] <= start).unwrap_or_else(|| {
            lane_end.push(0);
            lane_end.len() - 1
        });
        lane_end[lane] = end;
        out[i] = lane as u32;
    }

    out
}

/// Verify the emitted assignment: within each group, no two distinct channels
/// sharing a lane may have overlapping liveness intervals -- i.e. no two
/// unrelated values are ever driven onto the same physical lane at overlapping
/// times. Runs unconditionally as part of the pass so a future regression is
/// caught immediately rather than silently miscompiled. This checks the lanes
/// actually emitted into `ch_to_port` (out/internal side) and `ch_to_dst`
/// (in side), so it covers group inputs as well as outputs and internals.
fn validate_port_intervals(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    stage_order: &[Vec<usize>],
    ch_to_port: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
    ch_consumer: &HashMap<ChannelID, usize>,
    ch_producer: &HashMap<ChannelID, usize>,
    node_to_group: &HashMap<usize, usize>,
    node_to_pos: &HashMap<usize, usize>,
) {
    for (gid, order) in stage_order.iter().enumerate() {
        let gname = &groups[gid].0;
        let reqs = lane_requests_for_group(
            nodes, gid, order, node_to_group, node_to_pos, ch_producer, ch_consumer,
        );

        // (lane, start, end, ch), using the lane actually emitted for each role.
        let mut placed: Vec<(u32, usize, usize, ChannelID)> = Vec::with_capacity(reqs.len());
        for req in &reqs {
            let lane = match req.role {
                LaneRole::Out | LaneRole::Internal => *ch_to_port.get(&req.ch)
                    .expect("out/internal edge missing ch_to_port after assignment"),
                LaneRole::In => ch_to_dst.get(&req.ch)
                    .expect("in edge missing ch_to_dst after assignment").1,
            };
            placed.push((lane, req.start, req.end, req.ch.clone()));
        }

        for i in 0..placed.len() {
            for j in (i + 1)..placed.len() {
                let (l0, s0, e0, ref ch0) = placed[i];
                let (l1, s1, e1, ref ch1) = placed[j];
                if l0 != l1 { continue; }
                // The two halves of a backedge are the same channel and never
                // overlap; skip so they may legitimately share a lane.
                if ch0 == ch1 { continue; }
                if s0 < e1 && s1 < e0 {
                    panic!(
                        "port_assignment: group {} ({}) lane {} has overlapping channels \
                         {:?} [{}..{}] and {:?} [{}..{}] -- two unrelated values would be \
                         driven onto the same physical lane at overlapping times",
                        gid, gname, l0, ch0, s0, e0, ch1, s1, e1,
                    );
                }
            }
        }
    }
}

/// Assign a FIFO-lane / port number to every channel that occupies a lane in
/// some group.
///
/// The assignment is done INDEPENDENTLY per group by interval-graph coloring
/// of each group's lane-occupancy intervals. A cross-group edge's output-port
/// lane (at the producer) and input-port lane (at the consumer) are chosen by
/// the two groups separately and need not match -- the interconnect routes an
/// arbitrary `targets[out_port] -> GlobalPortID{ dst_sid, pid }`, so there is
/// no global coupling between the endpoints of an edge. This is strictly more
/// permissive than a shared-port scheme: any packing that admitted a shared
/// assignment still succeeds, and some that did not now do.
///
/// A group is infeasible only when its true maximum lane pressure exceeds
/// `usable_ports` (max simultaneously-live values > k). Such a group triggers
/// a panic identifying the group. Packing checks candidates before reaching
/// this whole-graph validation.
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

    // Degree cap check for group ports (both in/out) against k. This gives a
    // clearer error than the coloring running out of lanes.
    {
        let mut deg_out = vec![0usize; groups.len()];
        let mut deg_in = vec![0usize; groups.len()];
        let internal_tokens: std::collections::HashSet<_> = groups.iter()
            .flat_map(|(_, ids, _)| internal_pmu_token_channels(nodes, ids))
            .collect();
        for (pidx, n) in nodes.iter().enumerate() {
            let Some(&pgid) = node_to_group.get(&pidx) else { continue; };
            for ch in n.get_outputs() {
                if internal_tokens.contains(&ch) { continue; }
                let Some(&cidx) = ch_consumer.get(&ch) else { continue; };
                let Some(&cgid) = node_to_group.get(&cidx) else { continue; };
                if pgid != cgid {
                    deg_out[pgid] += 1;
                    deg_in[cgid] += 1;
                } else {
                    let ppos = node_to_pos[&pidx];
                    let cpos = node_to_pos[&cidx];
                    if ppos >= cpos {
                        deg_out[pgid] += 1;
                        deg_in[cgid] += 1;
                    }
                }
            }
        }
        // Name the offending nodes, not just the group index. Without this the
        // message gives a PACKER group index, which is easy to mistake for a
        // placement colour and sends you editing the wrong thing.
        if std::env::var("HWSIM_PORT_DIAG").is_ok() {
            for g in 0..groups.len() {
                if deg_out[g] > k as usize || deg_in[g] > k as usize {
                    eprintln!("[port-diag] group {g} in={} out={} nodes:", deg_in[g], deg_out[g]);
                    for (pidx, n) in nodes.iter().enumerate() {
                        if node_to_group.get(&pidx) == Some(&g) {
                            eprintln!("[port-diag]    node {pidx} {:?}", n);
                        }
                    }
                }
            }
        }
        for g in 0..groups.len() {
            assert!(
                deg_out[g] <= k as usize,
                "group {} out-degree {} exceeds usable_ports={}",
                g, deg_out[g], k
            );
            assert!(
                deg_in[g] <= k as usize,
                "group {} in-degree {} exceeds usable_ports={}",
                g, deg_in[g], k
            );
        }
    }

    // Independent, per-group lane assignment.
    let mut ch_to_port: HashMap<ChannelID, u32> = HashMap::new();
    let mut ch_to_dst: HashMap<ChannelID, (usize, u32)> = HashMap::new();

    for gid in 0..groups.len() {
        let order = &stage_order[gid];
        let reqs = lane_requests_for_group(
            nodes, gid, order, &node_to_group, &node_to_pos, &ch_producer, &ch_consumer,
        );
        let lanes = color_lane_requests(&reqs);

        for (req, &lane) in reqs.iter().zip(lanes.iter()) {
            assert!(
                lane < k,
                "group {} exceeded usable_ports={} during lane assignment \
                 (needs at least {} simultaneously-live lanes)",
                gid, k, lane + 1,
            );
            match req.role {
                LaneRole::Out => {
                    ch_to_port.insert(req.ch.clone(), lane);
                }
                LaneRole::In => {
                    ch_to_dst.insert(req.ch.clone(), (gid, lane));
                }
                LaneRole::Internal => {
                    ch_to_port.insert(req.ch.clone(), lane);
                    ch_to_dst.insert(req.ch.clone(), (gid, lane));
                }
            }
        }
    }

    validate_port_intervals(
        nodes, groups, &stage_order, &ch_to_port, &ch_to_dst,
        &ch_consumer, &ch_producer, &node_to_group, &node_to_pos,
    );

    PortAssignment { ch_to_port, ch_to_dst }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::graph::{nodes, tile::SymTileDim};

    /// A singleton group whose only node fans out to two consumers in two
    /// different groups must give those two out edges DISTINCT output ports.
    /// The producer is the sole node (last stage == pos 0), so both out edges
    /// have the zero-length liveness interval [0,0]; the interval coloring must
    /// still separate them, because `targets[out_port]` is a single static
    /// destination and cannot route one output port to two groups.
    #[test]
    fn fanout_from_singleton_group_gets_distinct_output_ports() {
        let src = dam::channel::ChannelID::new();
        let ch_a = dam::channel::ChannelID::new();
        let ch_b = dam::channel::ChannelID::new();
        let out_a = dam::channel::ChannelID::new();
        let out_b = dam::channel::ChannelID::new();

        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        // Node 0: producer with two outputs (fan-out) -> Meta
        let producer = nodes::Rotate::new_with_tile_size(src, vec![ch_a, ch_b], None, tile.clone());
        // Node 1 / 2: the two consumers, each in its own group -> PMU
        let cons_a = nodes::Bufferize::new_with_tile_size(ch_a, out_a, 0, tile.clone());
        let cons_b = nodes::Bufferize::new_with_tile_size(ch_b, out_b, 0, tile.clone());

        let nodes_vec: Vec<Box<dyn Node>> = vec![
            Box::new(producer),
            Box::new(cons_a),
            Box::new(cons_b),
        ];

        let groups = vec![
            ("PROD".to_string(), vec![0], vec![NodeType::Meta]),
            ("CONS_A".to_string(), vec![1], vec![NodeType::PMU]),
            ("CONS_B".to_string(), vec![2], vec![NodeType::PMU]),
        ];

        let pa = assign_ports(&nodes_vec, &groups, 4);

        let pa_port = pa.ch_to_port.get(&ch_a).copied();
        let pb_port = pa.ch_to_port.get(&ch_b).copied();
        assert!(
            pa_port.is_some() && pb_port.is_some(),
            "both fan-out edges must be assigned an output port",
        );
        assert_ne!(
            pa_port, pb_port,
            "fan-out edges from a singleton group must get DISTINCT output ports \
             (got {:?} and {:?}); targets[out_port] holds a single static destination",
            pa_port, pb_port,
        );
    }
    #[test]
    fn cached_candidate_ports_match_full_graph_checks_and_reset_membership() {
        use rand::{Rng, SeedableRng, seq::SliceRandom};
        let mut rng = rand::rngs::StdRng::seed_from_u64(17);
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        for _ in 0..8 {
            let inputs: Vec<_> = (0..12).map(|_| ChannelID::new()).collect();
            let mut outputs = vec![Vec::new(); 12];
            for &input in &inputs {
                let producer = rng.gen_range(0..14);
                if producer < 12 { outputs[producer].push(input); }
            }
            // Include unused sink outputs as well as external inputs, cycles,
            // fanouts, and forward/internal edges in arbitrary stage orders.
            for output in &mut outputs { output.push(ChannelID::new()); }
            let graph: Vec<Box<dyn Node>> = inputs.iter().enumerate().map(|(i, &input)|
                Box::new(nodes::Rotate::new_with_tile_size(input, outputs[i].clone(), None, tile.clone()))
                    as Box<dyn Node>).collect();
            let mut checker = CandidatePortChecker::new(&graph);
            for _ in 0..128 {
                let mut ids: Vec<_> = (0..12).collect();
                ids.shuffle(&mut rng);
                ids.truncate(rng.gen_range(0..=6));
                let types = vec![NodeType::Meta; ids.len()];
                let cuts = vec![inputs[rng.gen_range(0..12)], inputs[rng.gen_range(0..12)]];
                for ports in 0..=5 {
                    for cut in [&[][..], &cuts[..]] {
                        assert_eq!(checker.fits_with_cuts(&ids, &types, ports, cut),
                            full_graph_port_reference(&graph, &ids, &types, ports, cut),
                            "candidate={ids:?}, ports={ports}, cuts={cut:?}");
                    }
                }
                assert!(checker.node_to_group.values().all(|&group| group == 1));
            }
        }
    }

    #[test]
    #[ignore = "packing port-check microbenchmark"]
    fn benchmark_cached_candidate_port_checks() {
        let channels: Vec<_> = (0..=5000).map(|_| ChannelID::new()).collect();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let graph: Vec<Box<dyn Node>> = (0..5000).map(|i|
            Box::new(nodes::Rotate::new_with_tile_size(channels[i], vec![channels[i+1]], None, tile.clone()))
                as Box<dyn Node>).collect();
        let candidates: Vec<_> = (0..256).map(|i| {
            let start = (i * 19) % 4996;
            (start..start+4).collect::<Vec<_>>()
        }).collect();
        let types = vec![NodeType::Meta; 4];
        let start = std::time::Instant::now();
        let expected: Vec<_> = candidates.iter().map(|ids|
            full_graph_port_reference(&graph, ids, &types, 4, &[])).collect();
        let full_seconds = start.elapsed().as_secs_f64();
        let start = std::time::Instant::now();
        let mut checker = CandidatePortChecker::new(&graph);
        let actual: Vec<_> = candidates.iter().map(|ids| checker.fits(ids, &types, 4)).collect();
        let cached_seconds = start.elapsed().as_secs_f64();
        assert_eq!(actual, expected);
        println!("PORT_CHECK_BENCH nodes=5000 candidates=256 full_seconds={full_seconds:.6} cached_seconds={cached_seconds:.6}");
    }

}
