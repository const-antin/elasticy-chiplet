// packed_packing.rs
//
// Keep-file: templates, packing, scoring, CSV IO, rescore+display.
// Public interfaces preserved.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::{hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}, passes::port_assignment}, simple_step_perf_parser::{NodeVec, PackedGroups}};

pub const MAX_PORTS: u32 = 4;

// ============================================================================
// TEMPLATE GENERATION
// ============================================================================

#[derive(Clone, Debug)]
pub struct GroupTemplate {
    pub name: String,
    pub types: Vec<NodeType>,
    pub connections: Vec<(isize, isize, isize)>,
}

/// The fixed set of reconfigurable groups the hardware supports.
///
/// Mirrors the templates in `Reconfigurable_Any.bsv` and is the single source of
/// truth for packing. Edge capacities use the legacy value `4`. Together these
/// start with IO / PMU / Matmul / ElementWise and absorb Meta, so they cover
/// every `NodeType`.
pub fn hardware_groups() -> Vec<GroupTemplate> {
    let cap: isize = 4;
    vec![
        GroupTemplate {
            name: "IO_3META".to_string(),
            types: vec![NodeType::IO, NodeType::Meta, NodeType::Meta, NodeType::Meta],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap), (3, 4, cap)],
        },
        GroupTemplate {
            name: "PMU_3META_COMPUTE".to_string(),
            types: vec![
                NodeType::PMU,
                NodeType::Meta,
                NodeType::Meta,
                NodeType::Meta,
                NodeType::ElementWise,
            ],
            connections: vec![
                (-1, 0, cap),
                (0, 1, cap),
                (1, 2, cap),
                (2, 3, cap),
                (3, 4, cap),
                (4, 5, cap),
            ],
        },
        GroupTemplate {
            name: "MATMUL_0PRE_0POST".to_string(),
            types: vec![NodeType::Matmul, NodeType::ElementWise],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap)],
        },
        GroupTemplate {
            name: "COMPUTE_DIRECT".to_string(),
            types: vec![
                NodeType::ElementWise, NodeType::ElementWise, 
                NodeType::Meta],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap)],
        },
    ]
}

// ============================================================================
// PORT FOOTPRINT (ONLY HARD CONSTRAINT)
// ============================================================================

#[derive(Default, Clone, Copy)]
struct PortFootprint {
    in_ports: usize,
    out_ports: usize,
}

pub struct GraphPackingCtx<'a> {
    pub graph: &'a Vec<Box<dyn Node>>,
    pub node_types: Vec<NodeType>,
    pub channel_producers: HashMap<ChannelID, usize>,
    pub channel_consumers: HashMap<ChannelID, usize>,
}

pub fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone()
}

pub fn build_packing_ctx<'a>(graph: &'a Vec<Box<dyn Node>>) -> GraphPackingCtx<'a> {
    let node_types: Vec<NodeType> = graph.iter().map(node_to_nodetype).collect();

    let mut channel_producers: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumers: HashMap<ChannelID, usize> = HashMap::new();

    for (i, node) in graph.iter().enumerate() {
        for &output in node.get_outputs().iter() {
            if channel_producers.insert(output, i).is_some() {
                panic!("Channel {:?} has multiple producers", output);
            }
        }
        for &input in node.get_inputs().iter() {
            if channel_consumers.insert(input, i).is_some() {
                panic!("Channel {:?} has multiple consumers", input);
            }
        }
    }

    GraphPackingCtx { graph, node_types, channel_producers, channel_consumers }
}

fn footprint_for_pack(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize]) -> PortFootprint {
    let mut in_edges = HashSet::<ChannelID>::new();
    let mut out_edges = HashSet::<ChannelID>::new();

    let mut idx_to_pos = HashMap::<usize, usize>::new();
    for (pos, &nid) in pack_nodes_in_order.iter().enumerate() {
        idx_to_pos.insert(nid, pos);
    }

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_outputs() {
            if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
                if let Some(&cpos) = idx_to_pos.get(&cidx) {
                    let ppos = idx_to_pos[&nid];
                    if ppos >= cpos {
                        out_edges.insert(ch);
                    }
                } else {
                    out_edges.insert(ch);
                }
            } else {
                out_edges.insert(ch);
            }
        }
    }

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            if let Some(&pidx) = ctx.channel_producers.get(&ch) {
                if let Some(&ppos) = idx_to_pos.get(&pidx) {
                    let cpos = idx_to_pos[&nid];
                    if ppos >= cpos {
                        in_edges.insert(ch);
                    }
                } else {
                    in_edges.insert(ch);
                }
            } else {
                in_edges.insert(ch);
            }
        }
    }

    PortFootprint { in_ports: in_edges.len(), out_ports: out_edges.len() }
}

/// Compute the maximum number of FIFO slots occupied at any point during
/// sequential execution of the group's nodes. Meta nodes execute in order
/// and can reuse ports after a value is consumed, so the constraint is
/// max liveness, not total unique channels.
fn max_liveness_for_pack(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize]) -> usize {
    let pos_of: HashMap<usize, usize> = pack_nodes_in_order
        .iter()
        .enumerate()
        .map(|(pos, &nid)| (nid, pos))
        .collect();

    // Initially live: channels whose producers are outside the group or
    // are back-edges (producer position >= consumer position).
    let mut live = HashSet::<ChannelID>::new();
    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            let is_forward_internal = ctx.channel_producers.get(&ch).map_or(false, |&pidx| {
                match (pos_of.get(&pidx), pos_of.get(&nid)) {
                    (Some(&ppos), Some(&cpos)) => ppos < cpos,
                    _ => false,
                }
            });
            if !is_forward_internal {
                live.insert(ch);
            }
        }
    }

    let mut max_live = live.len();

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            live.remove(&ch);
        }
        for ch in ctx.graph[nid].get_outputs() {
            live.insert(ch);
        }
        max_live = max_live.max(live.len());
    }

    max_live
}

/// The one hard feasibility rule for a group, matching what
/// [`port_assignment::assign_ports`] actually requires.
///
/// `assign_ports` colors each group's lane-occupancy intervals INDEPENDENTLY,
/// and a cross-group edge's producer-side and consumer-side lanes need not
/// match, so there is no shared-port coupling between edge endpoints. Its own
/// docs state the criterion exactly: "A group is infeasible only when its true
/// maximum lane pressure exceeds `usable_ports` (max simultaneously-live
/// values > k)."
///
/// [`footprint_for_pack`] counts *total distinct* external and back-edge
/// channels instead, which is the superseded shared-port model. Being a total
/// rather than a simultaneity count, it rejects groups `assign_ports` would
/// happily color -- so it is deliberately NOT consulted here. It survives only
/// as the `delta_ports` ranking heuristic in `build_group_for_anchor`, where a
/// wrong answer costs preference order, not correctness.
fn pack_ports_ok(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize], max_ports: usize) -> bool {
    max_liveness_for_pack(ctx, pack_nodes_in_order) <= max_ports
}

// ============================================================================
// SCORING (unchanged from your pasted version)
// ============================================================================

#[derive(Debug, Clone)]
pub struct PackingMetrics {
    pub total_nodes: usize,
    pub packed_nodes: usize,
    pub num_groups: usize,
    pub groups_by_template: HashMap<String, usize>,
    pub utilization_by_template: HashMap<String, f64>,
    pub node_type_counts: HashMap<NodeType, usize>,
    pub packed_node_type_counts: HashMap<NodeType, usize>,
    pub node_type_utilization: HashMap<NodeType, f64>,
}


fn slot_weight(nt: NodeType) -> f64 {
    match nt {
        NodeType::Matmul => 25.0,
        NodeType::PMU => 10.0,
        NodeType::IO => 5.0,
        NodeType::ElementWise => 2.0,
        NodeType::Meta => 1.0,
    }
}

fn slot_weight_i(nt: NodeType) -> i32 {
    match nt {
        NodeType::Matmul => 25,
        NodeType::PMU => 10,
        NodeType::IO => 5,
        NodeType::ElementWise => 2,
        NodeType::Meta => 1,
    }
}

fn topo_anchor_order(ctx: &GraphPackingCtx) -> Vec<usize> {
    use std::cmp::Reverse;
    use std::collections::BinaryHeap;

    let n = ctx.graph.len();
    let mut adj: Vec<Vec<usize>> = vec![Vec::new(); n];
    let mut indeg: Vec<usize> = vec![0; n];

    // Build edges producer -> consumer from channels.
    // Ignore self-edges (they create artificial cycles, e.g. token loops).
    for (ch, &p) in &ctx.channel_producers {
        if let Some(&c) = ctx.channel_consumers.get(ch) {
            if p == c { continue; }
            adj[p].push(c);
            indeg[c] += 1;
        }
    }

    // Kahn’s algorithm, but among ready nodes pick highest-weight first, then lowest index.
    let mut heap: BinaryHeap<(i32, Reverse<usize>)> = BinaryHeap::new();
    for i in 0..n {
        if indeg[i] == 0 {
            heap.push((slot_weight_i(ctx.node_types[i]), Reverse(i)));
        }
    }

    let mut order: Vec<usize> = Vec::with_capacity(n);
    let mut seen = vec![false; n];

    while let Some((_w, Reverse(u))) = heap.pop() {
        if seen[u] { continue; }
        seen[u] = true;
        order.push(u);

        for &v in &adj[u] {
            indeg[v] = indeg[v].saturating_sub(1);
            if indeg[v] == 0 {
                heap.push((slot_weight_i(ctx.node_types[v]), Reverse(v)));
            }
        }
    }

    // If any nodes remain (cycle(s) besides self-edges), append deterministically.
    if order.len() < n {
        for i in 0..n {
            if !seen[i] {
                order.push(i);
            }
        }
    }

    order
}

fn has_edge(ctx: &GraphPackingCtx, from: usize, to: usize) -> bool {
    for ch in ctx.graph[from].get_outputs() {
        if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
            if cidx == to { return true; }
        }
    }
    false
}

fn neighbors(ctx: &GraphPackingCtx, nid: usize) -> Vec<usize> {
    let mut out = HashSet::new();
    for ch in ctx.graph[nid].get_outputs() {
        if let Some(&cidx) = ctx.channel_consumers.get(&ch) { out.insert(cidx); }
    }
    for ch in ctx.graph[nid].get_inputs() {
        if let Some(&pidx) = ctx.channel_producers.get(&ch) { out.insert(pidx); }
    }
    out.into_iter().collect()
}

fn find_pmu_in_loop_with_meta(ctx: &GraphPackingCtx, meta: usize, packed: &HashSet<usize>) -> Option<usize> {
    for n in neighbors(ctx, meta) {
        if packed.contains(&n) { continue; }
        if ctx.node_types[n] != NodeType::PMU { continue; }
        if has_edge(ctx, meta, n) && has_edge(ctx, n, meta) {
            return Some(n);
        }
    }
    None
}

// ============================================================================
// PACKING ALGORITHM (same core as your pasted version, but fixed)
// ============================================================================

#[derive(Clone)]
struct CandidateGroup {
    template: GroupTemplate,
    #[allow(dead_code)]
    slots: Vec<Option<usize>>,
    nodes_in_slot_order: Vec<usize>,
}

fn deps_ok(ctx: &GraphPackingCtx, node_idx: usize, packed: &HashSet<usize>, in_group: &HashSet<usize>) -> bool {
    ctx.graph[node_idx].get_inputs().iter().all(|ch| {
        match ctx.channel_producers.get(ch) {
            None => true,
            Some(&pidx) => packed.contains(&pidx) || in_group.contains(&pidx),
        }
    })
}

fn frontier_from_group(ctx: &GraphPackingCtx, in_group: &HashSet<usize>, packed: &HashSet<usize>) -> Vec<usize> {
    let mut cand = HashSet::new();
    for &nid in in_group {
        for ch in ctx.graph[nid].get_outputs() {
            if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
                if !packed.contains(&cidx) && !in_group.contains(&cidx) {
                    cand.insert(cidx);
                }
            }
        }
    }
    cand.into_iter().collect()
}

fn order_nodes_by_slots(slots: &[Option<usize>]) -> Vec<usize> {
    let mut out = Vec::new();
    for s in slots {
        if let Some(n) = s { out.push(*n); }
    }
    out
}

pub(crate) fn pick_min_len_template_starting(templates: &[GroupTemplate], want0: NodeType) -> Option<GroupTemplate> {
    templates.iter()
        .filter(|t| t.types.first().copied() == Some(want0))
        .min_by_key(|t| t.types.len())
        .cloned()
}

fn is_bufferize(ctx: &GraphPackingCtx, i: usize) -> bool {
    use crate::hwsim::graph::nodes;
    ctx.graph[i].as_any().downcast_ref::<nodes::Bufferize>().is_some()
}

fn build_group_for_anchor(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
    anchor: usize,
    packed: &HashSet<usize>,
    max_ports: usize,
) -> Option<CandidateGroup> {
    let anchor_ty = ctx.node_types[anchor];
    let mut best: Option<(f64, CandidateGroup)> = None;

    for tpl in templates.iter().filter(|t| t.types.first().copied() == Some(anchor_ty)) {
        let mut slots: Vec<Option<usize>> = vec![None; tpl.types.len()];
        slots[0] = Some(anchor);

        let mut in_group: HashSet<usize> = HashSet::new();
        in_group.insert(anchor);

        let anchor_context = ctx.graph[anchor].get_meta().context;

        for pos in 1..tpl.types.len() {
            let want = tpl.types[pos];

            let frontier = frontier_from_group(ctx, &in_group, packed);
            let mut cand: Vec<usize> = frontier.into_iter()
                .filter(|&n| ctx.node_types[n] == want)
                .filter(|&n| deps_ok(ctx, n, packed, &in_group))
                .filter(|&n| ctx.graph[n].get_meta().context == anchor_context)
                .collect();

            if cand.is_empty() { continue; }

            // cand.sort_by(|&a, &b| slot_weight(ctx.node_types[b]).partial_cmp(&slot_weight(ctx.node_types[a])).unwrap());
            cand.sort_by(|&a, &b| {
                // Prefer Bufferize first
                let ba = is_bufferize(ctx, a);
                let bb = is_bufferize(ctx, b);
                bb.cmp(&ba)
                    .then_with(|| {
                        slot_weight(ctx.node_types[b])
                            .partial_cmp(&slot_weight(ctx.node_types[a]))
                            .unwrap()
                    })
                    .then_with(|| a.cmp(&b)) // deterministic
            });
            cand.truncate(8);

            let current_nodes = order_nodes_by_slots(&slots);
            let fp0 = footprint_for_pack(ctx, &current_nodes);
            let base_ports = (fp0.in_ports + fp0.out_ports) as i32;

            let mut best_c: Option<(f64, usize)> = None;
            for &c in &cand {
                let mut trial_slots = slots.clone();
                trial_slots[pos] = Some(c);
                let trial_nodes = order_nodes_by_slots(&trial_slots);
                let fp1 = footprint_for_pack(ctx, &trial_nodes);
                if fp1.in_ports > max_ports || fp1.out_ports > max_ports { continue; }

                let delta_ports = (fp1.in_ports + fp1.out_ports) as i32 - base_ports;
                let gain = slot_weight(ctx.node_types[c]);
                let score = gain - 2.0 * (delta_ports as f64);

                if best_c.as_ref().map(|(s, _)| score > *s).unwrap_or(true) {
                    best_c = Some((score, c));
                }
            }

            if let Some((_s, chosen)) = best_c {
                slots[pos] = Some(chosen);
                in_group.insert(chosen);
            }
        }

        // Greedy Meta packing: keep expanding the group's own frontier (true
        // graph adjacency, recomputed as in_group grows) into remaining Meta
        // slots, rather than scanning the whole graph for any node whose deps
        // happen to be satisfied. A whole-graph scan will happily pick up a
        // structurally-unrelated Meta node with cheap port cost instead of
        // this group's actual downstream neighbor, which both breaks up the
        // real chain being built here AND consumes a node that some other,
        // truly adjacent anchor needed -- e.g. it would grab Flatten(184)
        // over the anchor's genuine consumer StepDeparallelize(189).
        for pos in 1..tpl.types.len() {
            if tpl.types[pos] == NodeType::Meta && slots[pos].is_none() {
                let current_nodes = order_nodes_by_slots(&slots);
                let fp0 = footprint_for_pack(ctx, &current_nodes);
                let base_ports = (fp0.in_ports + fp0.out_ports) as i32;

                let frontier = frontier_from_group(ctx, &in_group, packed);
                let mut best_meta: Option<(f64, usize)> = None;
                for meta_candidate in frontier {
                    if ctx.node_types[meta_candidate] != NodeType::Meta { continue; }
                    if !deps_ok(ctx, meta_candidate, packed, &in_group) { continue; }
                    if ctx.graph[meta_candidate].get_meta().context != anchor_context { continue; }

                    let mut trial_slots = slots.clone();
                    trial_slots[pos] = Some(meta_candidate);
                    let trial_nodes = order_nodes_by_slots(&trial_slots);
                    let fp1 = footprint_for_pack(ctx, &trial_nodes);
                    if fp1.in_ports > max_ports || fp1.out_ports > max_ports { continue; }

                    let delta_ports = (fp1.in_ports + fp1.out_ports) as i32 - base_ports;
                    let gain = slot_weight(NodeType::Meta);
                    let score = gain - 2.0 * (delta_ports as f64);

                    if best_meta.as_ref().map(|(s, _)| score > *s).unwrap_or(true) {
                        best_meta = Some((score, meta_candidate));
                    }
                }

                if let Some((_s, chosen)) = best_meta {
                    slots[pos] = Some(chosen);
                    in_group.insert(chosen);
                }
            }
        }

        let nodes_in_slot_order = order_nodes_by_slots(&slots);
        if nodes_in_slot_order.is_empty() { continue; }
        if !pack_ports_ok(ctx, &nodes_in_slot_order, max_ports) { continue; }

        let used_weight: f64 = nodes_in_slot_order.iter().map(|&n| slot_weight(ctx.node_types[n])).sum();
        let avail_weight: f64 = tpl.types.iter().map(|&t| slot_weight(t)).sum();
        let weighted_util = if avail_weight > 0.0 { used_weight / avail_weight } else { 0.0 };

        let score = weighted_util + 0.05 * (nodes_in_slot_order.len() as f64);
        let cg = CandidateGroup { template: tpl.clone(), slots, nodes_in_slot_order };

        if best.as_ref().map(|(s, _)| score > *s).unwrap_or(true) {
            best = Some((score, cg));
        }
    }

    best.map(|(_, g)| g)
}

// ============================================================================
// POST-PASS GROUP MERGING
// ============================================================================

/// Policy for [`merge_adjacent_groups`].
#[derive(Clone, Copy, Debug)]
pub struct MergeOptions {
    /// Permit layouts needing a through-interconnect back-edge: a tile stage
    /// whose consumer sits at an EARLIER stage of the same tile, so the value
    /// leaves on an output lane and is routed back into an input lane of the
    /// same tile.
    ///
    /// This is legal and already used in practice (Bufferize token loops are
    /// exactly this shape, and route at zero Manhattan distance), but it is
    /// not free: it consumes an output+input lane pair on that tile plus
    /// interconnect bandwidth. Saving a whole tile is usually worth one such
    /// edge, which is why this defaults to on with a tight budget -- but it is
    /// a cost/benefit call, so it stays switchable.
    pub allow_backedge: bool,
    /// Cap on new back-edges a single merge may introduce.
    pub max_new_backedges: usize,
    /// Require both groups to share a `context`.
    ///
    /// Same context implies the two groups are never time-multiplexed apart,
    /// so co-locating them is always safe. It is stricter than necessary --
    /// what actually matters is landing in the same *phase*, and contexts are
    /// finer than phases -- but phases are not known here, since packing runs
    /// before the graph is divided into them. A phase-aware caller can set
    /// this false and pre-filter its own candidate pairs.
    pub require_same_context: bool,
}

impl Default for MergeOptions {
    fn default() -> Self {
        MergeOptions { allow_backedge: true, max_new_backedges: 1, require_same_context: true }
    }
}

/// Dataflow order of `nodes` using only edges internal to the set.
///
/// Deterministic Kahn; nodes left over by a cycle (a Bufferize token loop
/// between two of them) are appended in index order rather than dropped.
fn internal_topo_order(ctx: &GraphPackingCtx, nodes: &[usize]) -> Vec<usize> {
    let set: HashSet<usize> = nodes.iter().copied().collect();
    let mut adj: HashMap<usize, Vec<usize>> = HashMap::new();
    let mut indeg: HashMap<usize, usize> = nodes.iter().map(|&n| (n, 0usize)).collect();

    for &n in nodes {
        for ch in ctx.graph[n].get_outputs() {
            if let Some(&c) = ctx.channel_consumers.get(&ch) {
                if c != n && set.contains(&c) {
                    adj.entry(n).or_default().push(c);
                    *indeg.get_mut(&c).unwrap() += 1;
                }
            }
        }
    }

    let mut ready: Vec<usize> = nodes.iter().copied().filter(|n| indeg[n] == 0).collect();
    ready.sort_unstable();
    let mut queue: std::collections::VecDeque<usize> = ready.into_iter().collect();
    let mut out: Vec<usize> = Vec::with_capacity(nodes.len());

    while let Some(u) = queue.pop_front() {
        out.push(u);
        let mut newly: Vec<usize> = Vec::new();
        if let Some(vs) = adj.get(&u) {
            for &v in vs {
                let d = indeg.get_mut(&v).unwrap();
                *d -= 1;
                if *d == 0 { newly.push(v); }
            }
        }
        newly.sort_unstable();
        for v in newly { queue.push_back(v); }
    }

    if out.len() < nodes.len() {
        let mut rest: Vec<usize> = nodes.iter().copied().filter(|n| !out.contains(n)).collect();
        rest.sort_unstable();
        out.extend(rest);
    }
    out
}

/// Place `topo` (nodes in dataflow order) onto `tpl`'s fixed stage sequence.
///
/// The slots are a physical pipeline (`pmu1->mu1->mu2->mu3->cu1`, wired
/// through `internal_fifos[i] -> stage -> internal_fifos[i+1]`), so a node's
/// dataflow position must map onto stage order. The monotone attempt matches
/// `topo` as a SUBSEQUENCE of `tpl.types`, which needs no interconnect help --
/// skipping a stage is fine, going backwards is not.
///
/// When that fails and `allow_backedge` is set, fall back to first-fit by
/// type, which may seat a producer at a later stage than its consumer. Returns
/// the slot-ordered nodes and how many internal edges now run backwards.
fn layout_on_template(
    ctx: &GraphPackingCtx,
    topo: &[usize],
    tpl: &GroupTemplate,
    allow_backedge: bool,
) -> Option<(Vec<usize>, usize)> {
    // -- monotone: no back-edge needed --
    let mut slots: Vec<Option<usize>> = vec![None; tpl.types.len()];
    let mut i = 0usize;
    for (pos, &t) in tpl.types.iter().enumerate() {
        if i < topo.len() && ctx.node_types[topo[i]] == t {
            slots[pos] = Some(topo[i]);
            i += 1;
        }
    }
    if i == topo.len() {
        return Some((order_nodes_by_slots(&slots), 0));
    }
    if !allow_backedge {
        return None;
    }

    // -- first-fit by type: may need through-interconnect back-edges --
    let mut slots: Vec<Option<usize>> = vec![None; tpl.types.len()];
    for &n in topo {
        let nt = ctx.node_types[n];
        let pos = (0..tpl.types.len()).find(|&p| tpl.types[p] == nt && slots[p].is_none())?;
        slots[pos] = Some(n);
    }
    let ordered = order_nodes_by_slots(&slots);

    let pos_of: HashMap<usize, usize> =
        ordered.iter().enumerate().map(|(p, &n)| (n, p)).collect();
    let mut back = 0usize;
    for &n in &ordered {
        for ch in ctx.graph[n].get_outputs() {
            if let Some(&c) = ctx.channel_consumers.get(&ch) {
                // Self-loops already route through the interconnect either
                // way, so they are not a NEW cost of this layout.
                if c != n {
                    if let (Some(&pn), Some(&pc)) = (pos_of.get(&n), pos_of.get(&c)) {
                        if pc <= pn { back += 1; }
                    }
                }
            }
        }
    }
    Some((ordered, back))
}

fn group_context(ctx: &GraphPackingCtx, nodes: &[usize]) -> Option<usize> {
    nodes.iter().filter_map(|&n| ctx.graph[n].get_meta().context).next()
}

/// Try to seat `a`'s and `b`'s nodes together on one template.
///
/// `a` is the upstream (producer-side) group. Returns the merged group as
/// `(template name, slot-ordered nodes, template types, new_backedges)`, or
/// `None` when no template can hold both within the port budget.
///
/// Callers own the decision about *whether* two groups are allowed to share a
/// tile at all -- same context during packing, same phase (or a tile already
/// reserved across the boundary) once phases exist. This only answers whether
/// the hardware can hold them.
pub fn try_merge_groups(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
    a: &[usize],
    b: &[usize],
    max_ports: usize,
    opts: &MergeOptions,
) -> Option<(String, Vec<usize>, Vec<NodeType>, usize)> {
    let mut by_size: Vec<&GroupTemplate> = templates.iter().collect();
    by_size.sort_by_key(|t| t.types.len());

    let mut nodes: Vec<usize> = a.to_vec();
    nodes.extend(b.iter().copied());
    let topo = internal_topo_order(ctx, &nodes);

    for &allow_back in &[false, true] {
        if allow_back && !opts.allow_backedge { continue; }
        for tpl in &by_size {
            if let Some((ordered, back)) = layout_on_template(ctx, &topo, tpl, allow_back) {
                if back > opts.max_new_backedges { continue; }
                if !pack_ports_ok(ctx, &ordered, max_ports) { continue; }
                return Some((tpl.name.clone(), ordered, tpl.types.clone(), back));
            }
        }
    }
    None
}

/// Merge adjacent groups whose combined nodes fit one template.
///
/// The greedy anchor loop cannot produce these merges on its own: it grows a
/// group only along `get_outputs()` (never toward a producer), fills template
/// slots strictly left to right without revisiting, and commits each group
/// irrevocably with no lookahead -- so whichever anchor arrives first claims a
/// node even when leaving it free would have completed a fuller group. Rather
/// than rework all three, this runs afterwards over finished groups, where the
/// whole node set of each candidate pair is known and can be laid out on the
/// template directly.
///
/// Iterates to a fixed point so a merged group can merge again. Deterministic:
/// candidate pairs are visited in group-index order and the first admissible
/// merge is taken.
pub fn merge_adjacent_groups(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
    mut groups: Vec<(String, Vec<usize>, Vec<NodeType>)>,
    max_ports: usize,
    opts: &MergeOptions,
) -> Vec<(String, Vec<usize>, Vec<NodeType>)> {
    // Prefer the tightest template that fits, so a merge does not waste a
    // 5-slot PMU tile on what a 3-slot COMPUTE_DIRECT tile would hold.
    let mut by_size: Vec<&GroupTemplate> = templates.iter().collect();
    by_size.sort_by_key(|t| t.types.len());

    let before = groups.len();
    let (mut n_free, mut n_back) = (0usize, 0usize);

    loop {
        let mut gid_of: HashMap<usize, usize> = HashMap::new();
        for (gi, (_, nodes, _)) in groups.iter().enumerate() {
            for &n in nodes { gid_of.insert(n, gi); }
        }

        let mut pairs: Vec<(usize, usize)> = Vec::new();
        let mut seen: HashSet<(usize, usize)> = HashSet::new();
        for (gi, (_, nodes, _)) in groups.iter().enumerate() {
            for &n in nodes {
                for ch in ctx.graph[n].get_outputs() {
                    if let Some(&c) = ctx.channel_consumers.get(&ch) {
                        if let Some(&gj) = gid_of.get(&c) {
                            if gj != gi && seen.insert((gi, gj)) { pairs.push((gi, gj)); }
                        }
                    }
                }
            }
        }
        pairs.sort_unstable();

        // Back-edge tier is only considered once NO monotone merge remains
        // anywhere, so a free merge is never preempted by one that costs
        // interconnect resources. Ordering these the other way round (per pair
        // rather than per tier) would let an early pair spend a back-edge on
        // work a later pair could have done for nothing.
        let mut chosen: Option<(usize, usize, String, Vec<usize>, Vec<NodeType>, usize)> = None;
        'search: for &allow_back in &[false, true] {
            if allow_back && !opts.allow_backedge { continue; }
            for &(gi, gj) in &pairs {
                if opts.require_same_context {
                    let (ci, cj) =
                        (group_context(ctx, &groups[gi].1), group_context(ctx, &groups[gj].1));
                    if ci != cj { continue; }
                }

                let mut nodes: Vec<usize> = groups[gi].1.clone();
                nodes.extend(groups[gj].1.iter().copied());
                let topo = internal_topo_order(ctx, &nodes);

                for tpl in &by_size {
                    if let Some((ordered, back)) =
                        layout_on_template(ctx, &topo, tpl, allow_back)
                    {
                        if back > opts.max_new_backedges { continue; }
                        if !pack_ports_ok(ctx, &ordered, max_ports) { continue; }
                        chosen =
                            Some((gi, gj, tpl.name.clone(), ordered, tpl.types.clone(), back));
                        break 'search;
                    }
                }
            }
        }

        match chosen {
            None => break,
            Some((gi, gj, name, ordered, types, back)) => {
                if back == 0 { n_free += 1; } else { n_back += 1; }
                groups[gi] = (name, ordered, types);
                groups.remove(gj);
            }
        }
    }

    println!(
        "Post-pass merge: {} -> {} groups ({} merges: {} monotone, {} via through-interconnect back-edge)",
        before, groups.len(), n_free + n_back, n_free, n_back
    );
    groups
}

pub fn pack_graph_with_templates_ctx(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
) -> (PackingMetrics, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let max_ports = MAX_PORTS as usize;

    let mut demand: HashMap<NodeType, usize> = HashMap::new();
    for &nt in &ctx.node_types {
        *demand.entry(nt).or_insert(0) += 1;
    }
    println!("Demand: Matmul: {}, PMU: {}, IO: {}, ElementWise: {}, Meta: {}",
        demand.get(&NodeType::Matmul).copied().unwrap_or(0),
        demand.get(&NodeType::PMU).copied().unwrap_or(0),
        demand.get(&NodeType::IO).copied().unwrap_or(0),
        demand.get(&NodeType::ElementWise).copied().unwrap_or(0),
        demand.get(&NodeType::Meta).copied().unwrap_or(0),
    );

    // If a node type has no template starting with it, fall back to the
    // smallest PMU-starting template (every Meta node can sit in a PMU slot).
    let mut starts: HashSet<NodeType> = HashSet::new();
    for t in templates {
        if let Some(&h) = t.types.first() { starts.insert(h); }
    }
    let mut needed: HashSet<NodeType> = HashSet::new();
    for &nt in &ctx.node_types { needed.insert(nt); }
    for nt in &needed {
        if !starts.contains(nt) && !starts.contains(&NodeType::PMU) {
            panic!("template set missing a template that starts with {:?} and no PMU fallback", nt);
        }
    }

    let mut packed: HashSet<usize> = HashSet::new();
    let mut groups_for_return: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();

    // let mut anchors: Vec<usize> = (0..ctx.graph.len()).collect();
    // // anchors.sort_by(|&a, &b| slot_weight(ctx.node_types[b]).partial_cmp(&slot_weight(ctx.node_types[a])).unwrap());
    // anchors.sort_by(|&a, &b| {
    //     let wa = slot_weight(ctx.node_types[a]);
    //     let wb = slot_weight(ctx.node_types[b]);
    //     wb.partial_cmp(&wa).unwrap()
    //         .then_with(|| a.cmp(&b)) // deterministic tie-break
    // });
    let anchors: Vec<usize> = topo_anchor_order(ctx);

    for &a in &anchors {
        if packed.contains(&a) { continue; }

        // No template's first slot is NodeType::Meta, so a Meta node can
        // never anchor its own group. If it has a mutual-loop PMU neighbor,
        // anchor on that PMU instead. Otherwise DEFER: leave `a` unpacked
        // and move on, rather than immediately finalizing it as a lone
        // singleton below. Finalizing it here strands it even when its very
        // next topological neighbor (e.g. the PMU/ElementWise node it feeds)
        // would have swept it up moments later via that anchor's own
        // frontier expansion or greedy Meta-fill -- exactly what happens to
        // runs of consecutive Meta nodes, which otherwise fragment into one
        // wasted singleton CU tile per Meta node instead of sharing one
        // group's Meta slots. Any Meta node that truly never gets absorbed
        // still gets caught by the leftover-node pass below.
        if ctx.node_types[a] == NodeType::Meta {
            if let Some(pmu) = find_pmu_in_loop_with_meta(ctx, a, &packed) {
                if !packed.contains(&pmu) {
                    let group = build_group_for_anchor(ctx, templates, pmu, &packed, max_ports)
                        .unwrap_or_else(|| CandidateGroup {
                            template: pick_min_len_template_starting(templates, NodeType::PMU)
                                .expect("missing PMU template as fallback for Meta-loop anchor"),
                            slots: vec![Some(pmu)],
                            nodes_in_slot_order: vec![pmu],
                        });
                    for &n in &group.nodes_in_slot_order { packed.insert(n); }
                    groups_for_return.push((group.template.name.clone(), group.nodes_in_slot_order.clone(), group.template.types.clone()));
                }
            }
            continue;
        }

        let group = build_group_for_anchor(ctx, templates, a, &packed, max_ports)
            .unwrap_or_else(|| {
                let tpl = pick_min_len_template_starting(templates, ctx.node_types[a])
                    .expect("template set missing a template starting with this anchor's own type");
                CandidateGroup {
                    template: tpl,
                    slots: vec![Some(a)],
                    nodes_in_slot_order: vec![a],
                }
            });

        for &n in &group.nodes_in_slot_order { packed.insert(n); }
        groups_for_return.push((group.template.name.clone(), group.nodes_in_slot_order.clone(), group.template.types.clone()));
    }

    // Sweep leftover Meta nodes into shared COMPUTE_DIRECT tiles by walking
    // each connected run of same-context Meta nodes as far as the template's
    // Meta-slot capacity allows -- true frontier adjacency, forward only,
    // same rule the main loop uses -- instead of leaving every node in a
    // chain as its own singleton tile. This runs here, after the main
    // anchor loop, because no template's first slot is NodeType::Meta: these
    // nodes never got a chance to anchor their own group above, either
    // because they have no PMU-loop partner or because their upstream
    // anchor's own Meta-slot budget was already spent on earlier neighbors.
    let mu_template = templates.iter()
        .find(|t| t.name == "PMU_3META_COMPUTE")
        .cloned()
        .expect("missing PMU_3META_COMPUTE template");
    let mu_meta_capacity = mu_template.types.iter().filter(|&&t| t == NodeType::Meta).count();

    for &a in &anchors {
        if packed.contains(&a) { continue; }
        if ctx.node_types[a] != NodeType::Meta { continue; }

        let chain_context = ctx.graph[a].get_meta().context;
        let mut in_chain: HashSet<usize> = HashSet::new();
        in_chain.insert(a);
        let mut chain: Vec<usize> = vec![a];

        while chain.len() < mu_meta_capacity {
            let frontier = frontier_from_group(ctx, &in_chain, &packed);
            let mut valid: Vec<usize> = frontier.into_iter()
                .filter(|&cand| ctx.node_types[cand] == NodeType::Meta)
                .filter(|&cand| ctx.graph[cand].get_meta().context == chain_context)
                .filter(|&cand| deps_ok(ctx, cand, &packed, &in_chain))
                .filter(|&cand| {
                    let mut trial = chain.clone();
                    trial.push(cand);
                    pack_ports_ok(ctx, &trial, max_ports)
                })
                .collect();
            valid.sort_unstable();

            match valid.first() {
                Some(&n) => { chain.push(n); in_chain.insert(n); }
                None => break,
            }
        }

        for &n in &chain { packed.insert(n); }
        groups_for_return.push(("PMU_3META_COMPUTE".to_string(), chain, mu_template.types.clone()));
    }

    for i in 0..ctx.graph.len() {
        if packed.contains(&i) { continue; }
        let tpl = pick_min_len_template_starting(templates, ctx.node_types[i])
            .or_else(|| pick_min_len_template_starting(templates, NodeType::PMU))
            .expect("missing template for node type and no PMU fallback");
        packed.insert(i);
        groups_for_return.push((tpl.name.clone(), vec![i], tpl.types.clone()));
    }

    // Recover the merges the forward-only, positionally-filled, no-lookahead
    // anchor loop above structurally cannot find.
    let groups_for_return = merge_adjacent_groups(
        ctx, templates, groups_for_return, max_ports, &MergeOptions::default(),
    );

    // metrics
    let mut groups_by_template: HashMap<String, usize> = HashMap::new();
    let mut utilization_by_template_samples: HashMap<String, Vec<f64>> = HashMap::new();

    let mut node_type_slots_used: HashMap<NodeType, usize> = HashMap::new();
    let mut node_type_slots_available: HashMap<NodeType, usize> = HashMap::new();

    for (tpl_name, node_indices, tpl_types) in &groups_for_return {
        *groups_by_template.entry(tpl_name.clone()).or_insert(0) += 1;

        let used_w: f64 = node_indices.iter().map(|&n| slot_weight(ctx.node_types[n])).sum();
        let avail_w: f64 = tpl_types.iter().map(|&t| slot_weight(t)).sum();
        let util = if avail_w > 0.0 { 100.0 * used_w / avail_w } else { 0.0 };
        utilization_by_template_samples.entry(tpl_name.clone()).or_default().push(util);

        for &t in tpl_types {
            *node_type_slots_available.entry(t).or_insert(0) += 1;
        }
        for &n in node_indices {
            *node_type_slots_used.entry(ctx.node_types[n]).or_insert(0) += 1;
        }
    }

    let utilization_by_template: HashMap<String, f64> = utilization_by_template_samples.into_iter()
        .map(|(k, v)| (k, v.iter().sum::<f64>() / (v.len().max(1) as f64)))
        .collect();

    let node_type_utilization: HashMap<NodeType, f64> = node_type_slots_available.iter()
        .map(|(nt, &avail)| {
            let used = node_type_slots_used.get(nt).copied().unwrap_or(0);
            let util = if avail > 0 { 100.0 * (used as f64) / (avail as f64) } else { 0.0 };
            (*nt, util)
        })
        .collect();

    (
        PackingMetrics {
            total_nodes: ctx.graph.len(),
            packed_nodes: packed.len(),
            num_groups: groups_for_return.len(),
            groups_by_template,
            utilization_by_template,
            node_type_counts: node_type_slots_available,
            packed_node_type_counts: node_type_slots_used,
            node_type_utilization,
        },
        groups_for_return
    )
}

pub fn pack_graph_with_templates(
    graph: &Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (PackingMetrics, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let ctx = build_packing_ctx(graph);
    pack_graph_with_templates_ctx(&ctx, templates)
}

pub fn pack_graph_with_best_templates(
    graph: Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let (_, groups) = pack_graph_with_templates(&graph, templates);
    (graph, groups)
}

// ============================================================================
// PORT-SAFE GROUP SPLITTING
// ============================================================================

/// Iteratively trim packed groups until every group's cross-group fan-in
/// and fan-out fit within [`MAX_PORTS`]. Adjacent Meta singletons are
/// re-merged into a PMU host group.
pub fn ensure_port_safe(nodes: &Vec<Box<dyn Node>>, mut groups: PackedGroups) -> PackedGroups {
    let templates = hardware_groups();
    // Same fallback rule `pack_graph_with_templates_ctx` uses for leftover
    // nodes: the smallest template starting with the evicted node's own
    // type, or the smallest PMU-starting template if none starts with it
    // (every Meta node can sit in a PMU slot).
    let make_singleton = |evicted_nid: usize| -> (String, Vec<usize>, Vec<NodeType>) {
        let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
        let tpl = pick_min_len_template_starting(&templates, actual_nt)
            .or_else(|| pick_min_len_template_starting(&templates, NodeType::PMU))
            .expect("hardware_groups() must provide a PMU-starting fallback template");
        (tpl.name, vec![evicted_nid], tpl.types)
    };
    let group_degrees = |nodes: &[Box<dyn Node>],
                         groups: &PackedGroups|
     -> (Vec<usize>, Vec<usize>) {
        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gi, (_, nids, _)) in groups.iter().enumerate() {
            for &nid in nids {
                node_to_group.insert(nid, gi);
            }
        }
        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_outputs() {
                ch_producer.insert(ch, i);
            }
        }
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() {
                ch_consumer.insert(ch, i);
            }
        }
        let ng = groups.len();
        let mut deg_in = vec![0usize; ng];
        let mut deg_out = vec![0usize; ng];
        for (i, n) in nodes.iter().enumerate() {
            let my_g = match node_to_group.get(&i) {
                Some(&g) => g,
                None => continue,
            };
            for ch in n.get_inputs() {
                if let Some(&prod) = ch_producer.get(&ch) {
                    if let Some(&pg) = node_to_group.get(&prod) {
                        if pg != my_g {
                            deg_in[my_g] += 1;
                        }
                    }
                }
            }
            for ch in n.get_outputs() {
                if let Some(&cons) = ch_consumer.get(&ch) {
                    if let Some(&cg) = node_to_group.get(&cons) {
                        if cg != my_g {
                            deg_out[my_g] += 1;
                        }
                    }
                }
            }
        }
        (deg_in, deg_out)
    };

    loop {
        let (deg_in, deg_out) = group_degrees(nodes, &groups);
        let port_limit = MAX_PORTS as usize;
        let any_over =
            deg_in.iter().any(|&d| d > port_limit) || deg_out.iter().any(|&d| d > port_limit);
        if !any_over {
            match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
            })) {
                Ok(_) => return groups,
                Err(e) => {
                    let msg = e
                        .downcast_ref::<String>()
                        .map(|s| s.as_str())
                        .or_else(|| e.downcast_ref::<&str>().copied())
                        .unwrap_or("");
                    let fail_gid = msg
                        .split("group ")
                        .nth(1)
                        .and_then(|s| s.split_whitespace().next())
                        .and_then(|s| s.parse::<usize>().ok());
                    if let Some(gid) = fail_gid {
                        if groups[gid].1.len() > 1 {
                            let evicted_nid = groups[gid].1.pop().unwrap();
                            groups.push(make_singleton(evicted_nid));
                            continue;
                        }
                    }
                    std::panic::resume_unwind(e);
                }
            }
        }

        let mut changed = false;
        for gi in 0..groups.len() {
            if deg_in[gi] > port_limit || deg_out[gi] > port_limit {
                if groups[gi].1.len() > 1 {
                    let evicted_nid = groups[gi].1.pop().unwrap();
                    groups.push(make_singleton(evicted_nid));
                    changed = true;
                }
            }
        }
        if !changed {
            return groups;
        }
    }
}

/// Run the packing pass on a prepared graph, then trim groups until every
/// group's cross-group fan-in/fan-out fits within [`MAX_PORTS`].
/// Returns the (possibly modified) nodes and the port-safe packed groups.
/// Fold meta-only groups into spare `Meta` slots of other groups in the same
/// context.
///
/// WHY: no template *starts* with `Meta` (see `make_singleton`'s comment), so a
/// leftover Meta node falls back to the smallest PMU-starting template and ends
/// up alone on a `PMU_3META_COMPUTE` -- consuming a whole PMU tile without ever
/// touching its buffer slot. Measured on the decode layer: **40 of 87
/// PMU-primary groups contain no `Bufferize` at all**, four of them a single
/// `Broadcast` or `Flatten`. Meanwhile that layer's attention phase is over the
/// 36-PMU budget by exactly one, with 9 of 12 IO tiles idle (3 Meta slots each).
///
/// Meta slots are interchangeable across templates, so a donor's nodes can land
/// on a PMU, IO or COMPUTE group equally well -- this deliberately does not
/// prefer one tile type.
///
/// SAFETY: runs BEFORE `ensure_port_safe`, which splits any group whose port
/// budget a merge violated. So the worst case is that a merge is undone; it
/// cannot produce an invalid packing. Merges are also all-or-nothing (a donor
/// moves entirely or not at all) and never cross a context, so phases are
/// unaffected.
fn merge_meta_only_groups(nodes: &Vec<Box<dyn Node>>, mut groups: PackedGroups) -> PackedGroups {
    let templates = hardware_groups();
    // NOTE: a group is (template_name, node_ids, TEMPLATE slot types). The third
    // field is the template's slot layout, NOT the types of the assigned nodes
    // (see `make_singleton`: it returns `tpl.types` alongside a single node), so
    // group contents must be derived from the nodes themselves.
    let meta_cap = |name: &str| -> usize {
        templates
            .iter()
            .find(|t| t.name == name)
            .map(|t| t.types.iter().filter(|x| matches!(x, NodeType::Meta)).count())
            .unwrap_or(0)
    };
    let is_meta = |nid: usize| matches!(node_to_nodetype(&nodes[nid]), NodeType::Meta);
    let ctx_of = |g: &(String, Vec<usize>, Vec<NodeType>)| -> Option<usize> {
        g.1.first().and_then(|&n| nodes[n].get_meta().context)
    };
    let all_meta = |g: &(String, Vec<usize>, Vec<NodeType>)| -> bool {
        !g.1.is_empty() && g.1.iter().all(|&n| is_meta(n))
    };
    let meta_used = |g: &(String, Vec<usize>, Vec<NodeType>)| -> usize {
        g.1.iter().filter(|&&n| is_meta(n)).count()
    };

    let mut merged = 0usize;
    let mut skip: Vec<usize> = Vec::new();
    loop {
        let donor = groups
            .iter()
            .enumerate()
            .filter(|(i, g)| all_meta(g) && !skip.contains(i))
            .min_by_key(|(_, g)| g.1.len())
            .map(|(i, _)| i);
        let Some(di) = donor else { break };
        let need = groups[di].1.len();
        let dctx = ctx_of(&groups[di]);

        let recipient = groups.iter().enumerate().position(|(i, g)| {
            i != di
                && !all_meta(g)
                && ctx_of(g) == dctx
                && meta_cap(&g.0).saturating_sub(meta_used(g)) >= need
        });
        let Some(ri) = recipient else {
            // No home for this donor; try the next-smallest rather than stopping.
            skip.push(di);
            continue;
        };

        let (_, dn, _) = groups.remove(di);
        let ri = if ri > di { ri - 1 } else { ri };
        for s in skip.iter_mut() { if *s > di { *s -= 1; } }
        groups[ri].1.extend(dn);   // template (.2) is fixed; only contents grow
        merged += 1;
    }
    if merged > 0 {
        println!("Merged {merged} meta-only group(s) into spare Meta slots");
    }
    groups
}

pub fn run_packing(nodes: NodeVec) -> (NodeVec, PackedGroups) {
    println!("Running pack_graph with fixed hardware groups...");
    let (nodes, groups) = pack_graph_with_best_templates(nodes, &hardware_groups());
    let n_packed = groups.len();
    // Reclaim PMU tiles held by meta-only groups before port-safety splitting,
    // so anything this makes unsafe gets split back below.
    // A/B: HWSIM_NO_META_MERGE=1 skips the fold. Suspect for the ctx-11 wedge
    // where two merged-in Promote metas never receive end tokens.
    let groups = if std::env::var("HWSIM_NO_META_MERGE").is_ok() {
        println!("[meta-merge] SKIPPED (HWSIM_NO_META_MERGE=1)");
        groups
    } else {
        merge_meta_only_groups(&nodes, groups)
    };
    let safe_groups = ensure_port_safe(&nodes, groups);
    println!(
        "Groups after port-safe splitting: {} (was {n_packed})",
        safe_groups.len()
    );
    (nodes, safe_groups)
}


/// Write a DOT graph with packed groups highlighted in unique colors.
pub fn write_packing_dot(file_name: &str, nodes: &NodeVec, packed_groups: &PackedGroups) {
    use crate::hwsim::dot::graph_dot::DotGenerator;
    use std::collections::HashMap;

    let mut dot_gen = DotGenerator::new(false);
    dot_gen.generate_dot_graph(nodes, None);
    let mut dot_content = dot_gen.to_string();

    // Generate a unique color for each group using HSV color space
    fn generate_color(index: usize, total: usize) -> String {
        let passes = vec![
            (0.9, 0.95),
            (0.7, 0.95),
            (0.5, 0.95),
            (0.95, 0.85),
            (0.7, 0.85),
            (0.5, 0.85),
            (0.9, 0.7),
            (0.7, 0.7),
            (0.85, 0.6),
            (0.6, 0.75),
        ];

        let pass_idx = index / (total / passes.len().max(1) + 1);
        let (saturation, value) = passes[pass_idx % passes.len()];

        let hues_per_pass = (total as f32 / passes.len() as f32).ceil() as usize;
        let hue_idx = index % hues_per_pass;
        let hue = (hue_idx as f32 * 360.0 / hues_per_pass as f32) % 360.0;

        let c = value * saturation;
        let x = c * (1.0 - ((hue / 60.0) % 2.0 - 1.0).abs());
        let m = value - c;

        let (r, g, b) = if hue < 60.0 {
            (c, x, 0.0)
        } else if hue < 120.0 {
            (x, c, 0.0)
        } else if hue < 180.0 {
            (0.0, c, x)
        } else if hue < 240.0 {
            (0.0, x, c)
        } else if hue < 300.0 {
            (x, 0.0, c)
        } else {
            (c, 0.0, x)
        };

        let r = ((r + m) * 255.0) as u8;
        let g = ((g + m) * 255.0) as u8;
        let b = ((b + m) * 255.0) as u8;

        format!("#{:02X}{:02X}{:02X}", r, g, b)
    }

    // Create a map of node_idx -> (group_idx, group_size)
    let mut node_to_group: HashMap<usize, (usize, usize)> = HashMap::new();
    for (group_idx, (_name, indices, _types)) in packed_groups.iter().enumerate() {
        let group_size = indices.len();
        for &idx in indices {
            node_to_group.insert(idx, (group_idx, group_size));
        }
    }

    println!(
        "Highlighting {} packed nodes across {} groups...",
        node_to_group.len(),
        packed_groups.len()
    );

    // Count non-singleton groups for color generation
    let non_singleton_groups: Vec<usize> = packed_groups
        .iter()
        .enumerate()
        .filter(|(_, (_name, indices, _))| indices.len() > 1)
        .map(|(idx, _)| idx)
        .collect();

    println!("Non-singleton groups: {}", non_singleton_groups.len());

    // Modify the DOT content to highlight packed nodes
    for (&node_idx, &(group_idx, group_size)) in &node_to_group {
        let color = if group_size == 1 {
            "lightgrey".to_string()
        } else {
            let position = non_singleton_groups
                .iter()
                .position(|&g| g == group_idx)
                .unwrap();
            generate_color(position, non_singleton_groups.len())
        };

        let search_pattern = format!("  {} [label=", node_idx);

        if let Some(start_pos) = dot_content.find(&search_pattern) {
            if let Some(relative_end) = dot_content[start_pos..].find("\"];") {
                let end_pos = start_pos + relative_end;
                let insertion_point = end_pos + 1;
                let style_attrs =
                    format!(", style=filled, fillcolor=\"{}\", penwidth=2", color);
                dot_content.insert_str(insertion_point, &style_attrs);

                if group_idx % 20 == 0 {
                    println!(
                        "  Highlighted node {} (group {}, size {})",
                        node_idx, group_idx, group_size
                    );
                }
            } else {
                println!("  Could not find closing bracket for node {}", node_idx);
            }
        } else {
            println!("  Could not find node {} in DOT content", node_idx);
        }
    }

    println!("\nWriting highlighted DOT graph...");
    let dot_path = format!("{}_packing.dot", file_name);
    match std::fs::write(&dot_path, &dot_content) {
        Ok(_) => println!("Successfully wrote {}", dot_path),
        Err(e) => eprintln!("Failed to write {}: {}", dot_path, e),
    }
}

/// Write a text summary of the packing groups to a file.
pub fn write_packing_summary(file_name: &str, packed_groups: &PackedGroups) {
    let packing_summary = packed_groups
        .iter()
        .enumerate()
        .map(|(idx, (_name, indices, types))| {
            format!("Group {}: {:?}\n  Nodes: {:?}", idx, types, indices)
        })
        .collect::<Vec<_>>()
        .join("\n\n");

    let summary_path = format!("{}_packing.txt", file_name);
    match std::fs::write(&summary_path, packing_summary) {
        Ok(_) => println!("Successfully wrote {}", summary_path),
        Err(e) => eprintln!("Failed to write {}: {}", summary_path, e),
    }
}
