// packed_packing.rs
//
// Keep-file: templates, packing, scoring, CSV IO, rescore+display.
// Public interfaces preserved.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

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
            types: vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta, NodeType::Meta, NodeType::Meta],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap), (3, 4, cap), (4, 5, cap), (5, 6, cap), (6, 7, cap)],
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

fn pack_ports_ok(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize], max_ports: usize) -> bool {
    // External/back-edge port check (original constraint)
    let fp = footprint_for_pack(ctx, pack_nodes_in_order);
    if fp.in_ports > max_ports || fp.out_ports > max_ports {
        return false;
    }
    // Liveness check: max simultaneously occupied FIFOs must fit in max_ports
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

fn pick_min_len_template_starting(templates: &[GroupTemplate], want0: NodeType) -> Option<GroupTemplate> {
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

        // Greedy Meta packing: fill remaining Meta slots from unpacked nodes
        for pos in 1..tpl.types.len() {
            if tpl.types[pos] == NodeType::Meta && slots[pos].is_none() {
                let current_nodes = order_nodes_by_slots(&slots);
                let fp0 = footprint_for_pack(ctx, &current_nodes);
                let base_ports = (fp0.in_ports + fp0.out_ports) as i32;

                let mut best_meta: Option<(f64, usize)> = None;
                for meta_candidate in 0..ctx.graph.len() {
                    if packed.contains(&meta_candidate) || in_group.contains(&meta_candidate) { continue; }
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

        let anchor = if ctx.node_types[a] == NodeType::Meta {
            find_pmu_in_loop_with_meta(ctx, a, &packed).unwrap_or(a)
        } else {
            a
        };

        if packed.contains(&anchor) { continue; }

        // Use `anchor`, not `a`: when `a` is a Meta node with a mutual-loop
        // PMU neighbor, `anchor` is that PMU (found above). Anchoring on the
        // Meta node itself is never viable -- no template starts with
        // NodeType::Meta -- and previously fell straight through to the
        // single-node PMU-labeled-but-Meta-occupied fallback below,
        // silently mis-slotting the node (and losing the chance to actually
        // co-locate it with its PMU loop partner in the correct, PMU-first
        // stage order that hardware requires).
        let group = build_group_for_anchor(ctx, templates, anchor, &packed, max_ports)
            .unwrap_or_else(|| {
                match pick_min_len_template_starting(templates, ctx.node_types[anchor]) {
                    Some(tpl) => CandidateGroup {
                        template: tpl,
                        slots: vec![Some(anchor)],
                        nodes_in_slot_order: vec![anchor],
                    },
                    // No template starts with this anchor's own type -- true
                    // only for NodeType::Meta. Slot it into the Meta
                    // position (not position 0, which would be PMU) of the
                    // PMU_3META_COMPUTE shape, matching how an all-Meta group
                    // is split below: a lone Meta node with no PMU/IO/Matmul/
                    // ElementWise home must still land in a `mu*` field, or
                    // packed_codegen's PMU-first field iteration silently
                    // drops it (its own type never gets visited).
                    None => {
                        let pmu_template = pick_min_len_template_starting(templates, NodeType::PMU)
                            .expect("missing PMU template as fallback for Meta anchor");
                        CandidateGroup {
                            template: pmu_template.clone(),
                            slots: vec![None, Some(anchor), None, None, None],
                            nodes_in_slot_order: vec![anchor],
                        }
                    },
                }
            });

        for &n in &group.nodes_in_slot_order { packed.insert(n); }
        groups_for_return.push((group.template.name.clone(), group.nodes_in_slot_order.clone(), group.template.types.clone()));
    }

    for i in 0..ctx.graph.len() {
        if packed.contains(&i) { continue; }
        let tpl = pick_min_len_template_starting(templates, ctx.node_types[i])
            .or_else(|| pick_min_len_template_starting(templates, NodeType::PMU))
            .expect("missing template for node type and no PMU fallback");
        packed.insert(i);
        groups_for_return.push((tpl.name.clone(), vec![i], tpl.types.clone()));
    }

    // Promote Meta-only groups to COMPUTE_DIRECT (CU tile hosts one meta in
    // its mu1 slot), splitting multi-node chains into one CU per Meta node.
    // CU tiles are far less contended than PMU tiles; hosting stray metas on
    // PMU_3META_COMPUTE burns a whole PMU tile per meta and can run the
    // placer out of PMU tiles on parallelized graphs.
    let cu_types = templates.iter()
        .find(|t| t.name == "COMPUTE_DIRECT")
        .map(|t| t.types.clone())
        .unwrap();
    let mut promoted: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
    for entry in groups_for_return.drain(..) {
        // Judge by the ACTUAL node types in the group, not the template's
        // slot types (a lone Meta packed into PMU_3META_COMPUTE still wastes
        // a PMU tile).
        let all_meta = entry.1.iter().all(|&nid| ctx.node_types[nid] == NodeType::Meta);
        if all_meta {
            for nid in entry.1 {
                promoted.push(("COMPUTE_DIRECT".to_string(), vec![nid], cu_types.clone()));
            }
        } else {
            promoted.push(entry);
        }
    }
    groups_for_return = promoted;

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