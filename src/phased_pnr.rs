//! Phased PnR: serial-fabric execution driven by `ProgramGraph.phases`.
//!
//! The pipeline is the same as monolithic PnR (load → boundary fixups →
//! downtile → cleanup passes → pack → place → codegen), with one extra step:
//! the placer is invoked per phase, with carry-over groups (data that lives
//! into a later phase) reserved on the fabric so later phases can't trample
//! them. Tile capacity is sized to `max(phase_demand)` so the same physical
//! fabric hosts every phase under serial reconfiguration.
//!
//! Public entry point:
//!
//!   * [`read_phases_from_pb`] — decode `ProgramGraph.phases` into [`PhaseSpec`]s.
//!   * [`run_phased_placement`] — full phased pipeline: load → … → codegen.
//!   * [`ensure_port_safe`] — shared port-degree-respecting group splitter
//!     (also used by the monolithic binary).
//!
//! Helpers that mutate the pre-downtile graph at phase boundaries
//! (`push_straddling_*`, `insert_rank3_bufferize_at_phase_boundaries`) are
//! exposed because callers occasionally need to compose them differently
//! (e.g. before injecting AW/AR memory cuts in tests).

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::dot::graph_dot::DotGenerator;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass,
    downtiler::Downtiler,
    eager_merge_to_tree::EagerMergeToTreePass,
    eliminate_singleton_broadcast::EliminateSingletonBroadcastPass,
    exp_silu_pass::SiluToExpPass,
    exp_taylor_pass::ExpToTaylorPass,
    expand_systolic_array::ExpandSystolicArrayPass,
    nodetype::NodeType,
    packed_packing::node_to_nodetype,
    partition_to_tree::PartitionToTreePass,
    placer::{self, TileType},
    port_assignment,
    reassemble_to_tree::ReassembleToTreePass,
};
use crate::proto_driver::proto_headers::step_perf_ir_proto::ProgramGraph;
use crate::simple_step_perf_parser::{
    load_graph_before_downtile_with_groups_and_options, run_bluespec_codegen, run_packing,
    GraphLoadOptions, PackedGroups,
};

const MAX_PORTS: u32 = 4;

// ============================== Phase specs ==============================

/// One execution phase, parsed from `ProgramGraph.phases`. `group_ids`
/// is left as a `Vec<u32>` so callers can later merge several `group_id`s
/// into one phase (e.g. legacy multi-context graphs); currently the
/// protobuf emits exactly one `group_id` per phase.
#[derive(Debug, Clone)]
pub struct PhaseSpec {
    pub name: String,
    pub group_ids: Vec<u32>,
}

/// Decode `pb_file` and return its phases in declaration order. Returns
/// an empty `Vec` when the protobuf has no `phases` field set (monolithic).
pub fn read_phases_from_pb(pb_file: &str) -> Vec<PhaseSpec> {
    use prost::Message;
    let bytes = std::fs::read(pb_file)
        .unwrap_or_else(|e| panic!("read {pb_file}: {e}"));
    let pg = ProgramGraph::decode(bytes.as_slice())
        .unwrap_or_else(|e| panic!("decode {pb_file}: {e}"));
    pg.phases
        .iter()
        .map(|p| PhaseSpec {
            name: p.name.clone(),
            group_ids: vec![p.group_id],
        })
        .collect()
}

/// Internal: convert `&[PhaseSpec]` into the `(&str, Vec<usize>)` shape
/// used by the boundary-fixup helpers (they predate `PhaseSpec`).
fn phases_as_pairs(phases: &[PhaseSpec]) -> Vec<(&str, Vec<usize>)> {
    phases
        .iter()
        .map(|p| (p.name.as_str(), p.group_ids.iter().map(|&g| g as usize).collect()))
        .collect()
}

// ============================ Context coloring ===========================

/// Stamp every node with a context (group id). Nodes synthesized by passes
/// (which inherit no explicit `group_id`) get colored by BFS from already
/// colored predecessors. Also assigns each node a unique `placement_group`.
pub fn apply_protobuf_colors(
    nodes: &mut [Box<dyn Node>],
    _op_groups: &HashMap<u32, u32>,
) {
    propagate_contexts(nodes);
    for (idx, node) in nodes.iter_mut().enumerate() {
        node.get_meta_mut().placement_group = Some(idx);
    }
}

/// BFS-propagate `meta.context` from already-colored nodes to uncolored
/// ones via predecessor edges.
pub fn propagate_contexts(nodes: &mut [Box<dyn Node>]) {
    let n = nodes.len();
    let mut context: Vec<Option<usize>> = vec![None; n];

    for (idx, node) in nodes.iter().enumerate() {
        context[idx] = node.get_meta().context;
    }

    let mut channel_to_producer: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            channel_to_producer.insert(ch, idx);
        }
    }

    let mut changed = true;
    while changed {
        changed = false;
        for idx in 0..n {
            if context[idx].is_some() {
                continue;
            }
            for ch in nodes[idx].get_inputs() {
                if let Some(&pred) = channel_to_producer.get(&ch) {
                    if let Some(c) = context[pred] {
                        context[idx] = Some(c);
                        changed = true;
                        break;
                    }
                }
            }
        }
    }

    for (idx, node) in nodes.iter_mut().enumerate() {
        node.get_meta_mut().context = Some(context[idx].unwrap_or(0));
    }
}

// ===================== Phase-boundary fixups (pre-downtile) ==============

/// Reassign Bufferize nodes whose only consumers live in a different phase
/// into the consumer's phase. Without this fixup, the bufferize sits on the
/// producer's side of the boundary and creates a back-edge from the
/// consumer phase to the producer phase.
pub fn push_straddling_bufferize_to_consumer(
    graph: &mut Vec<Box<dyn Node>>,
    phases: &[(&str, Vec<usize>)],
) {
    use crate::hwsim::graph::nodes::Bufferize;
    use crate::hwsim::passes::downtiler::compute_token_channels;

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (pi, (_, ctxs)) in phases.iter().enumerate() {
        for &c in ctxs {
            ctx_to_phase.insert(c, pi);
        }
    }

    let token_chs = compute_token_channels(graph.as_slice());

    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in graph.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }

    let mut reassignments: Vec<(usize, usize)> = Vec::new();

    for (buf_idx, node) in graph.iter().enumerate() {
        let buf = match node.as_any().downcast_ref::<Bufferize>() {
            Some(b) => b,
            None => continue,
        };
        let buf_ctx = node.get_meta().context.unwrap_or(0);
        let buf_phase = ctx_to_phase.get(&buf_ctx).copied().unwrap_or(usize::MAX);
        if buf_phase == usize::MAX {
            continue;
        }

        let mut consumer_ctx = None;
        for ch in &buf.data_outputs {
            if let Some(&cidx) = ch_to_consumer.get(ch) {
                let cctx = graph[cidx].get_meta().context.unwrap_or(0);
                let cphase = ctx_to_phase.get(&cctx).copied().unwrap_or(usize::MAX);
                if cphase != buf_phase && cphase != usize::MAX {
                    consumer_ctx = Some(cctx);
                    break;
                }
            }
        }

        let target_ctx = match consumer_ctx {
            Some(c) => c,
            None => continue,
        };

        reassignments.push((buf_idx, target_ctx));

        let mut queue: Vec<ChannelID> = buf.token_outputs.clone();
        let mut visited: HashSet<usize> = HashSet::new();
        while let Some(ch) = queue.pop() {
            if !token_chs.contains(&ch) {
                continue;
            }
            if let Some(&cidx) = ch_to_consumer.get(&ch) {
                if !visited.insert(cidx) {
                    continue;
                }
                if graph[cidx].as_any().downcast_ref::<Bufferize>().is_some() {
                    continue;
                }
                reassignments.push((cidx, target_ctx));
                for out_ch in graph[cidx].get_outputs() {
                    queue.push(out_ch);
                }
            }
        }
    }

    for (idx, new_ctx) in reassignments {
        graph[idx].get_meta_mut().context = Some(new_ctx);
    }
}

/// Push Broadcast nodes whose *all* output consumers now live in a single
/// different phase into that consumer phase. Must run AFTER
/// [`push_straddling_bufferize_to_consumer`] so Bufferize relocation has
/// already settled.
pub fn push_straddling_broadcast_to_consumer(
    graph: &mut Vec<Box<dyn Node>>,
    phases: &[(&str, Vec<usize>)],
) {
    use crate::hwsim::graph::nodes::Broadcast;

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (pi, (_, ctxs)) in phases.iter().enumerate() {
        for &c in ctxs {
            ctx_to_phase.insert(c, pi);
        }
    }

    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in graph.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }

    let mut reassignments: Vec<(usize, usize)> = Vec::new();

    for (idx, node) in graph.iter().enumerate() {
        if node.as_any().downcast_ref::<Broadcast>().is_none() {
            continue;
        }
        let bctx = node.get_meta().context.unwrap_or(0);
        let bphase = ctx_to_phase.get(&bctx).copied().unwrap_or(usize::MAX);
        if bphase == usize::MAX {
            continue;
        }

        let mut target_ctx: Option<usize> = None;
        let mut all_same = true;
        for ch in node.get_outputs() {
            if let Some(&cidx) = ch_to_consumer.get(&ch) {
                let cctx = graph[cidx].get_meta().context.unwrap_or(0);
                let cphase = ctx_to_phase.get(&cctx).copied().unwrap_or(usize::MAX);
                if cphase == bphase {
                    all_same = false;
                    break;
                }
                match target_ctx {
                    None => target_ctx = Some(cctx),
                    Some(prev) if ctx_to_phase.get(&prev) != ctx_to_phase.get(&cctx) => {
                        all_same = false;
                        break;
                    }
                    _ => {
                        target_ctx = Some(cctx);
                    }
                }
            }
        }

        if all_same {
            if let Some(tc) = target_ctx {
                reassignments.push((idx, tc));
            }
        }
    }

    for (idx, new_ctx) in reassignments {
        graph[idx].get_meta_mut().context = Some(new_ctx);
    }
}

/// Insert a rank-3 Bufferize (with token loop) on every cross-phase data
/// edge. Each insertion creates a Bufferize on the producer side that
/// stages data into the consumer's phase. Must run AFTER the *push*
/// fixups and BEFORE downtiling.
///
/// Returns the number of cross-phase edges rewritten.
pub fn insert_rank3_bufferize_at_phase_boundaries(
    graph: &mut Vec<Box<dyn Node>>,
    phases: &[(&str, Vec<usize>)],
) -> usize {
    use crate::hwsim::graph::nodes::{next_id, Bufferize};
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::passes::downtiler::{compute_select_channels, compute_token_channels};

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (pi, (_, ctxs)) in phases.iter().enumerate() {
        for &c in ctxs {
            ctx_to_phase.insert(c, pi);
        }
    }

    let token_chs = compute_token_channels(graph.as_slice());
    let select_chs = compute_select_channels(graph.as_slice());

    let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, node) in graph.iter().enumerate() {
        for ch in node.get_outputs() {
            ch_to_prod.insert(ch, idx);
        }
    }

    let mut cross_edges: Vec<(ChannelID, usize, usize)> = Vec::new();
    for (cons_idx, node) in graph.iter().enumerate() {
        let cons_ctx = node.get_meta().context.unwrap_or(0);
        let cons_phase = ctx_to_phase.get(&cons_ctx).copied().unwrap_or(usize::MAX);
        for ch in node.get_inputs() {
            if token_chs.contains(&ch) {
                continue;
            }
            if let Some(&prod_idx) = ch_to_prod.get(&ch) {
                let prod_ctx = graph[prod_idx].get_meta().context.unwrap_or(0);
                let prod_phase = ctx_to_phase.get(&prod_ctx).copied().unwrap_or(usize::MAX);
                if prod_phase != cons_phase
                    && prod_phase != usize::MAX
                    && cons_phase != usize::MAX
                {
                    cross_edges.push((ch, prod_idx, cons_idx));
                }
            }
        }
    }

    let n = cross_edges.len();
    let mut insertions: Vec<(usize, Box<dyn Node>)> = Vec::new();

    for (ch, prod_idx, cons_idx) in &cross_edges {
        let prod_ctx = graph[*prod_idx].get_meta().context.unwrap_or(0);
        let tile_size = graph[*prod_idx]
            .get_tile_size()
            .or_else(|| graph[*cons_idx].get_tile_size())
            .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

        let data_out = ChannelID::new();
        let tok_loop = ChannelID::new();

        let is_select = select_chs.contains(ch);
        // Downtiler::visit_bufferize unconditionally bumps every Bufferize rank
        // by +2 (the two physical tile dims). Insert one rank lower here so the
        // post-downtile staging buffer lands at rank 4 (not 5); a rank-5 drain
        // (st >= 5) is too deep for the cross-phase data and never fires,
        // wedging the phase-1 -> phase-2 handoff.
        let rank = if is_select { 1 } else { 2 };

        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![*ch],
            vec![tok_loop],
            vec![tok_loop],
            vec![data_out],
            rank,
            vec![],
            false,
            None,
            next_id(),
            tile_size,
        );
        buf.evict_priority = Some(3 + 2);
        buf.meta.context = Some(prod_ctx);
        buf.meta.out_shape = graph[*prod_idx].get_meta().out_shape.clone();

        graph[*cons_idx].rewrite_source(*ch, vec![data_out]);

        insertions.push((*prod_idx + 1, Box::new(buf)));
    }

    insertions.sort_by(|a, b| b.0.cmp(&a.0));
    for (idx, node) in insertions {
        graph.insert(idx, node);
    }
    n
}

// ============================ Port-safe groups ===========================

/// Iteratively trim packed groups until every group's cross-group fan-in
/// and fan-out fit within [`MAX_PORTS`]. Adjacent Meta singletons are
/// re-merged into a PMU host group.
pub fn ensure_port_safe(nodes: &Vec<Box<dyn Node>>, mut groups: PackedGroups) -> PackedGroups {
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
                            let nids = &mut groups[gid].1;
                            let evicted_nid = nids.pop().unwrap();
                            let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                            let singleton = if matches!(actual_nt, NodeType::Meta) {
                                (
                                    "PMU_3META_COMPUTE".to_string(),
                                    vec![evicted_nid],
                                    vec![
                                        NodeType::PMU,
                                        NodeType::Meta,
                                        NodeType::Meta,
                                        NodeType::Meta,
                                        NodeType::ElementWise,
                                    ],
                                )
                            } else {
                                (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                            };
                            groups.push(singleton);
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
                    let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                    let singleton = if matches!(actual_nt, NodeType::Meta) {
                        (
                            "PMU_3META_COMPUTE".to_string(),
                            vec![evicted_nid],
                            vec![
                                NodeType::PMU,
                                NodeType::Meta,
                                NodeType::Meta,
                                NodeType::Meta,
                                NodeType::ElementWise,
                            ],
                        )
                    } else {
                        (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                    };
                    groups.push(singleton);
                    changed = true;
                }
            }
        }
        if !changed {
            return groups;
        }
    }
}

// ============================ Phased pipeline ============================

/// Run the full phased PnR pipeline on `pb_file`:
///
/// 1. Load + color nodes by `group_id`.
/// 2. Re-home Bufferize/Broadcast that straddle phase boundaries.
/// 3. Insert a rank-3 Bufferize on every remaining cross-phase data edge.
/// 4. Downtile + tree/cleanup passes.
/// 5. Pack + port-safe split.
/// 6. Per-phase placement with carry-over groups reserved on the fabric.
/// 7. Single Bluespec codegen using the combined per-phase placement.
///
/// `out_dir` receives `graph_*.dot`, per-phase placement PDFs, and
/// `PackedConfigs.bsv` (same layout as the monolithic binary).
pub fn run_phased_placement(
    pb_file: &str,
    par_factor: Option<usize>,
    phases: &[PhaseSpec],
    options: GraphLoadOptions,
    out_dir: &str,
    check_fabric_only: bool,
    skip_fabric_capacity_check: bool,
) {
    assert!(!phases.is_empty(), "run_phased_placement called with empty phases");
    let hardware_tile_size = 16;
    let output_name = format!("{out_dir}/graph");
    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    let par_label = match par_factor {
        Some(pf) => format!("{pf} (uniform override)"),
        None => "per-node (from protobuf)".to_string(),
    };
    println!("\n========================================");
    println!(
        "Phased PnR: {pb_file}  par_factor={par_label}  phases={:?}",
        phases.iter().map(|p| &p.name).collect::<Vec<_>>()
    );
    println!("========================================");

    let phase_pairs = phases_as_pairs(phases);

    let (mut nodes, op_groups) =
        load_graph_before_downtile_with_groups_and_options(pb_file, options);
    apply_protobuf_colors(&mut nodes, &op_groups);

    push_straddling_bufferize_to_consumer(&mut nodes, &phase_pairs);
    push_straddling_broadcast_to_consumer(&mut nodes, &phase_pairs);
    let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, &phase_pairs);
    println!(
        "Inserted {n_r3} rank-3 Bufferize nodes at phase boundaries (pre-downtile)"
    );

    // With a uniform override every node gets the same factor; otherwise
    // honor the per-node `parallel_factor` from the protobuf (same as the
    // dfsim path), so Parallelize/Deparallelize adapters appear at
    // parallelism boundaries.
    let mut graph = match par_factor {
        Some(pf) => Downtiler::downtile(nodes, hardware_tile_size, pf),
        None => Downtiler::downtile_heterogeneous(nodes, hardware_tile_size),
    };
    graph = SiluToExpPass::run(graph);
    graph = ExpToTaylorPass::run(graph);
    let max_fan = 3;
    graph = PartitionToTreePass::run(graph, max_fan);
    graph = ReassembleToTreePass::run(graph, max_fan);
    graph = EagerMergeToTreePass::run(graph, 2);
    graph = BroadcastToTreePass::run(graph, max_fan);
    // See the identical call in `bin/pnr.rs`'s monolithic path: a Broadcast
    // that ends up with <= 1 live consumer after the tree passes above is
    // pure overhead on real hardware (mkBroadcast waits for ALL active
    // ports before accepting new input) for zero semantic benefit, so
    // collapse it and rewire its sole consumer straight to the producer.
    graph = EliminateSingletonBroadcastPass::run(graph);

    propagate_contexts(&mut graph);
    println!("Post-passes: {} nodes", graph.len());

    // Pre-pack fabric capacity check: prove every phase fits on the fabric
    // (with cross-phase carryover) before we spend time on packing /
    // annealing. Fail fast if the demand exceeds supply.
    if skip_fabric_capacity_check {
        println!("Skipping FabricCapacityCheck (--skip-fabric-capacity-check).");
    } else {
        let fabric_ref = placer::default_fabric();
        match crate::hwsim::passes::fabric_capacity_check::FabricCapacityCheck::run_from_default_csv(
            &graph, &fabric_ref, phases,
        ) {
            Ok(report) => report.print_summary(),
            Err(report) => {
                report.print_summary();
                eprintln!(
                    "FabricCapacityCheck FAILED in phased mode: {} tile-type shortage(s)",
                    report.shortages.len()
                );
                std::process::exit(1);
            }
        }
    }
    if check_fabric_only {
        println!("--check-fabric-only set; stopping after capacity check.");
        return;
    }

    {
        let downtiled_dot = format!("{out_dir}/graph_downtiled.dot");
        DotGenerator::write_dot_graph(&graph, None, &downtiled_dot, false);
        println!("Wrote downtiled graph → {downtiled_dot}");
    }

    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes before
    // packing + BSV codegen (mirrors the monolithic path in pnr.rs:228).
    // Must run AFTER propagate_contexts (so phase tags carry through) and
    // AFTER any prepack_df_sim hook (which expects SystolicArray, not MatmulT).
    let graph = ExpandSystolicArrayPass::run(graph);

    let (all_nodes, packed_groups) = run_packing(graph);
    let n_packed = packed_groups.len();
    let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
    println!(
        "Groups after port-safe splitting: {} (was {n_packed})",
        safe_packed.len()
    );

    if std::env::var_os("HWSIM_DEBUG_GROUPS").is_some() {
        for (gi, (name, node_ids, nts)) in safe_packed.iter().enumerate() {
            if placer::node_type_to_tile_type(nts) == placer::TileType::PMU {
                let ctx = node_ids.iter()
                    .filter_map(|&nid| all_nodes[nid].get_meta().context)
                    .next()
                    .unwrap_or(0);
                let labels: Vec<String> = node_ids.iter()
                    .map(|&nid| {
                        let dbg = format!("{:?}", all_nodes[nid]);
                        let kind = dbg.split([' ', '{']).next().unwrap_or("?").to_string();
                        format!("{}#{}", kind, all_nodes[nid].get_id())
                    })
                    .collect();
                println!("  PMU group {gi} ctx={ctx} ({name}): {:?}", labels);
            }
        }
    }

    let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

    let group_ctxs: Vec<usize> = safe_packed
        .iter()
        .map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        })
        .collect();

    let group_context_map: HashMap<usize, usize> =
        group_ctxs.iter().enumerate().map(|(gid, &ctx)| (gid, ctx)).collect();

    let cross_blocked =
        placer::detect_cross_context_blocking(&all_nodes, &safe_packed, &group_context_map);

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (phase_idx, ph) in phases.iter().enumerate() {
        for &g in &ph.group_ids {
            ctx_to_phase.insert(g as usize, phase_idx);
        }
    }

    let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (&gid, blocked_ctxs) in &cross_blocked {
        let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
        for &bctx in blocked_ctxs {
            if let Some(&bphase) = ctx_to_phase.get(&bctx) {
                if Some(bphase) != home_phase {
                    blocked_in_phase.entry(gid).or_default().insert(bphase);
                }
            }
        }
    }

    let fabric = placer::default_fabric();

    // Pre-place backward-blocking groups (home phase runs after the phase
    // they block into). Reserve a tile of the correct type so every phase
    // can honor the reservation.
    let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();
    let mut pre_placed: HashSet<usize> = HashSet::new();
    {
        let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
        for r in 0..fabric.rows() {
            for c in 0..fabric.cols() {
                let ty = fabric.tile_type_at(r, c);
                if ty != TileType::Reserved {
                    tiles_by_type.entry(ty).or_default().push((r, c));
                }
            }
        }
        let mut used_positions: HashSet<(usize, usize)> = HashSet::new();

        let mut backward_groups: Vec<usize> = blocked_in_phase
            .iter()
            .filter(|(&gid, phs)| {
                let home_pi =
                    ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                phs.iter().any(|&bpi| bpi < home_pi)
            })
            .map(|(&gid, _)| gid)
            .collect();
        backward_groups.sort_unstable();

        for &gid in &backward_groups {
            let ty = groups[gid].tile_type;
            let avail = tiles_by_type.get(&ty).expect("no tiles of required type");
            let pos = avail
                .iter()
                .find(|&&p| !used_positions.contains(&p))
                .expect("ran out of tiles for backward-blocking group");
            used_positions.insert(*pos);
            placed_positions.insert(gid, *pos);
            pre_placed.insert(gid);
        }
    }

    // Per-phase annealer runs
    for (phase_idx, ph) in phases.iter().enumerate() {
        let phase_name = ph.name.as_str();
        let ctx_set: HashSet<usize> = ph.group_ids.iter().map(|&g| g as usize).collect();

        let native_indices: Vec<usize> = group_ctxs
            .iter()
            .enumerate()
            .filter(|(_, &c)| ctx_set.contains(&c))
            .map(|(i, _)| i)
            .collect();

        let carryover_indices: Vec<usize> = blocked_in_phase
            .iter()
            .filter(|(_, phs)| phs.contains(&phase_idx))
            .map(|(&gid, _)| gid)
            .filter(|gid| !native_indices.contains(gid))
            .collect();

        if native_indices.is_empty() {
            println!("Phase '{phase_name}': no native groups, skipping");
            continue;
        }

        let mut phase_fabric = fabric.clone();
        let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();

        for &old_id in &carryover_indices {
            if let Some(&(r, c)) = placed_positions.get(&old_id) {
                let orig_ty = phase_fabric.grid[r][c];
                if orig_ty != TileType::Reserved {
                    phase_fabric.grid[r][c] = TileType::Reserved;
                    reserved_positions.push((r, c, orig_ty));
                }
            }
        }

        for &gid in &pre_placed {
            let dominated = native_indices.contains(&gid)
                || blocked_in_phase.get(&gid).map_or(false, |phs| phs.contains(&phase_idx));
            if !dominated {
                continue;
            }
            if let Some(&(r, c)) = placed_positions.get(&gid) {
                let orig_ty = phase_fabric.grid[r][c];
                if orig_ty != TileType::Reserved {
                    phase_fabric.grid[r][c] = TileType::Reserved;
                    reserved_positions.push((r, c, orig_ty));
                }
            }
        }

        let annealer_indices: Vec<usize> = native_indices
            .iter()
            .filter(|gid| !pre_placed.contains(gid))
            .copied()
            .collect();

        let old_to_new: HashMap<usize, usize> = annealer_indices
            .iter()
            .enumerate()
            .map(|(new_id, &old_id)| (old_id, new_id))
            .collect();

        let phase_groups: Vec<placer::GroupInfo> = annealer_indices
            .iter()
            .enumerate()
            .map(|(new_id, &old_id)| placer::GroupInfo {
                id: new_id,
                tile_type: groups[old_id].tile_type,
            })
            .collect();

        let phase_connections: Vec<placer::Connection> = connections
            .iter()
            .filter_map(|c| {
                if let (Some(&src), Some(&dst)) =
                    (old_to_new.get(&c.src), old_to_new.get(&c.dst))
                {
                    Some(placer::Connection { src, dst, weight: c.weight })
                } else {
                    None
                }
            })
            .collect();

        {
            let mut per_type: HashMap<placer::TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *per_type.entry(g.tile_type).or_default() += 1;
            }
            let mut reserved_per_type: HashMap<placer::TileType, usize> = HashMap::new();
            for &(_, _, ty) in &reserved_positions {
                *reserved_per_type.entry(ty).or_default() += 1;
            }
            println!(
                "Phase '{phase_name}' (ctxs {:?}): {} native, {} carry-over reserved; native per type: {:?}; reserved per type: {:?}",
                ctx_set,
                native_indices.len(),
                reserved_positions.len(),
                per_type,
                reserved_per_type
            );
        }

        let output_name_phase = format!("{out_dir}/graph_phase_{phase_name}");

        let cluster_membership = placer::single_cluster(&phase_groups);
        let problem = placer::PlacementProblem {
            fabric: phase_fabric.clone(),
            groups: phase_groups.clone(),
            connections: phase_connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let config = placer::AnnealConfig {
            fixed_fabric: true,
            ..Default::default()
        };
        let result = placer::anneal_with_config(&problem, &config);

        result.write_dot_files(&format!("{output_name_phase}_placement"), &problem);
        result.print_ascii(&phase_fabric, &phase_groups);

        for &old_id in &annealer_indices {
            let new_id = old_to_new[&old_id];
            if let Some(&pos) = result.state.pos.get(&new_id) {
                placed_positions.insert(old_id, pos);
            }
        }

        println!("Phase '{phase_name}' final cost: {:.2}", result.cost);
    }

    println!("\n--- Bluespec codegen (full graph, combined placement) ---");
    let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        run_bluespec_codegen(
            &output_name,
            hardware_tile_size,
            &all_nodes,
            &safe_packed,
            Some(&placed_positions),
        );
    }));
    match codegen_result {
        Ok(_) => println!("Codegen: PackedConfigs.bsv written to {out_dir}/"),
        Err(e) => eprintln!("Codegen failed (non-fatal): {:?}", e),
    }

    // Suppress "unused" warnings for fields read above when feature-gated paths shrink.
    let _ = phase_pairs;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto_driver::proto_headers::step_perf_ir_proto::{Phase, ProgramGraph};
    use prost::Message;
    use std::path::PathBuf;

    fn write_temp_pb(pg: &ProgramGraph, name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "hwsim_phase_test_{}_{}",
            std::process::id(),
            name
        ));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let path = dir.join(format!("{name}.pb"));
        std::fs::write(&path, pg.encode_to_vec()).expect("write pb");
        path
    }

    #[test]
    fn read_phases_from_pb_decodes_phases_field() {
        let mut pg = ProgramGraph::default();
        pg.phases.push(Phase {
            group_id: 1,
            name: "lin1".into(),
        });
        pg.phases.push(Phase {
            group_id: 2,
            name: "lin2".into(),
        });

        let path = write_temp_pb(&pg, "two_phase");
        let specs = read_phases_from_pb(path.to_str().expect("utf-8 path"));

        assert_eq!(specs.len(), 2);
        assert_eq!(specs[0].name, "lin1");
        assert_eq!(specs[0].group_ids, vec![1]);
        assert_eq!(specs[1].name, "lin2");
        assert_eq!(specs[1].group_ids, vec![2]);
    }

    #[test]
    fn read_phases_from_pb_empty_when_unset() {
        let pg = ProgramGraph::default();
        let path = write_temp_pb(&pg, "monolithic");
        let specs = read_phases_from_pb(path.to_str().expect("utf-8 path"));
        assert!(specs.is_empty());
    }

    /// End-to-end: protobuf emitted by `sim.serialize(..., phases=PHASE_NAMES)`.
    #[test]
    fn read_phases_from_serialized_example_pb() {
        let pb = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(
            "../example/out/tiny_phased_double_linear/step/tiny_phased_double_linear.pb",
        );
        if !pb.exists() {
            eprintln!(
                "skip read_phases_from_serialized_example_pb: build with \
                 `python3 scripts/run_flow.py tiny_phased_double_linear -c` first"
            );
            return;
        }

        let specs = read_phases_from_pb(pb.to_str().expect("utf-8 path"));
        assert_eq!(specs.len(), 2);
        assert_eq!(specs[0].name, "lin1");
        assert_eq!(specs[0].group_ids, vec![1]);
        assert_eq!(specs[1].name, "lin2");
        assert_eq!(specs[1].group_ids, vec![2]);
    }
}
