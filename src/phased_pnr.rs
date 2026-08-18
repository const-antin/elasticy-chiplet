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
//!   * [`run_phased_placement`] — full phased pipeline for a declared phase
//!     list: load → … → codegen.
//!   * [`derive_phases_from_color_dag`] + [`phase_concat`] +
//!     [`place_packed_phases`] — the auto-split equivalent for programs with
//!     no declared phases: derive phases from the graph's own cross-context
//!     DAG, greedily merge adjacent phases that still fit (using real
//!     packed-group demand), then place that *same* [`PackedPhaseGraph`] --
//!     deliberately not `run_phased_placement(pb_file, ...)`, which would
//!     re-pack from scratch and could place a different set of groups than
//!     the merge decision was based on.
//!   * [`ensure_port_safe`] — shared port-degree-respecting group splitter
//!     (also used by the monolithic binary).

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::dot::graph_dot::DotGenerator;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::{
    binarymap_to_append::BinaryMapToAppendPass,
    broadcast_to_tree::BroadcastToTreePass,
    contract_kv_cache::{ContractKvReads, ContractKvWrites},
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
    push_transpose::PushTranspose,
    reassemble_to_tree::ReassembleToTreePass,
};
use crate::proto_driver::proto_headers::step_perf_ir_proto::ProgramGraph;
use crate::simple_step_perf_parser::{
    load_graph_before_downtile_with_groups_and_options, run_bluespec_codegen, run_packing,
    write_packing_dot, write_packing_summary, GraphLoadOptions, PackedGroups,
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

// ==================== Auto-derived phases (color DAG) ====================
//
// Fallback for programs that don't declare `ProgramGraph.phases`: derive a
// phase order directly from the graph's own cross-`group_id` ("color")
// blocking structure, so a too-big-for-one-phase program can still be
// placed via [`run_phased_placement`] instead of failing outright. See
// `pnr.rs`'s monolithic capacity-check failure branch for the caller.

/// Topologically sort a directed graph of "colors" (contexts) using Kahn's
/// algorithm, breaking ties among simultaneously-ready colors by ascending
/// color id so the result is deterministic — a DAG generally has many valid
/// linear extensions, and non-deterministic output would be a bad property
/// for a research artifact.
///
/// Panics if `color_edges` isn't actually acyclic (some colors never become
/// ready), naming the stuck colors and one example edge between them.
fn topological_color_order(
    all_colors: &HashSet<usize>,
    color_edges: &HashMap<usize, HashSet<usize>>,
) -> Vec<usize> {
    use std::collections::BTreeSet;

    for (&src, dsts) in color_edges {
        assert!(
            all_colors.contains(&src),
            "topological_color_order: color_edges references color {src} not present in all_colors"
        );
        for &dst in dsts {
            assert!(
                all_colors.contains(&dst),
                "topological_color_order: color_edges references color {dst} not present in all_colors"
            );
        }
    }

    let mut in_degree: HashMap<usize, usize> = all_colors.iter().map(|&c| (c, 0)).collect();
    for dsts in color_edges.values() {
        for &dst in dsts {
            *in_degree.entry(dst).or_insert(0) += 1;
        }
    }

    let mut ready: BTreeSet<usize> = in_degree.iter()
        .filter(|(_, &deg)| deg == 0)
        .map(|(&c, _)| c)
        .collect();

    let mut order: Vec<usize> = Vec::new();
    while let Some(&color) = ready.iter().next() {
        ready.remove(&color);
        order.push(color);
        if let Some(dsts) = color_edges.get(&color) {
            let mut sorted_dsts: Vec<usize> = dsts.iter().copied().collect();
            sorted_dsts.sort_unstable();
            for dst in sorted_dsts {
                let deg = in_degree.get_mut(&dst).expect("edge target missing from all_colors");
                *deg -= 1;
                if *deg == 0 {
                    ready.insert(dst);
                }
            }
        }
    }

    if order.len() != all_colors.len() {
        let placed: HashSet<usize> = order.iter().copied().collect();
        let mut stuck: Vec<usize> = all_colors.iter().copied()
            .filter(|c| !placed.contains(c))
            .collect();
        stuck.sort_unstable();
        let example_edge = color_edges.iter()
            .filter(|(src, _)| stuck.contains(src))
            .find_map(|(&src, dsts)| {
                dsts.iter().copied().find(|d| stuck.contains(d)).map(|dst| (src, dst))
            });
        panic!(
            "topological_color_order: colors {:?} do not form a DAG (cycle detected){}",
            stuck,
            example_edge
                .map(|(a, b)| format!(" — example edge: color {a} -> color {b}"))
                .unwrap_or_default(),
        );
    }

    order
}

/// Contract any strongly-connected components in a color dependency graph
/// into single merged "super-color" groups, so the resulting condensation
/// graph is always a DAG (an SCC condensation is provably acyclic). Colors
/// that aren't part of any cycle end up in their own singleton group,
/// unchanged. Returns the groups (each a sorted `Vec` of one or more
/// original colors) and the condensed edges between group indices
/// (`0..groups.len()`).
fn contract_color_cycles(
    all_colors: &HashSet<usize>,
    color_edges: &HashMap<usize, HashSet<usize>>,
) -> (Vec<Vec<usize>>, HashMap<usize, HashSet<usize>>) {
    // reachable[c] = every color reachable from c (including c itself).
    let mut reachable: HashMap<usize, HashSet<usize>> = HashMap::new();
    for &start in all_colors {
        let mut visited: HashSet<usize> = HashSet::new();
        let mut stack = vec![start];
        visited.insert(start);
        while let Some(u) = stack.pop() {
            if let Some(dsts) = color_edges.get(&u) {
                for &v in dsts {
                    if visited.insert(v) {
                        stack.push(v);
                    }
                }
            }
        }
        reachable.insert(start, visited);
    }

    // Two colors are in the same strongly-connected component iff each
    // reaches the other.
    let mut sorted_colors: Vec<usize> = all_colors.iter().copied().collect();
    sorted_colors.sort_unstable();

    let mut color_to_group: HashMap<usize, usize> = HashMap::new();
    let mut groups: Vec<Vec<usize>> = Vec::new();
    for &c in &sorted_colors {
        if color_to_group.contains_key(&c) {
            continue;
        }
        let mut group = vec![c];
        for &other in &sorted_colors {
            if other == c || color_to_group.contains_key(&other) {
                continue;
            }
            if reachable[&c].contains(&other) && reachable[&other].contains(&c) {
                group.push(other);
            }
        }
        group.sort_unstable();
        let gi = groups.len();
        for &member in &group {
            color_to_group.insert(member, gi);
        }
        groups.push(group);
    }

    let mut condensed_edges: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (&src, dsts) in color_edges {
        let src_g = color_to_group[&src];
        for &dst in dsts {
            let dst_g = color_to_group[&dst];
            if src_g != dst_g {
                condensed_edges.entry(src_g).or_default().insert(dst_g);
            }
        }
    }

    (groups, condensed_edges)
}

/// Operates on the already-packed graph (post-downtile, post-packing): for
/// every packed-group edge whose producer and consumer land in different
/// *final* phases (per `ctx_to_phase_pos`), make sure at least one endpoint
/// is a PMU group -- PMU tiles are the only tile type with the buffering
/// needed to hold data across a phase switch.
///
/// For every crossing where neither endpoint already resolves to
/// `TileType::PMU`, splices a new rank-99 Bufferize node onto that edge and
/// registers it as its own single-node PMU packed group, anchored at the
/// producer's context, purely so the demand/carry-over accounting this
/// module returns to `phase_concat` reflects that the crossing needs a
/// memory tile. rank=99 is a marker value
///
/// Returns `(already_had_pmu, newly_inserted)` crossing-edge counts.
/// Returns `(already_pmu, inserted_gids)`. Each entry of `inserted_gids` is a
/// freshly created single-Bufferize boundary group, paired with the phase
/// position of the consumer whose crossing it was spliced in to serve -- the
/// far end of the interval that group's tile must stay reserved across. That
/// interval is what [`merge_boundary_pmus_with_successors`] spends.
fn ensure_pmu_at_phase_boundaries(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    group_ctxs: &mut Vec<usize>,
    ctx_to_phase_pos: &HashMap<usize, usize>,
) -> (usize, Vec<(usize, usize)>) {
    use crate::hwsim::graph::nodes::{next_id, Bufferize};
    use crate::hwsim::graph::tile::SymTileDim;

    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, nids, _)) in safe_packed.iter().enumerate() {
        for &nid in nids {
            node_to_group.insert(nid, gid);
        }
    }

    let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, node) in all_nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            ch_to_prod.insert(ch, idx);
        }
    }

    struct Crossing {
        ch: ChannelID,
        prod_idx: usize,
        cons_idx: usize,
        prod_group: usize,
        cons_group: usize,
    }

    // Whether group `g` actually contains a real PMU-classified node (e.g. a
    // Bufferize instance) among its members. `node_type_to_tile_type` is the
    // wrong tool for this check: it derives a *placement* tile type from
    // `safe_packed[g].2`, and its `else` arm defaults non-IO/Matmul/PMU/EW
    // groups (e.g. a lone Meta node like Flatten) to `TileType::PMU` too --
    // that's a fine placement default, but it says nothing about whether
    // this group actually has buffering hardware backing a phase crossing.
    let group_has_pmu_node = |all_nodes: &Vec<Box<dyn Node>>, safe_packed: &PackedGroups, g: usize| -> bool {
        safe_packed[g]
            .1
            .iter()
            .any(|&nid| matches!(node_to_nodetype(&all_nodes[nid]), NodeType::PMU))
    };
    let mut crossings: Vec<Crossing> = Vec::new();
    for (cons_idx, node) in all_nodes.iter().enumerate() {
        let Some(&cons_group) = node_to_group.get(&cons_idx) else { continue };
        let Some(&cons_phase) = ctx_to_phase_pos.get(&group_ctxs[cons_group]) else { continue };
        for ch in node.get_inputs() {
            let Some(&prod_idx) = ch_to_prod.get(&ch) else { continue };
            let Some(&prod_group) = node_to_group.get(&prod_idx) else { continue };
            if prod_group == cons_group {
                continue;
            }
            let Some(&prod_phase) = ctx_to_phase_pos.get(&group_ctxs[prod_group]) else { continue };
            if prod_phase == cons_phase {
                continue;
            }
            crossings.push(Crossing { ch, prod_idx, cons_idx, prod_group, cons_group });
        }
    }

    let mut already_pmu = 0usize;
    let mut inserted: Vec<(usize, usize)> = Vec::new();

    for c in crossings {
        // A PMU-tagged producer group is only a safe stand-in for a boundary
        // buffer if the PMU is the sole occupant of its group -- otherwise
        // other nodes packed alongside it could still be wired past its
        // output toward the crossing, unbuffered.
        let prod_is_pmu = group_has_pmu_node(all_nodes, safe_packed, c.prod_group)
            && safe_packed[c.prod_group].1.len() == 1;
        let cons_is_pmu = group_has_pmu_node(all_nodes, safe_packed, c.cons_group);
        if prod_is_pmu || cons_is_pmu {
            already_pmu += 1;
            continue;
        }

        let prod_ctx = group_ctxs[c.prod_group];
        let tile_size = all_nodes[c.prod_idx].get_tile_size()
            .or_else(|| all_nodes[c.cons_idx].get_tile_size())
            .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

        let data_out = ChannelID::new();
        let tok_loop = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![c.ch],
            vec![tok_loop],
            vec![tok_loop],
            vec![data_out],
            15,
            vec![],
            false,
            None,
            next_id(),
            tile_size,
        );
        buf.meta.context = Some(prod_ctx);
        buf.meta.out_shape = all_nodes[c.prod_idx].get_meta().out_shape.clone();

        all_nodes[c.cons_idx].rewrite_source(c.ch, vec![data_out]);

        let new_idx = all_nodes.len();
        all_nodes.push(Box::new(buf));

        let new_gid = safe_packed.len();
        safe_packed.push((
            format!("phase_boundary_pmu_{new_gid}"),
            vec![new_idx],
            vec![NodeType::PMU],
        ));
        group_ctxs.push(prod_ctx);
        let cons_phase = ctx_to_phase_pos
            .get(&group_ctxs[c.cons_group])
            .copied()
            .unwrap_or_else(|| ctx_to_phase_pos.get(&prod_ctx).copied().unwrap_or(0));
        inserted.push((new_gid, cons_phase));
    }

    (already_pmu, inserted)
}

/// Fold the boundary Bufferizes just spliced in by
/// [`ensure_pmu_at_phase_boundaries`] together with the groups they feed.
///
/// Each of those groups holds a single `Bufferize` and nothing else, yet
/// normalization gives it a full `PMU_3META_COMPUTE` tile -- one occupied slot
/// out of five, one wasted tile per phase crossing. This is the "Elasti-chop
/// leaves behind single boundary PMUs" case.
///
/// Two things make the fold cheap here, both of which are only knowable at
/// this point in the pipeline rather than during packing:
///
/// 1. **The tile is already committed across the boundary.** A boundary buffer
///    exists precisely to hold data from the producer's phase into the
///    consumer's, so its tile is reserved across that interval either way.
///    Seating the consumer's own nodes in the same tile's free slots spends
///    capacity that was already paid for, which is what actually reduces
///    time-multiplexing -- it removes a tile from the consumer's phase.
///
/// 2. **The dataflow direction lines up with the pipeline.** The Bufferize is
///    upstream of everything being folded in, so it takes stage `pmu1` and its
///    successors follow in `mu1..cu1`. That is a monotone placement needing no
///    through-interconnect back-edge, so `allow_backedge` is off here: a fold
///    that would cost interconnect resources is declined rather than taken
///    silently, since unlike the packing-time pass this one is also moving a
///    group between phases.
///
/// Restricted to each boundary buffer's DIRECT consumer groups, because those
/// are exactly the groups its reservation interval was created for. A consumer
/// further downstream may sit in a phase past the reservation, where the tile
/// is no longer held and the argument above stops applying.
///
/// # Off by default -- folding breaks a singleton invariant elsewhere
///
/// The tiles it removes are real, and the boundary buffer's own reservation is
/// unchanged (it was already held across the crossing). The cost lands on
/// OTHER groups.
///
/// [`placer::detect_consumer_side_backward_blocking`] skips a crossing when the
/// producer group is a *forward-holding* buffer, and tests that with
/// `group_has_pmu_node(src) && packed_groups[src].1.len() == 1` -- the group
/// must be a SINGLETON. A lone boundary buffer passes; the same buffer with
/// successors folded in does not. Every PMU-containing consumer group
/// downstream of it then gains a backward reservation starting at the buffer's
/// (early) context. `ensure_pmu_at_phase_boundaries` gates on the same
/// singleton test, for the stated reason that a group with other nodes beside
/// its buffer "could still route data past the buffer's output toward the
/// crossing, unbuffered".
///
/// Measured on `dynamic_combined_elasticy` (14 colors, 9x10 fabric, 36 PMU),
/// packing reduced to 123 groups in both cases:
///
/// | config                       | first phase PMU        | result   |
/// |------------------------------|------------------------|----------|
/// | fold off                     | 35 native, 2 reserved  | 35 > 34  |
/// | fold on (12 folds, 27 nodes) | 34 native, 5 reserved  | 34 > 31  |
///
/// One unit of native demand traded for three of reservation (plus one IO),
/// none of it on the folded tile itself.
///
/// For a fold, that singleton test is a false negative: the absorbed nodes are
/// the buffer's own consumers at later pipeline stages, so values crossing out
/// of the group have passed through the Bufferize and it does still hold them
/// forward. The test is sufficient for safe forward-holding, not necessary.
/// The genuine exception is an absorbed node with its OWN external input
/// arriving at its stage, bypassing the buffer.
///
/// Turning this into a win therefore needs two coordinated changes, not a
/// different fold predicate:
///
/// 1. here: only absorb a consumer group whose sole external input is the
///    seed buffer's output;
/// 2. in `detect_consumer_side_backward_blocking` (and the matching test in
///    `ensure_pmu_at_phase_boundaries`): relax `len() == 1` to "every external
///    input of this group arrives at the Bufferize".
///
/// Note a same-phase-only restriction is NOT a safe fallback -- it makes this
/// pass dead code, since `ensure_pmu_at_phase_boundaries` only inserts buffers
/// on edges that CROSS a phase boundary, so a direct consumer is never in the
/// seed's phase (verified: 0 folds).
///
/// Enable with `HWSIM_FOLD_BOUNDARY_PMUS=1`.
fn merge_boundary_pmus_with_successors(
    all_nodes: &Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    group_ctxs: &mut Vec<usize>,
    inserted: &[(usize, usize)],
    ctx_to_phase_pos: &HashMap<usize, usize>,
) -> (usize, usize) {
    use crate::hwsim::passes::packed_packing::{
        build_packing_ctx, hardware_groups, try_merge_groups, MergeOptions,
    };

    if inserted.is_empty() {
        return (0, 0);
    }

    let templates = hardware_groups();
    let opts = MergeOptions {
        // See point 2 above: only folds that need no back-edge.
        allow_backedge: false,
        max_new_backedges: 0,
        require_same_context: false,
    };

    // Track boundary buffers by NODE id: merging removes groups, so any gid
    // captured before a merge is stale afterwards.
    let mut seeds: Vec<(usize, usize)> = inserted
        .iter()
        .filter_map(|&(gid, cons_phase)| {
            safe_packed.get(gid).and_then(|g| g.1.first().copied()).map(|nid| (nid, cons_phase))
        })
        .collect();

    let mut folded = 0usize;
    let mut nodes_absorbed = 0usize;

    'seeds: loop {
        let ctx = build_packing_ctx(all_nodes);

        let mut gid_of: HashMap<usize, usize> = HashMap::new();
        for (gid, (_, nids, _)) in safe_packed.iter().enumerate() {
            for &nid in nids {
                gid_of.insert(nid, gid);
            }
        }

        for &(seed_node, cons_phase) in &seeds {
            let Some(&seed_gid) = gid_of.get(&seed_node) else { continue };

            // Direct consumer groups of everything currently in the seed group.
            let mut consumers: Vec<usize> = Vec::new();
            for &nid in &safe_packed[seed_gid].1 {
                for ch in all_nodes[nid].get_outputs() {
                    if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
                        if let Some(&cg) = gid_of.get(&cidx) {
                            if cg != seed_gid && !consumers.contains(&cg) {
                                consumers.push(cg);
                            }
                        }
                    }
                }
            }
            consumers.sort_unstable();

            for cg in consumers {
                // The consumer must sit inside the interval this tile is
                // already held across; past it the tile is free again and
                // folding would extend a reservation instead of reusing one.
                let cg_phase = ctx_to_phase_pos.get(&group_ctxs[cg]).copied();
                let seed_phase = ctx_to_phase_pos.get(&group_ctxs[seed_gid]).copied();
                match (cg_phase, seed_phase) {
                    (Some(cp), Some(sp)) if cp >= sp && cp <= cons_phase => {}
                    _ => continue,
                }

                let Some((name, ordered, types, _back)) = try_merge_groups(
                    &ctx,
                    &templates,
                    &safe_packed[seed_gid].1,
                    &safe_packed[cg].1,
                    MAX_PORTS as usize,
                    &opts,
                ) else {
                    continue;
                };

                // The merged group must still hold every value it emits behind
                // the buffer. Absorbing a consumer that has its own external
                // input would let that value reach a group output without
                // passing through the Bufferize, which is precisely the case
                // `group_is_forward_holding_buffer` rejects -- and losing that
                // status forces backward reservations onto every PMU-bearing
                // group downstream, costing more tiles than the fold saves.
                if !placer::group_is_forward_holding_buffer(all_nodes, &ordered) {
                    continue;
                }

                nodes_absorbed += safe_packed[cg].1.len();
                folded += 1;
                safe_packed[seed_gid] = (name, ordered, types);
                safe_packed.remove(cg);
                group_ctxs.remove(cg);
                // Indices moved; rebuild and try again from the top.
                continue 'seeds;
            }
        }

        // Drop seeds whose groups no longer exist, then stop: a full sweep
        // found nothing left to fold.
        seeds.retain(|&(nid, _)| gid_of.contains_key(&nid));
        break;
    }

    (folded, nodes_absorbed)
}

/// A fully packed, port-safe graph, ready for per-phase placement.
///
/// Produced once by [`derive_phases_from_color_dag`] (packed at the
/// cycle-safe, pre-[`phase_concat`] phase granularity -- the same graph
/// [`phase_concat`]'s merge decisions are computed against) and consumed by
/// [`place_packed_phases`]. Keeping this as a single struct that flows
/// from derivation into placement -- instead of each side re-deriving its
/// own packing from `pb_file` -- is what guarantees the demand numbers a
/// merge decision was made on match what actually gets placed: two
/// independent packing runs over the same nodes are not guaranteed to
/// produce the same groups (e.g. `ExpandSystolicArrayPass` expanding a
/// `SystolicArray` into many `MatmulT` PEs before packing, or a different
/// phase-boundary set changing where `push_straddling_*` and
/// `ensure_pmu_at_phase_boundaries` splice in boundary buffers).
pub struct PackedPhaseGraph {
    pub all_nodes: Vec<Box<dyn Node>>,
    pub safe_packed: PackedGroups,
    pub group_ctxs: Vec<usize>,
}

/// Each packed group's context: the `meta.context` of its first node that
/// has one (a group is only ever built from same-context nodes, so any
/// node's context would do).
fn compute_group_ctxs(all_nodes: &[Box<dyn Node>], safe_packed: &PackedGroups) -> Vec<usize> {
    safe_packed
        .iter()
        .map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        })
        .collect()
}

/// Automatically derive a phase order from the graph's own cross-context
/// (`group_id`) blocking structure -- no `ProgramGraph.phases` declaration
/// required.
///
/// Runs its own load → boundary-smoothing → downtile → pack pipeline
/// purely to discover which `group_id`s block into which others, then:
/// 1. Collapses that into a color dependency DAG (one node per color).
/// 2. Contracts any cycles into merged "super-phases" (`contract_color_cycles`)
///    so the order is always a valid DAG.
/// 3. Topologically sorts it (`topological_color_order`) into a phase list.
/// 4. Runs [`ensure_pmu_at_phase_boundaries`] purely to correct the
///    returned demand/carry-over accounting for phase-crossing edges.
///
/// Returns `(phases, demand_per_color, carry_over_intervals, packed)` — feed
/// `demand_per_color`/`carry_over_intervals` into [`phase_concat`] to merge
/// adjacent phases that still fit together, then feed the *same* `packed`
/// graph (not a fresh derivation from `pb_file`) into
/// [`place_packed_phases`] with the merged result. `packed` was built while
/// this function derived `demand_per_color`, so its real per-`TileType`
/// group counts are exactly what backed the merge decision -- placement
/// re-deriving its own packing from `pb_file` instead would risk a
/// different group count than `phase_concat` reasoned about (see
/// [`PackedPhaseGraph`]).
pub fn derive_phases_from_color_dag(
    pb_file: &str,
    par_factor: Option<usize>,
    options: GraphLoadOptions,
) -> (
    Vec<PhaseSpec>,
    HashMap<usize, HashMap<TileType, usize>>,
    Vec<(usize, usize, TileType)>,
    PackedPhaseGraph,
) {
    let hardware_tile_size = 16;

    let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(pb_file, options);
    apply_protobuf_colors(&mut nodes, &op_groups);

    // Fuse KV-cache addr-gen chains (CacheReadAddrGen/CacheWriteAddrGen,
    // still wired to their separate AddressReaderRef/RepeatStatic/
    // RandomAddressWriter neighbors) into single KV$read / KV$write
    // mega-nodes before downtiling, which only understands the fused form
    // (mirrors the monolithic path in `pnr.rs`).
    let mut nodes = ContractKvReads::run(nodes);
    nodes = ContractKvWrites::run(nodes);

    // Gina can emit non-transposed matmuls; normalize them to MatmulT
    // before downtiling, which only supports MatmulT. No-op for graphs
    // with no plain Matmul nodes.
    let mut nodes = PushTranspose::push_transpose(nodes);

    // Placeholder phases (one color per phase, ascending color id) just to
    // drive the boundary-smoothing prelude below -- the real order isn't
    // known until after we've computed the color DAG from the smoothed
    // graph. `push_straddling_broadcast_to_consumer` relocates Broadcast
    // nodes whose consumers all agree on one other color, which smooths
    // spurious cross-color edges here. Bufferize nodes are deliberately left
    // untouched (see `detect_consumer_side_backward_blocking`'s doc comment
    // for why reservation, not recoloring, is how their write-time tile
    // requirement gets tracked).
    let mut raw_colors: Vec<usize> = nodes.iter().filter_map(|n| n.get_meta().context).collect();
    raw_colors.sort_unstable();
    raw_colors.dedup();
    let placeholder_names: Vec<String> = raw_colors.iter().map(|c| format!("color_{c}")).collect();
    let placeholder_phases: Vec<(&str, Vec<usize>)> = raw_colors.iter().enumerate()
        .map(|(i, &c)| (placeholder_names[i].as_str(), vec![c]))
        .collect();

    push_straddling_broadcast_to_consumer(&mut nodes, &placeholder_phases);

    let nodes = BinaryMapToAppendPass::run(nodes);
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
    propagate_contexts(&mut graph);

    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes before
    // packing -- mirrors `run_phased_placement`'s ordering (must happen
    // after propagate_contexts so phase tags carry through). Skipping this
    // here would make `demand_per_color`'s MMU/Matmul counts diverge from
    // what placement's own packing run produces for the same graph.
    let graph = ExpandSystolicArrayPass::run(graph);

    let (mut all_nodes, packed_groups) = run_packing(graph);
    let mut safe_packed = ensure_port_safe(&all_nodes, packed_groups);

    let mut group_ctxs: Vec<usize> = compute_group_ctxs(&all_nodes, &safe_packed);

    let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
        .enumerate()
        .map(|(gid, &ctx)| (gid, ctx))
        .collect();

    let cross_blocked = placer::detect_cross_context_blocking(&all_nodes, &safe_packed, &group_context_map);

    // Collapse group-level blocking into color-level edges: color A -> color
    // B iff some group whose context is A blocks a group whose context is B.
    let all_colors: HashSet<usize> = group_ctxs.iter().copied().collect();
    let mut color_edges: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (&gid, blocked_ctxs) in &cross_blocked {
        let src_color = group_ctxs[gid];
        for &dst_color in blocked_ctxs {
            if dst_color != src_color {
                color_edges.entry(src_color).or_default().insert(dst_color);
            }
        }
    }

    println!(
        "[auto-split] Derived color DAG: {} colors, {} cross-color edges",
        all_colors.len(),
        color_edges.values().map(|d| d.len()).sum::<usize>(),
    );

    let (groups, condensed_edges) = contract_color_cycles(&all_colors, &color_edges);
    if groups.iter().any(|g| g.len() > 1) {
        println!("[auto-split] Contracted cycles into merged phases:");

        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gid, (_, nids, _)) in safe_packed.iter().enumerate() {
            for &nid in nids {
                node_to_group.insert(nid, gid);
            }
        }
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (nidx, node) in all_nodes.iter().enumerate() {
            for ch in node.get_inputs() {
                ch_consumer.insert(ch, nidx);
            }
        }
        let node_kind = |node: &Box<dyn Node>| -> String {
            let dbg = format!("{:?}", node);
            dbg.split([' ', '{']).next().unwrap_or("?").to_string()
        };
        let find_all_edges = |src_color: usize, dst_color: usize| -> Vec<(usize, usize, ChannelID)> {
            let mut out = Vec::new();
            for (nidx, node) in all_nodes.iter().enumerate() {
                let Some(&src_gid) = node_to_group.get(&nidx) else { continue };
                if group_ctxs[src_gid] != src_color { continue }
                for ch in node.get_outputs() {
                    let Some(&cons_idx) = ch_consumer.get(&ch) else { continue };
                    let Some(&dst_gid) = node_to_group.get(&cons_idx) else { continue };
                    if dst_gid == src_gid { continue }
                    if group_ctxs[dst_gid] != dst_color { continue }
                    out.push((nidx, cons_idx, ch));
                }
            }
            out
        };

        for (gi, g) in groups.iter().enumerate() {
            if g.len() > 1 {
                println!("  group {gi}: colors {:?}", g);
                let member_set: HashSet<usize> = g.iter().copied().collect();
                for &c in g {
                    if let Some(dsts) = color_edges.get(&c) {
                        for &d in dsts {
                            if member_set.contains(&d) {
                                let edges = find_all_edges(c, d);
                                println!("    edge: color_{c} -> color_{d}  ({} realizing pair(s)):", edges.len());
                                for &(prod_idx, cons_idx, ch) in edges.iter().take(5) {
                                    let (prod, cons) = (&all_nodes[prod_idx], &all_nodes[cons_idx]);
                                    println!(
                                        "      {}#{} -> {}#{} via {ch:?}\n        prod: {:?}\n        cons: {:?}",
                                        node_kind(prod), prod.get_id(), node_kind(cons), cons.get_id(),
                                        prod, cons,
                                    );
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    let group_indices: HashSet<usize> = (0..groups.len()).collect();
    let group_order = topological_color_order(&group_indices, &condensed_edges);
    println!(
        "[auto-split] Topological phase order: {:?}",
        group_order.iter().map(|&gi| &groups[gi]).collect::<Vec<_>>()
    );

    let phases: Vec<PhaseSpec> = group_order.into_iter().map(|gi| {
        let colors = groups[gi].clone();
        let name = colors.iter().map(|c| format!("color_{c}")).collect::<Vec<_>>().join("_");
        PhaseSpec { name, group_ids: colors.into_iter().map(|c| c as u32).collect() }
    }).collect();

    // For phase_concat: which pre-merge phase index each color lands in,
    // and, per group that directly blocks into another color, the interval
    // [home_pos, furthest_blocked_pos] its tile must stay reserved across.
    let ctx_to_phase_pos: HashMap<usize, usize> = phases.iter().enumerate()
        .flat_map(|(pos, ph)| ph.group_ids.iter().map(move |&c| (c as usize, pos)))
        .collect();

    let (already_pmu, inserted_pmu) = ensure_pmu_at_phase_boundaries(
        &mut all_nodes, &mut safe_packed, &mut group_ctxs, &ctx_to_phase_pos,
    );
    println!(
        "[auto-split] Phase-boundary PMU check: {already_pmu} crossing edge(s) already had a PMU endpoint, \
         {} needed a new rank-99 boundary PMU inserted",
        inserted_pmu.len(),
    );

    // Fold boundary buffers into the consumers they serve. ON by default: on
    // `dynamic_combined_elasticy` it is the difference between a design that
    // places and one that does not (see
    // `merge_boundary_pmus_with_successors`). Set HWSIM_FOLD_BOUNDARY_PMUS=0
    // to disable. Runs before the demand/blocking recompute below so all of
    // it sees the folded groups.
    if std::env::var("HWSIM_FOLD_BOUNDARY_PMUS")
        .map(|v| !(v == "0" || v == "false" || v == "no"))
        .unwrap_or(true)
    {
        let (folded, absorbed) = merge_boundary_pmus_with_successors(
            &all_nodes, &mut safe_packed, &mut group_ctxs, &inserted_pmu, &ctx_to_phase_pos,
        );
        println!(
            "[auto-split] Boundary-PMU regroup: {folded} boundary buffer(s) absorbed {absorbed} \
             successor node(s), removing {folded} tile(s)",
        );
    }

    let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
        .enumerate()
        .map(|(gid, &ctx)| (gid, ctx))
        .collect();
    let mut cross_blocked = placer::detect_cross_context_blocking(&all_nodes, &safe_packed, &group_context_map);
    // See `detect_consumer_side_backward_blocking`'s doc comment: a crossing
    // resolved by the CONSUMER already owning buffering hardware needs the
    // consumer's own tile reserved starting at the producer's phase, which
    // `phase_concat`'s merge decision below must also see.
    for (gid, ctxs) in
        placer::detect_consumer_side_backward_blocking(&all_nodes, &safe_packed, &group_context_map)
    {
        cross_blocked.entry(gid).or_default().extend(ctxs);
    }

    let (extracted_groups, _) = placer::extract_problem(&all_nodes, &safe_packed);
    let mut demand_per_color: HashMap<usize, HashMap<TileType, usize>> = HashMap::new();
    for (gid, gi) in extracted_groups.iter().enumerate() {
        let color = group_ctxs[gid];
        *demand_per_color.entry(color).or_default().entry(gi.tile_type).or_insert(0) += 1;
    }

    let mut carry_over_intervals: Vec<(usize, usize, TileType)> = Vec::new();
    for (&gid, blocked_ctxs) in &cross_blocked {
        let Some(&home_pos) = ctx_to_phase_pos.get(&group_ctxs[gid]) else { continue };
        let furthest_pos = blocked_ctxs.iter()
            .filter_map(|bc| ctx_to_phase_pos.get(bc).copied())
            .filter(|&bp| bp != home_pos)
            .max();
        if let Some(fp) = furthest_pos {
            let (lo, hi) = if home_pos < fp { (home_pos, fp) } else { (fp, home_pos) };
            carry_over_intervals.push((lo, hi, extracted_groups[gid].tile_type));
        }
    }

    let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };
    (phases, demand_per_color, carry_over_intervals, packed)
}

/// Greedily merge adjacent phases (from [`derive_phases_from_color_dag`])
/// that still fit together on `fabric_capacity`, reducing phase count
/// before placement. Walks `phases` in order, accumulating colors into the
/// current merged phase as long as its running native + carry-over demand
/// still fits within `fabric_capacity`; once adding the next phase would
/// overflow some tile type, closes out the current merged phase and starts
/// a new one with it.
///
/// `carry_over_intervals` are the tiles a merge decision here can't see
/// otherwise: each `(start_pos, end_pos, tile_type)` is one group whose
/// value is produced at pre-merge phase index `start_pos` and still needed
/// at `end_pos`, so it occupies a tile of `tile_type` in every merged phase
/// from wherever `start_pos` lands through wherever `end_pos` lands, not
/// just its own native demand.
///
/// Never reorders phases, only merges adjacent ones, so the DAG's
/// dependency order is preserved. A single phase whose own demand already
/// exceeds `fabric_capacity` is passed through unchanged as its own group
/// rather than dropped or silently truncated -- downstream placement is
/// responsible for failing loudly on it.
pub fn phase_concat(
    phases: &[PhaseSpec],
    demand_per_color: &HashMap<usize, HashMap<TileType, usize>>,
    fabric_capacity: &HashMap<TileType, usize>,
    carry_over_intervals: &[(usize, usize, TileType)],
) -> Vec<PhaseSpec> {
    fn phase_demand(
        colors: &[usize],
        demand_per_color: &HashMap<usize, HashMap<TileType, usize>>,
    ) -> HashMap<TileType, usize> {
        let mut d: HashMap<TileType, usize> = HashMap::new();
        for &c in colors {
            if let Some(cd) = demand_per_color.get(&c) {
                for (&ty, &cnt) in cd {
                    *d.entry(ty).or_insert(0) += cnt;
                }
            }
        }
        d
    }

    fn merged_name(colors: &[usize]) -> String {
        colors.iter().map(|c| format!("color_{c}")).collect::<Vec<_>>().join("_")
    }

    // Per-type count of carry-over tiles a phase starting at pre-merge
    // index `s` inherits: intervals that originated strictly before `s`
    // (an earlier, already-closed phase) and aren't yet fully consumed
    // (end_pos >= s).
    fn carry_over_arriving(
        s: usize,
        carry_over_intervals: &[(usize, usize, TileType)],
    ) -> HashMap<TileType, usize> {
        let mut d: HashMap<TileType, usize> = HashMap::new();
        for &(start, end, ty) in carry_over_intervals {
            if start < s && end >= s {
                *d.entry(ty).or_insert(0) += 1;
            }
        }
        d
    }

    let mut result: Vec<PhaseSpec> = Vec::new();
    let mut current_colors: Vec<usize> = Vec::new();
    let mut current_native_demand: HashMap<TileType, usize> = HashMap::new();
    let mut phase_start_pos: usize = 0;

    for (pos, ph) in phases.iter().enumerate() {
        let colors: Vec<usize> = ph.group_ids.iter().map(|&g| g as usize).collect();
        let this_demand = phase_demand(&colors, demand_per_color);

        let mut trial_native = current_native_demand.clone();
        for (&ty, &cnt) in &this_demand {
            *trial_native.entry(ty).or_insert(0) += cnt;
        }
        let carry = carry_over_arriving(phase_start_pos, carry_over_intervals);
        let overflow = trial_native.iter().any(|(ty, &need)| {
            need + carry.get(ty).copied().unwrap_or(0) > fabric_capacity.get(ty).copied().unwrap_or(0)
        });

        if overflow && !current_colors.is_empty() {
            result.push(PhaseSpec {
                name: merged_name(&current_colors),
                group_ids: std::mem::take(&mut current_colors).into_iter().map(|c| c as u32).collect(),
            });
            current_native_demand = HashMap::new();
            phase_start_pos = pos;
        }

        current_colors.extend(colors.iter().copied());
        for (&ty, &cnt) in &this_demand {
            *current_native_demand.entry(ty).or_insert(0) += cnt;
        }
    }

    if !current_colors.is_empty() {
        result.push(PhaseSpec {
            name: merged_name(&current_colors),
            group_ids: current_colors.into_iter().map(|c| c as u32).collect(),
        });
    }

    result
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

/// Push Broadcast nodes whose *all* output consumers now live in a single
/// different phase into that consumer phase. Broadcast is not a genuine
/// buffering element (it maps to `NodeType::Meta`, not `NodeType::PMU`), so
/// relocating it doesn't strand a long-lived value the way relocating a
/// Bufferize would -- Bufferize nodes are deliberately left uncolored by any
/// fixup pass here; see
/// [`detect_consumer_side_backward_blocking`](crate::hwsim::passes::placer::detect_consumer_side_backward_blocking)'s
/// doc comment for why their write-time tile requirement is tracked via
/// reservation bookkeeping instead of recoloring (an earlier attempt at
/// recoloring/dragging Bufferize companions toward their producer's phase
/// could manufacture spurious cycles in the color DAG, since a dragged
/// companion node may have its own, unrelated cross-phase dependency).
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

    // Fuse KV-cache addr-gen chains into single KV$read / KV$write
    // mega-nodes before downtiling, which only understands the fused form
    // (mirrors the monolithic path in `pnr.rs`).
    nodes = ContractKvReads::run(nodes);
    nodes = ContractKvWrites::run(nodes);

    // Gina can emit non-transposed matmuls; normalize them to MatmulT
    // before downtiling, which only supports MatmulT (mirrors the
    // monolithic path and `derive_phases_from_color_dag`).
    let mut nodes = PushTranspose::push_transpose(nodes);

    push_straddling_broadcast_to_consumer(&mut nodes, &phase_pairs);

    // Fuse BinaryMap: RowWiseAppend/ColWiseAppend nodes whose SetOffset
    // input into standalone 3-input RowWiseAppend/ColWiseAppend nodes
    // (tensor, vector, index). See passes::binarymap_to_append.
    let nodes = BinaryMapToAppendPass::run(nodes);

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

    let graph = ExpandSystolicArrayPass::run(graph);

    let (all_nodes, packed_groups) = run_packing(graph);
    let n_packed = packed_groups.len();
    let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
    println!(
        "Groups after port-safe splitting: {} (was {n_packed})",
        safe_packed.len()
    );
    write_packing_dot(&output_name, &all_nodes, &safe_packed);
    write_packing_summary(&output_name, &safe_packed);

    // Suppress "unused" warnings for fields read above when feature-gated paths shrink.
    let _ = phase_pairs;

    let group_ctxs = compute_group_ctxs(&all_nodes, &safe_packed);
    let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };
    place_packed_phases(packed, phases, out_dir, check_fabric_only);
}

/// Per-phase placement + combined codegen over an already-packed graph.
///
/// Takes `packed` as-is rather than re-deriving it from a `.pb` file so
/// that callers who first ran [`derive_phases_from_color_dag`] (to compute
/// real per-`TileType` demand for a [`phase_concat`] merge decision) feed
/// placement the *exact same* packed groups that decision was based on --
/// see [`PackedPhaseGraph`] for why a second, independent packing run here
/// would risk placing a different (and possibly larger) set of groups than
/// what the merge decision counted.
///
/// `phases` need not match the granularity `packed` was boundary-inserted
/// at: a coarser (merged) phase list here is fine -- any phase boundary
/// that got merged away just leaves a harmless already-inserted boundary
/// buffer as an ordinary intra-phase PMU group.
///
/// When `check_fabric_only` is set, every phase's real demand-vs-capacity
/// is still computed and printed (still exits loudly on a genuine
/// shortage), but no phase is actually annealed/placed and codegen is
/// skipped -- mirrors `run_phased_placement`'s own `--check-fabric-only`
/// early return, just checked against real packed-group counts instead of
/// the pre-pack node-level estimate.
///
/// Expand `cross_blocked` (group -> the contexts it directly feeds data
/// into) into `group -> the set of phase indices whose fabric tile it must
/// keep reserved`, using `ctx_to_phase` to map each context to its phase.
/// Includes every phase strictly between a group's home phase and each
/// phase it directly blocks -- a value that crosses from phase A to phase
/// C is physically resident on its tile during any phase B that runs in
/// between, even if nothing in phase B reads or writes it directly. If a
/// group's own context isn't mapped to any phase, its blocked contexts are
/// recorded as-is (no range to compute).
fn expand_blocked_phases(
    cross_blocked: &HashMap<usize, HashSet<usize>>,
    group_ctxs: &[usize],
    ctx_to_phase: &HashMap<usize, usize>,
) -> HashMap<usize, HashSet<usize>> {
    let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (&gid, blocked_ctxs) in cross_blocked {
        let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
        for &bctx in blocked_ctxs {
            let Some(&bphase) = ctx_to_phase.get(&bctx) else { continue };
            if Some(bphase) == home_phase { continue; }
            match home_phase {
                Some(hp) => {
                    let (lo, hi) = if hp < bphase { (hp, bphase) } else { (bphase, hp) };
                    for pi in lo..=hi {
                        if pi == hp { continue; }
                        blocked_in_phase.entry(gid).or_default().insert(pi);
                    }
                }
                None => {
                    blocked_in_phase.entry(gid).or_default().insert(bphase);
                }
            }
        }
    }
    blocked_in_phase
}

pub fn place_packed_phases(
    packed: PackedPhaseGraph,
    phases: &[PhaseSpec],
    out_dir: &str,
    check_fabric_only: bool,
) {
    assert!(!phases.is_empty(), "place_packed_phases called with empty phases");
    let hardware_tile_size = 16;
    let output_name = format!("{out_dir}/graph");
    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    let PackedPhaseGraph { all_nodes, safe_packed, group_ctxs } = packed;

    let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

    let group_context_map: HashMap<usize, usize> =
        group_ctxs.iter().enumerate().map(|(gid, &ctx)| (gid, ctx)).collect();

    let mut cross_blocked =
        placer::detect_cross_context_blocking(&all_nodes, &safe_packed, &group_context_map);
    // A crossing resolved by the CONSUMER already owning buffering hardware
    // (e.g. a Bufferize) needs the consumer's own tile reserved starting at
    // the producer's phase, not just the producer's tile reserved forward --
    // see `detect_consumer_side_backward_blocking`'s doc comment.
    for (gid, ctxs) in
        placer::detect_consumer_side_backward_blocking(&all_nodes, &safe_packed, &group_context_map)
    {
        cross_blocked.entry(gid).or_default().extend(ctxs);
    }

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (phase_idx, ph) in phases.iter().enumerate() {
        for &g in &ph.group_ids {
            ctx_to_phase.insert(g as usize, phase_idx);
        }
    }

    let group_phase: Vec<usize> = group_ctxs
        .iter()
        .map(|ctx| ctx_to_phase.get(ctx).copied().unwrap_or(usize::MAX))
        .collect();
    let phase_names: Vec<String> = phases.iter().map(|p| p.name.clone()).collect();
    // Per-group unique op-kind names (e.g. "Bufferize", "Flatten"), for
    // labeling boundary-crossing groups in the connectivity DOT below.
    let group_contents: Vec<Vec<String>> = safe_packed
        .iter()
        .map(|(_, node_ids, _)| {
            let mut kinds: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
            for &nid in node_ids {
                let dbg = format!("{:?}", all_nodes[nid]);
                let kind = dbg.split([' ', '{']).next().unwrap_or("?").to_string();
                kinds.insert(kind);
            }
            kinds.into_iter().collect()
        })
        .collect();
    let blocked_in_phase = expand_blocked_phases(&cross_blocked, &group_ctxs, &ctx_to_phase);

    placer::write_group_phase_dot(
        &format!("{output_name}_groups_by_phase.dot"),
        &groups,
        &connections,
        &group_phase,
        &phase_names,
        &group_contents,
        &blocked_in_phase,
    );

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

        // Defense-in-depth: the fabric's *actual* per-TileType tile count
        // (after this phase's carry-over/backward-blocking reservations)
        // must cover this phase's real packed-group demand. This can only
        // fail if a phase_concat-style merge decision under-counted (e.g.
        // was computed against a different packing run than `packed`) or
        // a declared phase genuinely doesn't fit -- fail loudly here, with
        // the numbers, instead of deep inside the placer's initial
        // placement `.expect()`.
        let available = phase_fabric.type_counts();
        for (&ty, &need) in &per_type {
            let have = available.get(&ty).copied().unwrap_or(0);
            if need > have {
                eprintln!(
                    "Phase '{phase_name}' needs {need} {ty:?} tile(s) but the fabric only has \
                     {have} available ({} reserved for carry-over/backward-blocking groups). \
                     This phase cannot be placed regardless of annealing.",
                    reserved_per_type.get(&ty).copied().unwrap_or(0),
                );
                std::process::exit(1);
            }
        }

        if check_fabric_only {
            continue;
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

    if check_fabric_only {
        println!("--check-fabric-only set; stopping after per-phase capacity check.");
        return;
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
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expand_blocked_phases_includes_intermediate_phase_for_forward_skip() {
        // Group 0 lives in phase 0 (ctx 10) and feeds a consumer in phase 2
        // (ctx 12) directly, skipping phase 1 (ctx 11) entirely. Its tile
        // must stay reserved through phase 1 too, since the value is
        // physically resident there the whole time.
        let cross_blocked: HashMap<usize, HashSet<usize>> =
            [(0usize, [12usize].into_iter().collect())].into_iter().collect();
        let group_ctxs = vec![10usize];
        let ctx_to_phase: HashMap<usize, usize> =
            [(10usize, 0usize), (11, 1), (12, 2)].into_iter().collect();

        let blocked = expand_blocked_phases(&cross_blocked, &group_ctxs, &ctx_to_phase);

        assert_eq!(
            blocked.get(&0).cloned(),
            Some([1usize, 2usize].into_iter().collect()),
            "group 0's tile must stay reserved through the intermediate phase 1, \
             not just the phase 2 that directly consumes it"
        );
    }

    #[test]
    fn expand_blocked_phases_includes_intermediate_phase_for_backward_skip() {
        // Group 0 lives in phase 2 (ctx 12) and feeds a consumer in phase 0
        // (ctx 10) directly (a backward dependency), skipping phase 1.
        let cross_blocked: HashMap<usize, HashSet<usize>> =
            [(0usize, [10usize].into_iter().collect())].into_iter().collect();
        let group_ctxs = vec![12usize];
        let ctx_to_phase: HashMap<usize, usize> =
            [(10usize, 0usize), (11, 1), (12, 2)].into_iter().collect();

        let blocked = expand_blocked_phases(&cross_blocked, &group_ctxs, &ctx_to_phase);

        assert_eq!(
            blocked.get(&0).cloned(),
            Some([0usize, 1usize].into_iter().collect()),
            "group 0's tile must stay reserved through the intermediate phase 1 \
             on the backward path too"
        );
    }

    #[test]
    fn expand_blocked_phases_matches_original_behavior_for_adjacent_phases() {
        // Adjacent-phase dependency (no phase in between): behavior should
        // be identical to before this fix -- only the directly-blocked phase.
        let cross_blocked: HashMap<usize, HashSet<usize>> =
            [(0usize, [11usize].into_iter().collect())].into_iter().collect();
        let group_ctxs = vec![10usize];
        let ctx_to_phase: HashMap<usize, usize> =
            [(10usize, 0usize), (11, 1)].into_iter().collect();

        let blocked = expand_blocked_phases(&cross_blocked, &group_ctxs, &ctx_to_phase);

        assert_eq!(blocked.get(&0).cloned(), Some([1usize].into_iter().collect()));
    }
}
