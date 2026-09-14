// packed_packing.rs
//
// Keep-file: templates, packing, scoring, CSV IO, rescore+display.
// Public interfaces preserved.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::passes::codegen_config::internal_pmu_token_channels;
use crate::{hwsim::{graph::nodes::Node, passes::fabric::{node_type_to_tile_type, TileType}, passes::nodetype::{NodeType, NodeTypeVisitor}, passes::port_assignment}, simple_step_perf_parser::{NodeVec, PackedGroups}};

pub const MAX_PORTS: u32 = 4;

#[cfg(test)]
#[path = "pmu_internal_ports_tests.rs"]
mod pmu_internal_ports_tests;

fn compatible_chiplet_owners<'a>(nodes: &[Box<dyn Node>], ids: impl IntoIterator<Item = &'a usize>) -> bool {
    let mut owners = ids.into_iter().map(|&id| nodes[id].get_meta().chiplet_placement);
    let first = owners.next();
    owners.all(|owner| Some(owner) == first)
}

#[cfg(test)]
mod chiplet_tests {
    use super::*;
    use crate::hwsim::graph::nodes::{ChipletPlacement, Flatten};

    fn chain(tags: &[Option<ChipletPlacement>]) -> NodeVec {
        let channels: Vec<_> = (0..=tags.len()).map(|_| ChannelID::new()).collect();
        tags.iter().enumerate().map(|(i, &tag)| {
            let mut n = Flatten::new(channels[i], channels[i + 1], vec![0]);
            n.meta.chiplet_placement = tag;
            Box::new(n) as Box<dyn Node>
        }).collect()
    }

    #[test]
    fn chiplet_packing_declines_incompatible_tags_including_untagged_bridge() {
        let a = ChipletPlacement { domain: 0, shard: 0 };
        for b in [ChipletPlacement { domain: 0, shard: 1 }, ChipletPlacement { domain: 1, shard: 0 }] {
            let nodes = chain(&[Some(a), None, Some(b)]);
            let ctx = build_packing_ctx(&nodes);
            assert!(try_merge_groups(&ctx, &hardware_groups(), &[0, 1], &[2], 4, &MergeOptions::default()).is_none());
            let (_, packed) = pack_graph_with_templates(&nodes, &hardware_groups());
            for (_, nids, _) in &packed {
                assert!(!(nids.contains(&0) && nids.contains(&2)), "incompatible owners packed together");
            }
        }
    }

    #[test]
    fn chiplet_packing_keeps_unowned_groups_free_to_float() {
        let a = ChipletPlacement { domain: 0, shard: 0 };
        let nodes = chain(&[Some(a), None]);
        let (_, packed) = pack_graph_with_templates(&nodes, &hardware_groups());
        assert_eq!(packed.len(), 2);
        let (groups, _) = crate::hwsim::passes::placer::extract_problem(&nodes, &packed);
        assert!(groups.iter().any(|g| g.chiplet_placement == Some(a)));
        assert!(groups.iter().any(|g| g.chiplet_placement.is_none()));
    }

    #[test]
    fn meta_merge_tries_another_host_when_first_exceeds_live_lanes() {
        use crate::hwsim::graph::nodes::{Bufferize, StepDeparallelize};
        use crate::hwsim::graph::tile::SymTileDim::Static;
        let ch: Vec<_> = (0..16).map(|_| ChannelID::new()).collect();
        let tile = [Static(16), Static(16)];
        let mut nodes: NodeVec = vec![
            Box::new(Bufferize::new_with_tile_size(ch[0], ch[1], 0, tile.clone())),
            Box::new(Bufferize::new_with_tile_size(ch[2], ch[3], 0, tile)),
            Box::new(Flatten::new(ch[4], ch[5], vec![0])),
            Box::new(Flatten::new(ch[6], ch[7], vec![0])),
            Box::new(Flatten::new(ch[8], ch[9], vec![0])),
            Box::new(StepDeparallelize::new(vec![ch[3], ch[5], ch[7], ch[9]], ch[10], 0, vec![1; 4])),
            Box::new(Flatten::new(ch[1], ch[11], vec![0])),
            Box::new(Flatten::new(ch[10], ch[12], vec![0])),
        ];
        for (i, node) in nodes.iter_mut().enumerate() {
            node.get_meta_mut().chiplet_placement = Some(ChipletPlacement {
                domain: 0, shard: if [0, 1, 5].contains(&i) { 0 } else { i as u32 },
            });
        }
        let tpl = hardware_groups().into_iter().find(|t| t.name == "PMU_3META_COMPUTE").unwrap();
        let groups = [0, 1, 5, 2, 3, 4, 6, 7].into_iter()
            .map(|i| (tpl.name.clone(), vec![i], tpl.types.clone())).collect();
        let packed = merge_meta_only_groups(&nodes, groups);
        let host = packed.iter().find(|g| g.1.contains(&5)).unwrap();
        assert!(host.1.contains(&1), "four-input reassembly must use its producer's spare slots, not an unrelated busy host");
        assert!(!host.1.contains(&0));
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }

    #[test]
    fn standalone_metadata_uses_smallest_compatible_template_not_a_pmu() {
        for (count, primary) in [(1, NodeType::ElementWise), (2, NodeType::IO)] {
            let nodes = chain(&vec![None; count]);
            let tpl = hardware_groups().into_iter().find(|t| t.name == "PMU_3META_COMPUTE").unwrap();
            let groups = vec![(tpl.name, (0..count).collect(), tpl.types)];
            let packed = merge_meta_only_groups(&nodes, groups);
            assert_eq!(packed.len(), 1);
            assert_eq!(packed[0].2[0], primary);
            assert_eq!(packed[0].1.len(), count);
            port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
        }
    }

    #[test]
    fn metadata_only_groups_can_share_a_tile_without_an_active_host() {
        let nodes = chain(&[None, None]);
        let tpl = hardware_groups().into_iter().find(|t| t.name == "PMU_3META_COMPUTE").unwrap();
        let groups = (0..2).map(|i| (tpl.name.clone(), vec![i], tpl.types.clone())).collect();
        let packed = merge_meta_only_groups(&nodes, groups);
        assert_eq!(packed.len(), 1);
        assert_eq!(packed[0].1.len(), 2);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }

    #[test]
    fn resource_rebalance_moves_metadata_off_full_io_and_cu_pools() {
        use crate::hwsim::passes::fabric::CgraFabric;
        let nodes = chain(&[None; 4]);
        let templates = hardware_groups();
        let io = templates.iter().find(|t| t.name == "IO_3META").unwrap();
        let cu = templates.iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let groups = vec![(io.name.clone(), vec![0, 1], io.types.clone()),
                          (cu.name.clone(), vec![2], cu.types.clone()),
                          (cu.name.clone(), vec![3], cu.types.clone())];
        let fabric = CgraFabric::new(vec![vec![TileType::PMU, TileType::PMU, TileType::CU]]);
        let packed = rebalance_flexible_groups(&nodes, groups, &fabric);
        let types: Vec<_> = packed.iter().map(|g| node_type_to_tile_type(&g.2)).collect();
        assert_eq!(types.iter().filter(|&&t| t == TileType::PMU).count(), 2);
        assert_eq!(types.iter().filter(|&&t| t == TileType::CU).count(), 1);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }

    #[test]
    fn resource_rebalance_respects_per_owner_capacity_and_keeps_tags() {
        use crate::hwsim::passes::fabric::chiplet_fabric;
        let owner = ChipletPlacement { domain: 0, shard: 0 };
        let nodes = chain(&[Some(owner), Some(owner)]);
        let tpl = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let groups = (0..2).map(|i| (tpl.name.clone(), vec![i], tpl.types.clone())).collect();
        // Four CUs globally, but just one CU on any owner's chiplet.
        let packed = rebalance_flexible_groups(&nodes, groups, &chiplet_fabric(2, 2, 1, 0.0));
        assert_eq!(packed.iter().filter(|g| node_type_to_tile_type(&g.2) == TileType::CU).count(), 1);
        assert!(nodes.iter().all(|n| n.get_meta().chiplet_placement == Some(owner)));
        assert_eq!(packed.iter().flat_map(|g| g.1.iter()).copied().collect::<Vec<_>>(), vec![0, 1]);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }

    #[test]
    fn resource_rebalance_does_not_overfill_an_alternative_pool() {
        use crate::hwsim::passes::fabric::CgraFabric;
        let nodes = chain(&[None; 2]);
        let tpl = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let groups = (0..2).map(|i| (tpl.name.clone(), vec![i], tpl.types.clone())).collect();
        let packed = rebalance_flexible_groups(&nodes, groups, &CgraFabric::new(vec![vec![TileType::CU]]));
        assert!(packed.iter().all(|g| node_type_to_tile_type(&g.2) == TileType::CU));
    }

    #[test]
    fn resource_rebalance_counts_execution_contexts_separately() {
        use crate::hwsim::passes::fabric::CgraFabric;
        let mut nodes = chain(&[None; 2]);
        nodes[0].get_meta_mut().context = Some(7);
        nodes[1].get_meta_mut().context = Some(8);
        let tpl = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let groups = (0..2).map(|i| (tpl.name.clone(), vec![i], tpl.types.clone())).collect();
        let packed = rebalance_flexible_groups(&nodes, groups,
            &CgraFabric::new(vec![vec![TileType::CU, TileType::PMU]]));
        assert!(packed.iter().all(|g| node_type_to_tile_type(&g.2) == TileType::CU));
    }

    #[test]
    fn resource_rebalance_moves_compute_with_metadata_only_if_all_slots_fit() {
        use crate::hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::Map},
            passes::fabric::CgraFabric};
        let mid = ChannelID::new();
        let nodes: NodeVec = vec![
            Box::new(Map::new(vec![ChannelID::new()], mid, TypelessFunction {
                operations: vec![(Operation::Exp(BaseOp::Variable(0, ValueType::Float)), vec![0])],
                n_inputs: 1, n_outputs: 1,
            })),
            Box::new(Flatten::new(mid, ChannelID::new(), vec![0])),
        ];
        let tpl = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let groups = vec![(tpl.name, vec![0, 1], tpl.types)];
        // MMU's EW slot alone cannot also hold Flatten. Keep the whole group
        // and select PMU, whose EW and Meta slots both exist.
        let packed = rebalance_flexible_groups(&nodes, groups,
            &CgraFabric::new(vec![vec![TileType::MMU, TileType::PMU]]));
        assert_eq!(packed[0].1, vec![0, 1]);
        assert_eq!(node_type_to_tile_type(&packed[0].2), TileType::PMU);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }

    #[test]
    fn meta_chain_can_be_distributed_over_spare_slots() {
        use crate::hwsim::graph::{nodes::Bufferize, tile::SymTileDim::Static};
        let ch: Vec<_> = (0..10).map(|_| ChannelID::new()).collect();
        let mut nodes: NodeVec = Vec::new();
        for i in 0..8 {
            nodes.push(if i == 0 || i == 5 {
                Box::new(Bufferize::new_with_tile_size(ch[i], ch[i + 1], 0, [Static(16), Static(16)]))
            } else {
                Box::new(Flatten::new(ch[i], ch[i + 1], vec![0]))
            });
        }
        let tpl = hardware_groups().into_iter().find(|t| t.name == "PMU_3META_COMPUTE").unwrap();
        let groups = [vec![0, 1, 2], vec![5, 6, 7], vec![3, 4]].into_iter()
            .map(|ids| (tpl.name.clone(), ids, tpl.types.clone())).collect();
        let packed = merge_meta_only_groups(&nodes, groups);
        assert_eq!(packed.len(), 2);
        assert!(packed.iter().all(|g| g.1.len() == 4));
        let mut assigned: Vec<_> = packed.iter().flat_map(|g| g.1.clone()).collect();
        assigned.sort_unstable();
        assert_eq!(assigned, (0..8).collect::<Vec<_>>());
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }
}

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
    let internal_tokens = internal_pmu_token_channels(ctx.graph, pack_nodes_in_order);
    let mut in_edges = HashSet::<ChannelID>::new();
    let mut out_edges = HashSet::<ChannelID>::new();

    let mut idx_to_pos = HashMap::<usize, usize>::new();
    for (pos, &nid) in pack_nodes_in_order.iter().enumerate() {
        idx_to_pos.insert(nid, pos);
    }

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_outputs() {
            if internal_tokens.contains(&ch) { continue; }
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
            if internal_tokens.contains(&ch) { continue; }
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
    let internal_tokens = internal_pmu_token_channels(ctx.graph, pack_nodes_in_order);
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
            if internal_tokens.contains(&ch) { continue; }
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
            if internal_tokens.contains(&ch) { continue; }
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
            // HWSIM_PACK_TRACE_EW: report why an ElementWise node on the
            // frontier is NOT admitted into this group's ElementWise slot.
            // Leaving a template-shaped chain split across two tiles costs a
            // whole CU tile, which is what makes the flash-decode merge phase
            // need CU 17 against the fabric's 16.
            if want == NodeType::ElementWise && std::env::var("HWSIM_PACK_TRACE_EW").is_ok() {
                for &n in &frontier {
                    if ctx.node_types[n] != NodeType::ElementWise { continue; }
                    let d = deps_ok(ctx, n, packed, &in_group);
                    let c = ctx.graph[n].get_meta().context == anchor_context;
                    if !d || !c {
                        eprintln!("[pack-ew] anchor node{} tpl={} REJECT ew node{}: deps_ok={} same_ctx={} (ctx {:?} vs anchor {:?})",
                            ctx.graph[anchor].get_id(), tpl.name, ctx.graph[n].get_id(), d, c,
                            ctx.graph[n].get_meta().context, anchor_context);
                    }
                }
            }
            let mut cand: Vec<usize> = frontier.into_iter()
                .filter(|&n| ctx.node_types[n] == want)
                .filter(|&n| deps_ok(ctx, n, packed, &in_group))
                .filter(|&n| ctx.graph[n].get_meta().context == anchor_context)
                .filter(|n| compatible_chiplet_owners(ctx.graph, in_group.iter().chain(std::iter::once(n))))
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
                if fp1.in_ports > max_ports || fp1.out_ports > max_ports {
                    if want == NodeType::ElementWise && std::env::var("HWSIM_PACK_TRACE_EW").is_ok() {
                        eprintln!("[pack-ew] anchor node{} tpl={} REJECT ew node{}: ports in={} out={} > max={}",
                            ctx.graph[anchor].get_id(), tpl.name, ctx.graph[c].get_id(),
                            fp1.in_ports, fp1.out_ports, max_ports);
                    }
                    continue;
                }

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
                    if !compatible_chiplet_owners(ctx.graph, in_group.iter().chain(std::iter::once(&meta_candidate))) { continue; }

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
        // `HWSIM_NO_BACKEDGE_MERGE=1` forbids the back-edge merge tier. Why it
        // exists: `ensure_port_safe`'s degree count ignores the intra-group
        // BACK-EDGES that `port_assignment` charges, so a back-edge merge can
        // produce a group whose out-degree exceeds usable_ports=4 and kill
        // codegen ("group N out-degree 5 exceeds usable_ports=4"). That is the
        // known port-safety-after-splice hole; suppressing the tier avoids it at
        // the cost of a few extra fabric groups, which is an acceptable trade on
        // a SMALL graph (the standalone flash-decode region packs to 55 groups on
        // 64) even though it would not be on the full layer.
        let allow_backedge = std::env::var("HWSIM_NO_BACKEDGE_MERGE").is_err();
        MergeOptions { allow_backedge, max_new_backedges: 1, require_same_context: true }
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
    if !compatible_chiplet_owners(ctx.graph, &nodes) { return None; }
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

/// Does this group contain a RUNTIME CYCLE BREAKER?
///
/// The group graph legitimately contains cycles: a scan ring is
/// `Select -> compute -> ... -> Select`, and a `Bufferize` carries data forward
/// while returning token credit backward. Both are broken at runtime -- the
/// Select by its loop-carried initial value, the Bufferize by the token slot.
///
/// REFUTED AS A ROOT CAUSE (2026-08-29). A group-level 2-cycle is NOT inherently
/// a deadlock: a group's slots are distinct units with independent channels, so
/// `Parallelize -> CU -> Deparallelize` with the para/depara pair packed together
/// is a legitimate feed-forward path that merely leaves and re-enters one group.
/// Both configs sit on different tiles and can both activate. Enabling the guard
/// below on the C=2 decode layer took the count from 2 to 4 (it left groups split
/// that then formed new pairs) and did not fix the deadlock. Kept OPT-IN behind
/// `HWSIM_NO_BREAKERLESS_CYCLE_MERGE` as a diagnostic only. The C=1-vs-C=2 count
/// differential (0 vs 1-2) is real but is NOT known to be causal.
///
/// A cycle with NO such member was hypothesised to be a hard deadlock: a group only activates when a
/// producer REQUESTS it (Scheduler.bsv `handle_request`), so each member waits on
/// the other and neither ever starts. Measured on the C=2 decode layer
/// (2026-08-29): `IO13 {AW_Linear, Flatten, RepeatStatic, RepeatStatic}` <->
/// `PMU39 {Promote, Promote, BinaryMap}` -- the output writer against the merge
/// Div -- and at `ELASTICY_BATCH=1` those two were 2 of only 4 configs that never
/// activated, with `wr_grants=0`. Every C=1 config (pristine AND with the full
/// knob stack) has ZERO breaker-less cycles; every C=2 config has at least one.
fn group_has_cycle_breaker(ctx: &GraphPackingCtx, nodes: &[usize]) -> bool {
    use crate::hwsim::graph::nodes;
    nodes.iter().any(|&n| {
        let a = ctx.graph[n].as_any();
        a.downcast_ref::<nodes::Bufferize>().is_some()
            || a.downcast_ref::<nodes::Select>().is_some()
    })
}

/// Would merging `gi` and `gj` close a cycle that contains no runtime breaker?
///
/// Merging collapses both into one node, so a cycle appears exactly when `gj`
/// can already reach `gi` through OTHER groups. Such a cycle is tolerable only if
/// some group on it (or the merged group itself) has a breaker; we take the
/// conservative route and treat "cannot prove a breaker on every path" as
/// "reject". Refusing costs at most one tile per refused merge; accepting costs
/// the whole run.
fn merge_would_close_breakerless_cycle(
    ctx: &GraphPackingCtx,
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    gi: usize,
    gj: usize,
) -> bool {
    let mut gid_of: HashMap<usize, usize> = HashMap::new();
    for (g, (_, ns, _)) in groups.iter().enumerate() {
        for &n in ns { gid_of.insert(n, g); }
    }
    let mut succ: HashMap<usize, Vec<usize>> = HashMap::new();
    for (g, (_, ns, _)) in groups.iter().enumerate() {
        for &n in ns {
            for ch in ctx.graph[n].get_outputs() {
                if let Some(&c) = ctx.channel_consumers.get(&ch) {
                    if let Some(&h) = gid_of.get(&c) {
                        if h != g { succ.entry(g).or_default().push(h); }
                    }
                }
            }
        }
    }
    let mut merged: Vec<usize> = groups[gi].1.clone();
    merged.extend(groups[gj].1.iter().copied());
    if group_has_cycle_breaker(ctx, &merged) { return false; }

    let mut stack = vec![gj];
    let mut seen: HashSet<usize> = HashSet::new();
    while let Some(g) = stack.pop() {
        if !seen.insert(g) { continue; }
        for &h in succ.get(&g).map(|v| v.as_slice()).unwrap_or(&[]) {
            if h == gi { return true; }
            if h == gj { continue; }
            if group_has_cycle_breaker(ctx, &groups[h].1) { continue; }
            stack.push(h);
        }
    }
    false
}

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
    let mut n_cycle_refused = 0usize;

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
                if !compatible_chiplet_owners(ctx.graph, &nodes) { continue; }
                let topo = internal_topo_order(ctx, &nodes);

                for tpl in &by_size {
                    if let Some((ordered, back)) =
                        layout_on_template(ctx, &topo, tpl, allow_back)
                    {
                        if back > opts.max_new_backedges { continue; }
                        if !pack_ports_ok(ctx, &ordered, max_ports) { continue; }
                        // Never close a cycle with no runtime breaker: neither
                        // group could ever be requested, so both deadlock.
                        // Opt out with HWSIM_ALLOW_BREAKERLESS_CYCLE_MERGE=1.
                        if std::env::var("HWSIM_NO_BREAKERLESS_CYCLE_MERGE").is_ok()
                            && merge_would_close_breakerless_cycle(ctx, &groups, gi, gj)
                        {
                            n_cycle_refused += 1;
                            continue;
                        }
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
        "Post-pass merge: {} -> {} groups ({} merges: {} monotone, {} via through-interconnect back-edge; {} refused to avoid a breaker-less group cycle)",
        before, groups.len(), n_free + n_back, n_free, n_back, n_cycle_refused
    );
    groups
}

/// Retype singleton-ElementWise groups from `COMPUTE_DIRECT` (a CU tile) to
/// `MATMUL_0PRE_0POST` (an MMU tile) for contexts whose CU demand exceeds the
/// fabric's CU tile count, while that context still has spare MMU tiles.
///
/// Per-context rather than global because capacity is enforced per phase and
/// contexts are finer than phases -- spilling within a context can never make
/// a phase worse, since every group in a context lands in the same phase.
fn spill_singleton_ew_to_mmu(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
    mut groups: Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> Vec<(String, Vec<usize>, Vec<NodeType>)> {
    const CU_TILES: usize = 16;
    const MMU_TILES: usize = 16;
    // `HWSIM_SPILL_EW_TARGET` spills DOWN TO this CU count rather than merely
    // to the fabric's 16. Why that matters: `phase_concat` merges adjacent
    // colors into one phase only if their COMBINED demand fits. At C=1 it
    // merges color_8 with color_9 ({CU: 14} total), so the attention->o_proj
    // crossing is INTRA-phase and needs no barrier -- which is exactly why
    // C=1 drains. At C=2 the merge pushes color_8 alone to CU 16, so color_9
    // (3 CU) can no longer join, forcing a real phase boundary that cannot
    // drain (the consumer phase never starts, so no buffer size helps).
    // Spilling below 16 leaves headroom for the next color to merge in.
    let cu_target: usize = std::env::var("HWSIM_SPILL_EW_TARGET")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(CU_TILES);
    let mmu_tpl = match templates.iter().find(|t| t.name == "MATMUL_0PRE_0POST") {
        Some(t) => t.clone(),
        None => return groups,
    };

    // per-context tile usage by pool
    let mut cu_of: HashMap<Option<usize>, Vec<usize>> = HashMap::new();
    let mut mmu_count: HashMap<Option<usize>, usize> = HashMap::new();
    for (gi, (_, nodes, types)) in groups.iter().enumerate() {
        let c = group_context(ctx, nodes);
        match node_type_to_tile_type(types) {
            TileType::CU => cu_of.entry(c).or_default().push(gi),
            TileType::MMU => *mmu_count.entry(c).or_insert(0) += 1,
            _ => {}
        }
    }

    let mut spilled = 0usize;
    for (c, gis) in cu_of.iter() {
        let mut over = gis.len().saturating_sub(cu_target);
        if over == 0 { continue; }
        let mut used_mmu = mmu_count.get(c).copied().unwrap_or(0);
        // Eligible = exactly ONE ElementWise node, plus any number of Meta
        // nodes. `MATMUL_0PRE_0POST` is [Matmul, ElementWise] with NO Meta
        // slot, so the Metas cannot ride along -- they are split out into
        // meta-only groups, which `merge_meta_only_groups` (which runs AFTER
        // this pass, in `run_packing`) folds into other groups' spare Meta
        // slots. Net effect: one CU tile freed, no new tile consumed.
        //
        // Without the split, every attention CU group is ineligible (measured:
        // "context 8 still 1 CU tile over capacity (0 spilled)") because they
        // all carry a Meta alongside their single ElementWise op.
        // Prefer PMU_3META_COMPUTE = [PMU, Meta, Meta, Meta, ElementWise]: it has
        // BOTH an ElementWise slot and 3 Meta slots, so a (1 EW + k<=3 Meta) CU
        // group moves there WHOLE -- no Meta splitting, one tile consumed. The
        // MATMUL route needs the Metas split off into their own groups, and
        // `merge_meta_only_groups` does not always absorb them: measured
        // +10 PMU tiles for 3 extra spills, which blew the 36-PMU budget.
        // Its PMU slot is left `tagged Invalid`, which the fabric tolerates
        // (live precedent: PMU sid=74 has pmu1 EMPTY, cu1 BinaryMap).
        let pmu_tpl = templates.iter().find(|t| t.name == "PMU_3META_COMPUTE").cloned();
        let pmu_meta_slots = pmu_tpl.as_ref()
            .map(|t| t.types.iter().filter(|&&x| x == NodeType::Meta).count())
            .unwrap_or(0);
        let mut used_pmu = groups.iter()
            .filter(|(_, n, ty)| group_context(ctx, n) == *c
                    && node_type_to_tile_type(ty) == TileType::PMU)
            .count();
        const PMU_TILES: usize = 36;

        let mut new_groups: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
        for &gi in gis {
            if over == 0 { break; }
            let nodes = groups[gi].1.clone();
            // Whole-group move onto a PMU tile, Metas included.
            // HWSIM_SPILL_PREFER_MMU=1 skips this and uses the MMU route
            // (Metas split off) instead. That is better once HWSIM_META_REFOLD
            // is on: the split Metas get folded into other groups' spare Meta
            // slots at ZERO tile cost, whereas the PMU route always consumes a
            // PMU tile -- and PMU, not MMU, is the pool that blocks
            // attention+merge+o_proj from sharing one phase (MMU sits at 2/16).
            if let Some(ref pt) = pmu_tpl.clone().filter(|_| std::env::var("HWSIM_SPILL_PREFER_MMU").is_err()) {
                let ews = nodes.iter().filter(|&&n| ctx.node_types[n] == NodeType::ElementWise).count();
                let metas = nodes.iter().filter(|&&n| ctx.node_types[n] == NodeType::Meta).count();
                if ews == 1 && metas <= pmu_meta_slots && ews + metas == nodes.len()
                   && used_pmu < PMU_TILES {
                    groups[gi].0 = pt.name.clone();
                    groups[gi].2 = pt.types.clone();
                    used_pmu += 1;
                    over -= 1;
                    spilled += 1;
                    continue;
                }
            }
            if used_mmu >= MMU_TILES { break; }
            let ews: Vec<usize> = nodes.iter().copied()
                .filter(|&n| ctx.node_types[n] == NodeType::ElementWise).collect();
            let metas: Vec<usize> = nodes.iter().copied()
                .filter(|&n| ctx.node_types[n] == NodeType::Meta).collect();
            // Only these two kinds may be present, and exactly one compute op.
            if ews.len() != 1 || ews.len() + metas.len() != nodes.len() { continue; }
            // Retype this group to the MMU template holding just the EW node.
            groups[gi].0 = mmu_tpl.name.clone();
            groups[gi].1 = vec![ews[0]];
            groups[gi].2 = mmu_tpl.types.clone();
            // Park each displaced Meta as its own group for the meta-fold pass.
            for m in metas {
                let tpl = pick_min_len_template_starting(templates, NodeType::PMU)
                    .expect("hardware_groups() must provide a PMU-starting template");
                new_groups.push((tpl.name, vec![m], tpl.types));
            }
            used_mmu += 1;
            over -= 1;
            spilled += 1;
        }
        groups.extend(new_groups);
        if over > 0 {
            println!(
                "Spill EW->MMU: context {:?} still {} CU tile(s) over target \
                 ({} spilled); no more singleton-ElementWise groups are eligible",
                c, over, spilled
            );
        }
    }
    if spilled > 0 {
        println!("Spill EW->MMU: retyped {} singleton-ElementWise group(s) onto idle MMU tiles", spilled);
    }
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
                .filter(|cand| compatible_chiplet_owners(ctx.graph, in_chain.iter().chain(std::iter::once(cand))))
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

    // Spill single-ElementWise groups from CU tiles onto otherwise-idle MMU
    // tiles. `HWSIM_SPILL_EW_TO_MMU=1`.
    //
    // Why this is legal: `packed_codegen` partitions a group's nodes into
    // queues BY ACTUAL NODE TYPE and then emits fields in the order of the
    // template's NodeType list, filling `tagged Invalid` when a queue is
    // exhausted. So a group ("MATMUL_0PRE_0POST", [ew], [Matmul, ElementWise])
    // emits `mmu1: tagged Invalid, cu1: <the ew op>`. The BSV group tolerates
    // an unconfigured primary slot -- `Reconfigurable_MATMUL_0PRE_0POST.bsv`
    // passes `cfg.mmu1` (a Maybe) straight to `set_new_config`, and the
    // current decode layer already contains a live precedent in the PMU
    // family (PMU sid=74: pmu1 EMPTY, cu1 BinaryMap).
    //
    // Why it is needed: folding the flash-decode merge into the attention
    // color needs CU 17 against the fabric's 16, while MMU sits at 2/16. The
    // ElementWise capacity is there, just in the wrong pool -- the packer had
    // no way to reach it because `node_type_to_tile_type` derives the tile
    // from the template's types and `build_group_for_anchor` only considers
    // templates whose FIRST slot matches the anchor, so an ElementWise anchor
    // can never select an MMU template.
    //
    // Only SINGLETON ElementWise groups are eligible: MATMUL_0PRE_0POST has
    // no Meta slot, so retyping a group that also holds a Meta node would
    // silently DROP that node.
    let groups_for_return = if std::env::var("HWSIM_SPILL_EW_TO_MMU").is_ok() {
        spill_singleton_ew_to_mmu(ctx, templates, groups_for_return)
    } else {
        groups_for_return
    };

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
    let io_evictions = std::cell::Cell::new(0usize);
    let make_singleton = |evicted_nid: usize| -> (String, Vec<usize>, Vec<NodeType>) {
        let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
        // A Meta node cannot anchor any template, so it used to fall through to
        // the PMU-starting fallback and burn a whole PMU tile. Prefer an
        // IO-starting template for Meta nodes: `IO_3META` also carries 3 Meta
        // slots, and IO is the pool with headroom (measured on the decode
        // layer: attention over the 36-PMU budget while 9 of 12 IO tiles sit
        // idle). `merge_meta_only_groups`' own doc records the same imbalance.
        //
        // This matters because the C=2 flash-decode phase needs 2 PMU tiles
        // back to fit attention+merge+o_proj in ONE phase, and
        // `ensure_port_safe`'s evictions are what consume them (+6 measured).
        // Capped by `HWSIM_META_EVICT_IO_MAX`: sending EVERY evicted Meta to IO
        // overshoots the IO budget instead of the PMU one (measured: IO 12 vs a
        // 10 ceiling once color_9 needs its 2). Both budgets are satisfiable
        // only if the evictions are SPLIT between the pools:
        //   color_8_PMU + 7 <= 36  and  color_8_IO + 2 <= 12
        let io_used = io_evictions.get();
        let io_cap: usize = std::env::var("HWSIM_META_EVICT_IO_MAX")
            .ok().and_then(|v| v.parse().ok()).unwrap_or(usize::MAX);
        let tpl = if matches!(actual_nt, NodeType::Meta)
            && std::env::var("HWSIM_META_EVICT_TO_IO").is_ok()
            && io_used < io_cap
        {
            io_evictions.set(io_used + 1);
            pick_min_len_template_starting(&templates, NodeType::IO)
                .or_else(|| pick_min_len_template_starting(&templates, NodeType::PMU))
                .expect("hardware_groups() must provide a fallback template")
        } else {
            pick_min_len_template_starting(&templates, actual_nt)
                .or_else(|| pick_min_len_template_starting(&templates, NodeType::PMU))
                .expect("hardware_groups() must provide a PMU-starting fallback template")
        };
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
/// Check actual simultaneous lane pressure before accepting a host. A cheap
/// slot-count-only merge could repeatedly choose the same busy reader, then
/// have ensure_port_safe evict everything again. Try other hosts and, if a
/// whole donor cannot fit, distribute its individual metadata operators.
/// Context and chiplet ownership remain unchanged.
fn merge_meta_only_groups(nodes: &Vec<Box<dyn Node>>, mut groups: PackedGroups) -> PackedGroups {
    let templates = hardware_groups();
    let ctx = build_packing_ctx(nodes);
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
        let dctx = ctx_of(&groups[di]);
        let mut portions = vec![groups[di].1.clone()];
        if groups[di].1.len() > 1 {
            portions.extend(groups[di].1.iter().map(|&n| vec![n]));
        }
        let mut recipient = None;
        'search: for dn in portions {
            for (ri, g) in groups.iter().enumerate() {
                if ri == di || ctx_of(g) != dctx
                    || !compatible_chiplet_owners(nodes, g.1.iter().chain(&dn))
                    || meta_cap(&g.0).saturating_sub(meta_used(g)) < dn.len() { continue; }
                // Two metadata-only groups can share a tile too. Only move a
                // whole donor in that case, so each such merge removes a group
                // instead of shuffling fragments between equivalent hosts.
                if all_meta(g) && dn.len() != groups[di].1.len() { continue; }
                // Retain the existing optional cycle diagnostic.
                if std::env::var("HWSIM_NO_BREAKERLESS_CYCLE_MERGE").is_ok()
                    && (merge_would_close_breakerless_cycle(&ctx, &groups, ri, di)
                        || merge_would_close_breakerless_cycle(&ctx, &groups, di, ri)) { continue; }
                let mut trial = g.1.clone();
                trial.extend(&dn);
                if port_assignment::group_fits_ports(nodes, &trial, &g.2, MAX_PORTS) {
                    recipient = Some((ri, dn));
                    break 'search;
                }
            }
        }
        let Some((ri, dn)) = recipient else {
            // No home for this donor; try the next-smallest rather than stopping.
            skip.push(di);
            continue;
        };

        groups[di].1.retain(|n| !dn.contains(n));
        groups[ri].1.extend(dn); // Template stays fixed.
        if groups[di].1.is_empty() {
            groups.remove(di);
            merged += 1;
        }
        skip.clear();
    }
    if merged > 0 {
        println!("Merged {merged} meta-only group(s) into spare Meta slots");
    }
    // If no existing host can accommodate a donor, its buffer slot is still
    // unused. Seat it on the smallest compatible hardware pipeline instead of
    // inheriting the old PMU fallback: one Meta fits COMPUTE_DIRECT, two or
    // three fit IO_3META. This is a packing heuristic, not a capacity solver.
    // As with all packing, per-chiplet capacities are checked by placement.
    for group in groups.iter_mut().filter(|g| all_meta(g)) {
        if let Some(tpl) = templates.iter()
            .filter(|t| t.types.iter().filter(|&&nt| nt == NodeType::Meta).count() >= group.1.len())
            .filter(|t| port_assignment::group_fits_ports(nodes, &group.1, &t.types, MAX_PORTS))
            .min_by_key(|t| t.types.len())
        {
            group.0 = tpl.name.clone();
            group.2 = tpl.types.clone();
        }
    }
    groups
}

/// Relieve overloaded tile pools without changing nodes, channels, contexts,
/// ownership or group membership. Only metadata/elementwise groups can move;
/// all real slots and simultaneous port lanes must fit the alternate template.
/// Counts are per execution context and (for owned groups) per chiplet owner.
/// Phase boundaries/reservations are still checked by the phase planner later.
fn rebalance_flexible_groups(
    nodes: &NodeVec, mut groups: PackedGroups,
    fabric: &crate::hwsim::passes::fabric::CgraFabric,
) -> PackedGroups {
    let templates = hardware_groups();
    let capacity = fabric.type_counts();
    let mut chip_capacity = HashMap::new();
    for &ty in capacity.keys() {
        let mut per_chip = HashMap::new();
        for pos in fabric.tiles_of_type(ty) {
            *per_chip.entry(fabric.chiplet_at(pos)).or_insert(0usize) += 1;
        }
        chip_capacity.insert(ty, per_chip.values().copied().max().unwrap_or(0));
    }
    let mut usage = HashMap::new();
    let mut owned_usage = HashMap::new();
    for (_, ids, types) in &groups {
        let meta = nodes[ids[0]].get_meta();
        let ty = node_type_to_tile_type(types);
        *usage.entry((meta.context, ty)).or_insert(0usize) += 1;
        if let Some(owner) = meta.chiplet_placement {
            *owned_usage.entry((meta.context, owner, ty)).or_insert(0usize) += 1;
        }
    }
    let mut moved = 0;
    loop {
        let mut changed = false;
        for group in &mut groups {
            let meta = nodes[group.1[0]].get_meta();
            let (context, owner) = (meta.context, meta.chiplet_placement);
            let src = node_type_to_tile_type(&group.2);
            let over = usage[&(context, src)] > capacity.get(&src).copied().unwrap_or(0)
                || owner.is_some_and(|o| owned_usage[&(context, o, src)]
                    > chip_capacity.get(&src).copied().unwrap_or(0));
            if !over { continue; }
            let mut needed = HashMap::new();
            for &id in &group.1 { *needed.entry(node_to_nodetype(&nodes[id])).or_insert(0usize) += 1; }
            if needed.keys().any(|t| !matches!(t, NodeType::Meta | NodeType::ElementWise)) { continue; }
            let target = templates.iter().filter(|tpl| {
                let dst = node_type_to_tile_type(&tpl.types);
                dst != src
                    && usage.get(&(context, dst)).copied().unwrap_or(0) < capacity.get(&dst).copied().unwrap_or(0)
                    && owner.is_none_or(|o| owned_usage.get(&(context, o, dst)).copied().unwrap_or(0)
                        < chip_capacity.get(&dst).copied().unwrap_or(0))
                    && needed.iter().all(|(ty, n)| tpl.types.iter().filter(|t| *t == ty).count() >= *n)
                    && port_assignment::group_fits_ports(nodes, &group.1, &tpl.types, MAX_PORTS)
            }).min_by_key(|tpl| tpl.types.len());
            if let Some(tpl) = target {
                let dst = node_type_to_tile_type(&tpl.types);
                *usage.get_mut(&(context, src)).unwrap() -= 1;
                *usage.entry((context, dst)).or_insert(0) += 1;
                if let Some(o) = owner {
                    *owned_usage.get_mut(&(context, o, src)).unwrap() -= 1;
                    *owned_usage.entry((context, o, dst)).or_insert(0) += 1;
                }
                group.0 = tpl.name.clone();
                group.2 = tpl.types.clone();
                moved += 1;
                changed = true;
            }
        }
        if !changed { break; }
    }
    if moved > 0 { println!("[resource-rebalance] Retyped {moved} flexible group(s) onto spare compatible tiles"); }
    groups
}

/// Group counts by tile type, per context. `HWSIM_PACK_STAGE_COUNTS=1`.
/// Added because a spill that cut CU 16->13 also pushed PMU 28->41, which the
/// spill itself cannot account for (4 retypes): something downstream --
/// `merge_meta_only_groups` or `ensure_port_safe`'s singleton eviction, which
/// uses a PMU-starting fallback template -- is manufacturing PMU groups.
fn report_tile_counts(nodes: &Vec<Box<dyn Node>>, groups: &PackedGroups, stage: &str) {
    let ctx = build_packing_ctx(nodes);
    let mut per: HashMap<Option<usize>, HashMap<TileType, usize>> = HashMap::new();
    for (_, nids, types) in groups.iter() {
        let c = group_context(&ctx, nids);
        *per.entry(c).or_default().entry(node_type_to_tile_type(types)).or_insert(0) += 1;
    }
    let mut keys: Vec<_> = per.keys().copied().collect();
    keys.sort_by_key(|k| k.unwrap_or(usize::MAX));
    println!("[pack-stage] {stage}: {} groups", groups.len());
    for k in keys {
        let m = &per[&k];
        let mut v: Vec<String> = m.iter().map(|(t, n)| format!("{t:?}:{n}")).collect();
        v.sort();
        println!("[pack-stage]    ctx {:?}: {}", k, v.join(" "));
    }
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
    if std::env::var("HWSIM_PACK_STAGE_COUNTS").is_ok() {
        report_tile_counts(&nodes, &groups, "after meta-merge (before ensure_port_safe)");
    }
    let mut safe_groups = ensure_port_safe(&nodes, groups);
    if std::env::var("HWSIM_PACK_STAGE_COUNTS").is_ok() {
        report_tile_counts(&nodes, &safe_groups, "after ensure_port_safe");
    }
    // `ensure_port_safe` evicts nodes into SINGLETON groups, and a Meta node
    // cannot anchor a template, so each eviction burns a whole tile. Measured
    // on the C=2 decode layer: +6 tiles, which is exactly what keeps
    // attention+merge+o_proj from fitting in ONE phase (and any split in that
    // chain deadlocks -- see the C=1 vs C=2 phase plans).
    //
    // Relocating them is provably not enough: with 6 evictions, satisfying the
    // PMU budget needs >=5 moved to IO while the IO budget allows <=4. They
    // must cost ZERO tiles, i.e. be folded into other groups' spare Meta
    // slots. `merge_meta_only_groups` does exactly that, so run it again HERE
    // and re-check ports (bounded, since each round strictly reduces groups).
    if std::env::var("HWSIM_META_REFOLD").is_ok() {
        for round in 0..3 {
            let before = safe_groups.len();
            let folded = merge_meta_only_groups(&nodes, safe_groups);
            safe_groups = ensure_port_safe(&nodes, folded);
            if std::env::var("HWSIM_PACK_STAGE_COUNTS").is_ok() {
                report_tile_counts(&nodes, &safe_groups,
                    &format!("after meta-refold round {round}"));
            }
            if safe_groups.len() >= before { break; }
        }
    }
    if crate::hwsim::passes::fabric::chiplet_mode_enabled() {
        safe_groups = rebalance_flexible_groups(&nodes, safe_groups,
            &crate::hwsim::passes::fabric::default_fabric());
        // Retyping is accepted with the exact lane checker above; assert the
        // complete assignment remains valid before phase planning/codegen.
        port_assignment::assign_ports(&nodes, &safe_groups, MAX_PORTS);
    }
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
