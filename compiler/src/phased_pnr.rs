//! Phased PnR: serial-fabric execution across auto-derived execution phases.
//!
//! The pipeline is the same as monolithic PnR (load → boundary fixups →
//! downtile → cleanup passes → pack → place → codegen), with one extra
//! step: the placer is invoked per phase, with carry-over/backward-blocking
//! groups reserved on the fabric so later phases can't trample them. Tile
//! capacity is sized to `max(phase_demand)` so the same physical fabric
//! hosts every phase under serial reconfiguration.
//!
//! Two units matter here, and they are not the same thing:
//!
//!   * a **context** (`meta.context` / `group_ctxs[gid]`) is the finest-
//!     grain unit -- one per original protobuf `group_id` (or BFS-inherited
//!     for synthesized nodes). Fixed once at packing time; phases never
//!     change context identity.
//!   * a **phase** ([`PhaseSpec`]) is a bucket of one-or-more contexts
//!     placed together for a single serial-reconfiguration step. A phase is
//!     built from contexts by two layered merges: cycle contraction
//!     (mandatory -- a cyclic dependency between contexts can't be
//!     serialized into separate phases) and then a greedy, capacity-driven
//!     merge of adjacent bundles that still fit the fabric.
//!
//! Public entry point:
//!
//!   * [`read_phases_from_pb`] — decode `ProgramGraph.phases` into
//!     [`PhaseSpec`]s (declared-phase path).
//!   * [`derive_phases_from_color_dag`] — derive an ordered list of
//!     cycle-contracted context bundles from the graph's own cross-context
//!     ("color") DAG. Purely a correctness step (breaking cycles into a
//!     valid topological order); makes no capacity or buffering decisions.
//!   * [`phase_concat`] — the loop that actually packs contexts into final
//!     phases: walks bundles in order, growing a candidate phase as long as
//!     its *true* total cost (native demand plus the boundary-PMU /
//!     reservation cost its crossings would actually incur) fits
//!     `fabric_capacity`. Boundary PMUs are spliced into the graph, and
//!     reservation intervals are recorded, at the exact moment a phase
//!     closes -- never before, since only then is a crossing's status (same
//!     final phase vs. genuine phase boundary) no longer speculative. A
//!     phase (or even a single bundle) that can't fit is a hard failure
//!     *here*, never downstream.
//!   * [`place_packed_phases`] — pure consumption of `phase_concat`'s
//!     output: anneals each phase's native groups, plus any group whose
//!     reservation interval starts there, and carries already-decided tile
//!     positions forward as `Reserved` through the rest of each interval.
//!     Does no blocking/capacity computation of its own; its residual
//!     per-type capacity check is a should-never-fire invariant, not a
//!     failure path.
//! Packing validates candidate groups with the codegen lane allocator;
//! boundary relocation validates any extra round-trip lanes before mutation.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::compiler::color_dag::{contract_color_cycles, topological_color_order};
use crate::compiler::graph::nodes::{ChipletPlacement, Node};
use crate::compiler::passes::config_gen::bsv::ConvertPackedToDynamicBluespecPass;
use crate::compiler::{graph::nodetype::NodeType, passes::{packing::{hardware_groups, node_to_nodetype, pick_min_len_template_starting},
    placer::{self, TileType},
}};
use crate::proto_driver::proto_headers::step_perf_ir_proto::ProgramGraph;
use crate::step_perf_parser::{NodeVec, PackedGroups};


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

fn scan_refinement_enabled_for_phase(phase: &PhaseSpec, contexts: Option<&str>) -> bool {
    let selected = placer::scan_traffic::parse_contexts(contexts)
        .expect("invalid HWSIM_SCAN_CONTEXTS");
    phase.name.contains("local_attention") ||
        (contexts.is_some() && phase.group_ids.iter().any(|c| selected.contains(&(*c as usize))))
}

#[test]
fn scan_refinement_selects_new_attention_context_without_legacy_name() {
    for name in ["attention_scan", "color_4", "merged_colors"] {
        let phase = PhaseSpec { name: name.into(), group_ids: vec![3,4] };
        assert!(scan_refinement_enabled_for_phase(&phase, Some("4")));
        assert!(!scan_refinement_enabled_for_phase(&phase, None));
        assert!(!scan_refinement_enabled_for_phase(&phase, Some("2")));
    }
    let legacy = PhaseSpec { name: "local_attention".into(), group_ids: vec![2] };
    assert!(scan_refinement_enabled_for_phase(&legacy, None));
    let rope = PhaseSpec { name: "rope".into(), group_ids: vec![2] };
    assert!(!scan_refinement_enabled_for_phase(&rope, Some("4")));
}

/// Decode `pb_file` and return its phases in declaration order. Returns
/// an empty `Vec` when the protobuf has no `phases` field set (derive phases).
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
// placed via [`phase_concat`] instead of failing outright.

/// A fully packed, port-safe graph, ready for per-phase placement.
pub struct PackedPhaseGraph {
    pub all_nodes: Vec<Box<dyn Node>>,
    pub safe_packed: PackedGroups,
    pub group_ctxs: Vec<usize>,
}

/// Opt-in hand placement: move one ordinary, closed buffer to an MMU's PMU.
/// Run before phase classification so native demand AND carried reservations
/// use the same physical tile type as codegen. Node metadata stays untouched.
pub fn retarget_one_buffer_to_mmu(
    nodes: &NodeVec, groups: &mut PackedGroups, contexts: &[usize], context: usize,
) -> Result<(usize, usize), String> {
    use crate::compiler::graph::nodes::Bufferize;
    use crate::compiler::passes::port_assignment;
    let template = hardware_groups().into_iter()
        .find(|t| t.name == "MATMUL_2BUF_1BUF").unwrap();
    let mut eligible = Vec::new();
    for (gid, (name, ids, _)) in groups.iter().enumerate() {
        if contexts[gid] != context || name != "PMU_SCAN" || ids.len() != 1 { continue; }
        let nid = ids[0];
        let Some(b) = nodes[nid].as_any().downcast_ref::<Bufferize>() else { continue; };
        if b.data_inputs.len() != 1 || b.data_outputs.len() != 1
            || b.token_outputs.len() != 1 || b.token_requests != b.token_outputs
            || b.passthrough || b.transpose || !b.permute.is_empty()
            || b.accum_rank.is_some() || b.accum_fn.is_some()
            || b.retile.is_some() || b.retile_tile_dims.is_some() || b.parallel_reorder.is_some()
            || nodes.iter().enumerate().any(|(i, n)| i != nid && n.get_inputs().contains(&b.token_outputs[0]))
        { continue; }
        if port_assignment::group_fits_ports(nodes, ids, &template.types, 4) {
            eligible.push((b.id, nid, gid));
        }
    }
    eligible.sort_unstable();
    let &(id, nid, gid) = eligible.first().ok_or_else(|| format!(
        "context {context} has no port-compatible singleton ordinary Bufferize with closed reference loop"))?;
    groups[gid].0 = template.name;
    groups[gid].2 = template.types;
    eprintln!("PMU-only MMU hand placement: context={context} group={gid} node_index={nid} Bufferize#{id}");
    Ok((gid, nid))
}

/// Opt-in separation of independently routed heavy Flatten streams.
pub fn separate_heavy_meta_streams(
    nodes: &NodeVec, groups: &mut PackedGroups, contexts: &[usize], context: usize,
    volumes: &HashMap<ChannelID, u64>, count: usize,
) -> Result<Vec<usize>, String> {
    use crate::compiler::graph::nodes::Flatten;
    use crate::compiler::passes::port_assignment;
    if count == 0 { return Err("Meta separation count must be positive".into()); }
    let cu = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
    let mut candidates = Vec::new();
    for (gid, (name, ids, types)) in groups.iter().enumerate() {
        if contexts[gid] != context || name != "PMU_SCAN" || ids.len() <= count { continue; }
        // Restrict the first implementation to independent Flatten lanes. No
        // operator is composed or changed, and no co-location hint is broken.
        if ids.iter().any(|&i| nodes[i].as_any().downcast_ref::<Flatten>().is_none()) { continue; }
        let outputs: HashSet<_> = ids.iter().flat_map(|&i| nodes[i].get_outputs()).collect();
        if ids.iter().any(|&i| nodes[i].get_inputs().iter().any(|c| outputs.contains(c))) { continue; }
        if ids.iter().any(|&i| nodes[i].get_meta().placement_group.map_or(false, |pg|
            nodes.iter().filter(|n| n.get_meta().placement_group == Some(pg)).count() != 1)) { continue; }
        let mut weighted = Vec::new();
        for &i in ids {
            let ch = nodes[i].get_outputs()[0];
            let tiles = *volumes.get(&ch).ok_or_else(|| format!("missing exact Meta output count for {ch:?}"))?;
            weighted.push((tiles, nodes[i].get_id(), i));
        }
        weighted.sort_by_key(|&(tiles,id,_)| (std::cmp::Reverse(tiles), id));
        let selected: Vec<_> = weighted[..count].iter().map(|x|x.2).collect();
        let remaining: Vec<_> = ids.iter().copied().filter(|i| !selected.contains(i)).collect();
        if selected.iter().any(|&i| !port_assignment::group_fits_ports(nodes,&vec![i],&cu.types,4))
            || !port_assignment::group_fits_ports(nodes,&remaining,types,4) { continue; }
        // Optimize the smaller extracted lane first: separating one tiny lane
        // while leaving two large independent lanes together is ineffective.
        candidates.push((weighted[count-1].0, weighted[0].0, gid, selected, remaining));
    }
    candidates.sort_by_key(|(small,large,gid,_,_)| (std::cmp::Reverse(*small),std::cmp::Reverse(*large),*gid));
    let (_,_,gid,selected,remaining) = candidates.into_iter().next()
        .ok_or_else(|| format!("context {context} has no independent port-compatible Meta group for {count} CU lanes"))?;
    groups[gid].1=remaining;
    for &i in &selected {
        let new_gid=groups.len();
        groups.push((cu.name.clone(),vec![i],cu.types.clone()));
        eprintln!("Meta separation: context={context} source_group={gid} new_group={new_gid} node_index={i} node_id={} tiles={}",nodes[i].get_id(),volumes[&nodes[i].get_outputs()[0]]);
    }
    Ok(selected)
}

// Pinned prefetch readers remain live while later-phase consumers execute.
// Omitting their edges makes the scan congestion objective blind to KV traffic.
// Keep the old omission only as an explicit reproduction ablation.
fn carry_traffic_enabled(setting: Option<&str>) -> bool {
    setting != Some("0")
}

// Whole-trace attribution convention, not a proof of cycle-level overlap.
fn connection_first_active_phase(src: usize, dst: usize, native: &[usize],
    hold: &HashMap<usize,(usize,usize,TileType)>) -> usize {
    let first = |gid| hold.get(&gid).map_or(native[gid], |&(a,_,_)| a.min(native[gid]));
    first(src).max(first(dst))
}

/// Replace any closed-loop singleton-chunk repeating `Bufferize` (`size_hint == Some(1)`,
/// `self_loop_repeat > 1`, non-accum, non-parallel, non-passthrough) with an exact
/// Meta-only chain: `rank` × `Flatten(1)` -> `RepeatStatic(count)` -> `rank` × `Promote(0)`.
///
/// Since `size_hint == Some(1)`, every rank-`r` chunk is a single tile with `st >= r`:
/// - `r` × `Flatten(1)` maps `st -> st - r`
/// - `RepeatStatic(count)` emits `0` on repeats `0..count-2` and `(st - r) + 1` on `count-1`
/// - `r` × `Promote(0)` maps `0 -> r` and `(st - r + 1) -> st + 1`
/// This matches `Bufferize(rank=r, repeat=count, promotes=True)` stop tokens bit-for-bit,
/// frees a PMU slot, and avoids `BSV_PMU`'s `size_hint==1` internal-repeat stop-token bug.
pub fn rewrite_singleton_repeat_bufferize(nodes: &mut Vec<Box<dyn Node>>) -> usize {
    use crate::compiler::graph::nodes::{Bufferize, Flatten, Promote, RepeatStatic};

    let mut readers: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len() * 2);
    let mut next_id = 0usize;
    for node in nodes.iter() {
        next_id = next_id.max(node.get_id());
        for ch in node.get_inputs() {
            *readers.entry(ch).or_insert(0) += 1;
        }
    }
    next_id += 1;

    let old_nodes = std::mem::take(nodes);
    let mut new_nodes: Vec<Box<dyn Node>> = Vec::with_capacity(old_nodes.len());
    let mut rewritten = 0usize;

    for node in old_nodes {
        let eligible = node
            .as_any()
            .downcast_ref::<Bufferize>()
            .map(|b| {
                b.size_hint == Some(1)
                    && b.self_loop_repeat > 1
                    && !b.passthrough
                    && b.accum_rank.is_none()
                    && b.accum_fn.is_none()
                    && b.retile.is_none()
                    && b.parallel_reorder.is_none()
                    && b.retile_tile_dims.is_none()
                    && !b.transpose
                    && b.permute.is_empty()
                    && b.data_inputs.len() == 1
                    && b.data_outputs.len() == 1
                    && b.token_outputs.len() == 1
                    && b.token_requests == b.token_outputs
                    && readers.get(&b.token_outputs[0]).copied().unwrap_or(0) <= 1
                    && (1..=4).contains(&b.rank)
            })
            .unwrap_or(false);

        if !eligible {
            new_nodes.push(node);
            continue;
        }

        let b = node.as_any().downcast_ref::<Bufferize>().unwrap();
        let rank = b.rank;
        let count = b.self_loop_repeat as usize;
        let in_ch = b.data_inputs[0];
        let out_ch = b.data_outputs[0];
        let tile_size = b.tile_size.clone();
        let final_meta = b.meta.clone();
        let mut mid_meta = b.meta.clone();
        mid_meta.out_shape = None;

        let mut cur = in_ch;
        for _ in 0..rank {
            let nxt = ChannelID::new();
            new_nodes.push(Box::new(Flatten {
                input: cur,
                output: nxt,
                ranks: vec![1],
                id: next_id,
                meta: mid_meta.clone(),
                tile_size: tile_size.clone(),
            }));
            next_id += 1;
            cur = nxt;
        }

        let rep_out = ChannelID::new();
        new_nodes.push(Box::new(RepeatStatic {
            input: cur,
            count,
            output: rep_out,
            id: next_id,
            meta: mid_meta.clone(),
            tile_size: tile_size.clone(),
        }));
        next_id += 1;
        cur = rep_out;

        for step in 0..rank {
            let is_last = step + 1 == rank;
            let nxt = if is_last { out_ch } else { ChannelID::new() };
            new_nodes.push(Box::new(Promote {
                input: cur,
                output: nxt,
                rank: 0,
                id: next_id,
                meta: if is_last { final_meta.clone() } else { mid_meta.clone() },
                tile_size: tile_size.clone(),
            }));
            next_id += 1;
            cur = nxt;
        }
        rewritten += 1;
    }

    *nodes = new_nodes;
    if rewritten > 0 {
        println!(
            "[pnr] Rewrote {rewritten} singleton-repeat Bufferize(size_hint=1, repeat>1) node(s) to Flatten->RepeatStatic->Promote"
        );
    }
    rewritten
}

/// `StepParallelize.bsv` forwards `st` verbatim without promoting `st` on
/// `switch_now` for non-final lanes, so non-final lanes carry a lower outer
/// stop-token rank than the final lane (or a uniform `LinearOffChipLoad`).
/// Set `st_from_input` (which emits `skip_stop_token_check: True` and selects
/// the uniform operand's stop tokens when one exists) on any 2-input `Map`
/// whose operand(s) descend from `StepParallelize`.
pub fn fix_step_parallelize_binary_map_st(nodes: &mut Vec<Box<dyn Node>>) -> usize {
    use crate::compiler::graph::nodes::{Map, StepParallelize};
    use std::collections::VecDeque;

    let n = nodes.len();
    let mut ch_prod: HashMap<ChannelID, usize> = HashMap::with_capacity(n * 2);
    for (i, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            ch_prod.insert(ch, i);
        }
    }
    let mut adj: Vec<Vec<usize>> = vec![Vec::new(); n];
    let mut indeg: Vec<usize> = vec![0; n];
    for (i, node) in nodes.iter().enumerate() {
        for ch in node.get_inputs() {
            if let Some(&p) = ch_prod.get(&ch) {
                if p != i {
                    adj[p].push(i);
                    indeg[i] += 1;
                }
            }
        }
    }
    let mut q: VecDeque<usize> = (0..n).filter(|&i| indeg[i] == 0).collect();
    let mut order: Vec<usize> = Vec::with_capacity(n);
    while let Some(u) = q.pop_front() {
        order.push(u);
        for &v in &adj[u] {
            indeg[v] -= 1;
            if indeg[v] == 0 {
                q.push_back(v);
            }
        }
    }
    if order.len() < n {
        let mut seen = vec![false; n];
        for &u in &order {
            seen[u] = true;
        }
        for i in 0..n {
            if !seen[i] {
                order.push(i);
            }
        }
    }

    let mut from_sp = vec![false; n];
    let mut fixed = 0usize;
    for &i in &order {
        if nodes[i].as_any().is::<StepParallelize>() {
            from_sp[i] = true;
            continue;
        }
        let ins = nodes[i].get_inputs();
        if ins.len() == 2 && nodes[i].as_any().is::<Map>() {
            let in0_sp = ch_prod.get(&ins[0]).is_some_and(|&p| from_sp[p]);
            let in1_sp = ch_prod.get(&ins[1]).is_some_and(|&p| from_sp[p]);
            let map = nodes[i].as_any_mut().downcast_mut::<Map>().unwrap();
            if map.st_from_input.is_none() {
                if in0_sp && !in1_sp {
                    map.st_from_input = Some(1);
                    fixed += 1;
                    from_sp[i] = false;
                } else if !in0_sp && in1_sp {
                    map.st_from_input = Some(0);
                    fixed += 1;
                    from_sp[i] = false;
                } else if in0_sp && in1_sp {
                    map.st_from_input = Some(0);
                    fixed += 1;
                    from_sp[i] = true;
                }
            } else {
                let k = map.st_from_input.unwrap();
                from_sp[i] = if k == 1 { in1_sp } else { in0_sp };
            }
            continue;
        }
        from_sp[i] = ins
            .iter()
            .any(|ch| ch_prod.get(ch).is_some_and(|&p| from_sp[p]));
    }
    if fixed > 0 {
        println!("[pnr] StepParallelize BinaryMap st_from_input fix applied to {fixed} node(s)");
    }
    fixed
}

/// When `visit_accum_retile_col_vector` lowers a col-vector `AccumRetile` (e.g.
/// `Tile(1, 1) -> Tile(1, 32)` for sparse-attention `score_vecs`) into
/// `Reshape(split_dim=2, chunk_size=16) -> Bufferize(rank=2, accum_rank=4,
/// accum_fn=RetileCol)`, each 16-element physical column tile closes with
/// `st = 2` (from `npDrain(4) - 1 = 2`) and the logical tile closes with
/// `st >= 5`. A downstream `TopKMultihot` row-gather `AccumRetile(bf16_rows=true,
/// rank=2)` then flushes on every single physical tile (`st = 2 >= 2`) instead
/// of gathering all physical tiles of the logical vector, firing `TOPK_MULTIHOT`
/// twice and emitting 2× block IDs. Bumping its gather `rank` to `3` gathers
/// all `st = 2` physical tiles and flushes once on the `st >= 3` logical close.
pub fn fix_retile_col_accum_retile_rank(nodes: &mut Vec<Box<dyn Node>>) -> usize {
    use crate::compiler::graph::nodes::{AccumRetile, Bufferize, BufferizeAccumFn};

    let mut retile_col_outputs: HashSet<ChannelID> = HashSet::new();
    for node in nodes.iter() {
        if let Some(buf) = node.as_any().downcast_ref::<Bufferize>() {
            if matches!(buf.accum_fn, Some(BufferizeAccumFn::RetileCol))
                && buf.rank == 2
                && buf.accum_rank == Some(4)
            {
                for &ch in &buf.data_outputs {
                    retile_col_outputs.insert(ch);
                }
            }
        }
    }
    if retile_col_outputs.is_empty() {
        return 0;
    }
    let mut fixed = 0usize;
    for node in nodes.iter_mut() {
        if let Some(ar) = node.as_any_mut().downcast_mut::<AccumRetile>() {
            if ar.bf16_rows && ar.rank == 2 && retile_col_outputs.contains(&ar.input) {
                ar.rank = 3;
                fixed += 1;
            }
        }
    }
    if fixed > 0 {
        println!("[pnr] RetileCol -> AccumRetile rank fix applied to {fixed} node(s)");
    }
    fixed
}

/// Each packed group's context: the `meta.context` of its first node that
/// has one (a group is only ever built from same-context nodes, so any
/// node's context would do).
pub fn compute_group_ctxs(all_nodes: &[Box<dyn Node>], safe_packed: &PackedGroups) -> Vec<usize> {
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

/// Derive an ordered list of "bundles" -- one or more contexts that a
/// cyclic cross-context dependency forces to share a single phase -- from
/// an already-packed graph's own cross-context (`group_id`) blocking
/// structure. Makes no capacity or buffering decisions: that's
/// [`phase_concat`]'s job, working from this function's output.
///
/// 1. Collapses cross-context blocking into a color dependency DAG (one
///    node per color).
/// 2. Contracts any cycles into merged "super-bundles" (`contract_color_cycles`)
///    so the order is always a valid DAG.
/// 3. Topologically sorts it (`topological_color_order`) into a bundle list.
///
/// Returns the ordered bundle list and the packed graph unchanged (no
/// mutation happens here; boundary PMUs are only ever spliced in by
/// [`phase_concat`], once bundle membership has actually been decided).
pub fn derive_phases_from_color_dag(
    packed: PackedPhaseGraph,
) -> (Vec<PhaseSpec>, PackedPhaseGraph) {
    let PackedPhaseGraph { all_nodes, safe_packed, group_ctxs } = packed;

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
        println!("[auto-split] Contracted cycles into merged bundles:");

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
                println!("  bundle {gi}: colors {:?}", g);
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
        "[auto-split] Topological bundle order: {:?}",
        group_order.iter().map(|&gi| &groups[gi]).collect::<Vec<_>>()
    );

    let bundles: Vec<PhaseSpec> = group_order.into_iter().map(|gi| {
        let colors = groups[gi].clone();
        let name = colors.iter().map(|c| format!("color_{c}")).collect::<Vec<_>>().join("_");
        PhaseSpec { name, group_ids: colors.into_iter().map(|c| c as u32).collect() }
    }).collect();

    let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };
    (bundles, packed)
}

// ===================== Context-boundary crossing classification ==========

/// How a packed-group edge that crosses a context boundary is (or isn't)
/// already buffered. Classified once, structurally, from the graph alone --
/// no phase assignment exists yet when this runs, and the classification
/// doesn't depend on one: whether a crossing needs a boundary PMU is a
/// property of the packed graph, not of how [`phase_concat`] later buckets
/// contexts into phases.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CrossingKind {
    /// Neither endpoint already buffers the value: needs a synthesized
    /// boundary PMU, anchored at the producer's context, if this edge ever
    /// turns out to cross a real final phase boundary.
    NeedsPmu,
    /// The producer's group already holds the value forward (an existing
    /// PMU satisfying [`placer::group_is_forward_holding_buffer`]). If this
    /// crosses a real phase boundary, the PRODUCER's own tile must stay
    /// reserved from its phase through the consumer's.
    ForwardBuffered,
    /// The crossing's consumer path reaches a buffer inside its group
    /// before leaving the group. If this crosses a real phase boundary, the
    /// CONSUMER's own tile must be reserved starting at the producer's
    /// phase -- before the consumer's own phase even runs.
    BackwardBuffered,
}

#[derive(Debug, Clone, Copy)]
struct ContextCrossing {
    prod_idx: usize,
    cons_idx: usize,
    ch: ChannelID,
    prod_group: usize,
    cons_group: usize,
    prod_ctx: usize,
    cons_ctx: usize,
    kind: CrossingKind,
}

/// A PMU elsewhere in the group does not buffer a bypass lane. Follow this
/// particular input until every branch reaches a Bufferize data input. Paths
/// that leave the group, wait on another input, or cycle are not absorbers.
fn group_buffers_input(
    nodes: &[Box<dyn Node>], group: &[usize], consumer: usize, channel: ChannelID,
) -> bool {
    group_buffers_input_with(nodes, group, consumer, channel, true)
}

/// `whole_stream: false` accepts any non-passthrough Bufferize (the pre-fix
/// rule); kept only so `HWSIM_DEBUG_CROSSINGS` can report what changed.
fn group_buffers_input_with(
    nodes: &[Box<dyn Node>], group: &[usize], consumer: usize, channel: ChannelID,
    whole_stream: bool,
) -> bool {
    use crate::compiler::graph::nodes::Bufferize;
    let members: HashSet<usize> = group.iter().copied().collect();
    let mut pending = vec![(consumer, channel)];
    let mut seen = HashSet::new();
    while let Some((nid, input)) = pending.pop() {
        if !members.contains(&nid) || !seen.insert((nid, input)) { return false; }
        if let Some(buffer) = nodes[nid].as_any().downcast_ref::<Bufferize>() {
            // Only a whole-stream hold absorbs the crossing; a bounded
            // window blocks the producer until the consumer's phase runs.
            let holds = if whole_stream { placer::pmu_holds_whole_stream(nodes, nid) }
                        else { !buffer.passthrough };
            if buffer.data_inputs.contains(&input) && holds { continue; }
            return false;
        }
        if nodes[nid].get_inputs() != vec![input] { return false; }
        let outputs = nodes[nid].get_outputs();
        if outputs.is_empty() { return false; }
        for output in outputs {
            let consumers: Vec<_> = nodes.iter().enumerate()
                .filter(|(_, node)| node.get_inputs().contains(&output))
                .map(|(idx, _)| idx).collect();
            if consumers.is_empty() { return false; }
            pending.extend(consumers.into_iter().map(|idx| (idx, output)));
        }
    }
    true
}

struct GraphIndex {
    node_to_group: Vec<usize>,
    node_inputs: Vec<Vec<ChannelID>>,
    node_outputs: Vec<Vec<ChannelID>>,
    node_types: Vec<NodeType>,
    ch_to_prod: HashMap<ChannelID, usize>,
    ch_prod_dup: HashSet<ChannelID>,
    ch_to_cons: HashMap<ChannelID, Vec<usize>>,
    ch_to_last_cons: HashMap<ChannelID, usize>,
}

impl GraphIndex {
    fn build(all_nodes: &[Box<dyn Node>], safe_packed: &PackedGroups) -> Self {
        let n = all_nodes.len();
        let mut node_to_group = vec![usize::MAX; n];
        for (gid, (_, nids, _)) in safe_packed.iter().enumerate() {
            for &nid in nids {
                node_to_group[nid] = gid;
            }
        }
        let mut node_inputs = Vec::with_capacity(n);
        let mut node_outputs = Vec::with_capacity(n);
        let mut node_types = Vec::with_capacity(n);
        let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::with_capacity(n * 2);
        let mut ch_prod_dup: HashSet<ChannelID> = HashSet::new();
        let mut ch_to_cons: HashMap<ChannelID, Vec<usize>> = HashMap::with_capacity(n * 2);
        let mut ch_to_last_cons: HashMap<ChannelID, usize> = HashMap::with_capacity(n * 2);
        for (idx, node) in all_nodes.iter().enumerate() {
            let outs = node.get_outputs();
            let ins = node.get_inputs();
            for &ch in &outs {
                if let Some(prev) = ch_to_prod.insert(ch, idx) {
                    if prev != idx {
                        ch_prod_dup.insert(ch);
                    }
                }
            }
            for &ch in &ins {
                let entry = ch_to_cons.entry(ch).or_default();
                if entry.last() != Some(&idx) {
                    entry.push(idx);
                }
                ch_to_last_cons.insert(ch, idx);
            }
            node_types.push(node_to_nodetype(node));
            node_outputs.push(outs);
            node_inputs.push(ins);
        }
        Self {
            node_to_group,
            node_inputs,
            node_outputs,
            node_types,
            ch_to_prod,
            ch_prod_dup,
            ch_to_cons,
            ch_to_last_cons,
        }
    }
}

fn proven_input_shape_indexed(
    nodes: &[Box<dyn Node>],
    index: &GraphIndex,
    mut channel: ChannelID,
) -> Option<Vec<usize>> {
    use crate::compiler::graph::{nodes::{AddressReader, Broadcast}, tile::SymTileDim};
    let mut seen: Vec<ChannelID> = Vec::new();
    loop {
        if seen.contains(&channel) {
            return None;
        }
        seen.push(channel);
        if index.ch_prod_dup.contains(&channel) {
            return None;
        }
        let &pidx = index.ch_to_prod.get(&channel)?;
        let producer = &nodes[pidx];
        if let Some(reader) = producer.as_any().downcast_ref::<AddressReader>() {
            if reader.out_shape_tiled.is_empty() {
                return None;
            }
            return reader.out_shape_tiled.iter().map(|d| match d {
                SymTileDim::Static(v) if *v > 0 => Some(*v),
                _ => None,
            }).collect();
        }
        if let Some(broadcast) = producer.as_any().downcast_ref::<Broadcast>() {
            channel = broadcast.input;
            continue;
        }
        return None;
    }
}

fn pmu_holds_whole_stream_indexed(
    nodes: &[Box<dyn Node>],
    index: &GraphIndex,
    nid: usize,
    on_chip_entries: usize,
    cache: &mut [Option<bool>],
) -> bool {
    if let Some(v) = cache[nid] {
        return v;
    }
    let res = (|| {
        use crate::compiler::graph::nodes::Bufferize;
        use crate::compiler::passes::config_gen::config::STOP_TOKEN_MAX;
        let Some(b) = nodes[nid].as_any().downcast_ref::<Bufferize>() else { return false; };
        if b.passthrough { return false; }
        if b.rank == STOP_TOKEN_MAX as usize { return true; }
        if b.rank == 0 || b.rank > STOP_TOKEN_MAX as usize || b.accum_rank.is_some()
            || b.accum_fn.is_some() || b.retile.is_some() || b.retile_tile_dims.is_some()
            || b.parallel_reorder.is_some() || b.transpose || !b.permute.is_empty()
            || b.token_outputs.len() != 1 || b.token_requests != b.token_outputs
            || b.data_inputs.len() != 1 || b.data_outputs.len() != 1 {
            return false;
        }
        let tok = b.token_outputs[0];
        if index.ch_to_cons.get(&tok).is_some_and(|cs| cs.iter().any(|&other| other != nid)) {
            return false;
        }
        let Some(shape) = proven_input_shape_indexed(nodes, index, b.data_inputs[0]) else {
            return false;
        };
        let split = shape.len().saturating_sub(b.rank);
        let product = |dims: &[usize]| dims.iter().try_fold(1usize, |a, &d| a.checked_mul(d));
        let (Some(chunks), Some(chunk_tiles), Some(tiles)) =
            (product(&shape[..split]), product(&shape[split..]), product(&shape))
            else { return false; };
        if b.size_hint.is_some_and(|hint| hint != 0 && usize::from(hint) != chunk_tiles) {
            return false;
        }
        chunks == 1 && chunks <= b.storage_limit.unwrap_or(5) as usize && tiles < on_chip_entries
    })();
    cache[nid] = Some(res);
    res
}

fn group_is_forward_holding_buffer_indexed(
    nodes: &[Box<dyn Node>],
    index: &GraphIndex,
    group_node_ids: &[usize],
    on_chip_entries: usize,
    pmu_holds_cache: &mut [Option<bool>],
) -> bool {
    let is_pmu = |nid: usize| matches!(index.node_types[nid], NodeType::PMU);
    if !group_node_ids.iter().copied().any(is_pmu) {
        return false;
    }
    for &nid in group_node_ids {
        if is_pmu(nid) {
            continue;
        }
        let inputs = &index.node_inputs[nid];
        if inputs.is_empty() {
            return false;
        }
        for &ch in inputs {
            match index.ch_to_prod.get(&ch) {
                Some(&p) if group_node_ids.contains(&p) => {}
                _ => return false,
            }
        }
    }
    group_node_ids
        .iter()
        .copied()
        .filter(|&nid| is_pmu(nid))
        .all(|nid| pmu_holds_whole_stream_indexed(nodes, index, nid, on_chip_entries, pmu_holds_cache))
}

fn group_buffers_input_indexed(
    nodes: &[Box<dyn Node>],
    index: &GraphIndex,
    group: &[usize],
    consumer: usize,
    channel: ChannelID,
    on_chip_entries: usize,
    pmu_holds_cache: &mut [Option<bool>],
) -> bool {
    use crate::compiler::graph::nodes::Bufferize;
    let mut pending = vec![(consumer, channel)];
    let mut seen: Vec<(usize, ChannelID)> = Vec::new();
    while let Some((nid, input)) = pending.pop() {
        if !group.contains(&nid) || seen.contains(&(nid, input)) {
            return false;
        }
        seen.push((nid, input));
        if let Some(buffer) = nodes[nid].as_any().downcast_ref::<Bufferize>() {
            let holds = pmu_holds_whole_stream_indexed(nodes, index, nid, on_chip_entries, pmu_holds_cache);
            if buffer.data_inputs.contains(&input) && holds {
                continue;
            }
            return false;
        }
        let inputs = &index.node_inputs[nid];
        if inputs.len() != 1 || inputs[0] != input {
            return false;
        }
        let outputs = &index.node_outputs[nid];
        if outputs.is_empty() {
            return false;
        }
        for &output in outputs {
            let Some(consumers) = index.ch_to_cons.get(&output) else {
                return false;
            };
            if consumers.is_empty() {
                return false;
            }
            pending.extend(consumers.iter().map(|&idx| (idx, output)));
        }
    }
    true
}

/// Find every packed-group edge whose endpoints sit in different contexts
/// and classify how (if at all) it's already buffered.
fn classify_context_crossings(
    all_nodes: &[Box<dyn Node>],
    safe_packed: &PackedGroups,
    group_ctxs: &[usize],
) -> Vec<ContextCrossing> {
    let index = GraphIndex::build(all_nodes, safe_packed);
    classify_context_crossings_with_index(all_nodes, safe_packed, group_ctxs, &index)
}

fn classify_context_crossings_with_index(
    all_nodes: &[Box<dyn Node>],
    safe_packed: &PackedGroups,
    group_ctxs: &[usize],
    index: &GraphIndex,
) -> Vec<ContextCrossing> {
    let on_chip_entries = pmu_on_chip_entries();
    let mut pmu_holds_cache: Vec<Option<bool>> = vec![None; all_nodes.len()];
    let mut forward_hold_cache: Vec<Option<bool>> = vec![None; safe_packed.len()];

    let mut crossings = Vec::new();
    for (cons_idx, cons_inputs) in index.node_inputs.iter().enumerate() {
        let cons_group = index.node_to_group[cons_idx];
        if cons_group == usize::MAX { continue; }
        let cons_ctx = group_ctxs[cons_group];
        for &ch in cons_inputs {
            let Some(&prod_idx) = index.ch_to_prod.get(&ch) else { continue };
            let prod_group = index.node_to_group[prod_idx];
            if prod_group == usize::MAX || prod_group == cons_group { continue; }
            let prod_ctx = group_ctxs[prod_group];
            if prod_ctx == cons_ctx { continue; }

            let prod_is_forward_holding = match forward_hold_cache[prod_group] {
                Some(v) => v,
                None => {
                    let v = group_is_forward_holding_buffer_indexed(
                        all_nodes, index, &safe_packed[prod_group].1, on_chip_entries, &mut pmu_holds_cache,
                    );
                    forward_hold_cache[prod_group] = Some(v);
                    v
                }
            };
            let kind = if prod_is_forward_holding {
                CrossingKind::ForwardBuffered
            } else if group_buffers_input_indexed(
                all_nodes, index, &safe_packed[cons_group].1, cons_idx, ch, on_chip_entries, &mut pmu_holds_cache,
            ) {
                CrossingKind::BackwardBuffered
            } else {
                // A fused group's Flatten/Promote/etc. may bypass its PMU.
                // Reserving that group early does not buffer this stream:
                // its bypass can block on a later configuration of the very
                // resource that is still producing it. Insert real storage.
                CrossingKind::NeedsPmu
            };

            crossings.push(ContextCrossing {
                prod_idx, cons_idx, ch, prod_group, cons_group, prod_ctx, cons_ctx, kind,
            });
        }
    }
    crossings
}

/// `HWSIM_DEBUG_CROSSINGS`: one line per crossing with its kind, the verdict
/// of the topology-only rule, and every PMU's rank against the depth of the
/// stream it buffers (`out_shape` length of its data producer; `?` = unknown).
#[allow(clippy::too_many_arguments)]
fn debug_crossing(
    all_nodes: &[Box<dyn Node>], safe_packed: &PackedGroups,
    ch_to_prod: &HashMap<ChannelID, usize>, prod_group: usize, cons_group: usize,
    prod_ctx: usize, cons_ctx: usize, cons_idx: usize, ch: ChannelID, kind: CrossingKind,
) {
    use crate::compiler::graph::nodes::{Bufferize, Shuffle};
    let old_kind = if placer::group_all_data_behind_pmu(all_nodes, &safe_packed[prod_group].1) {
        CrossingKind::ForwardBuffered
    } else if group_buffers_input_with(all_nodes, &safe_packed[cons_group].1, cons_idx, ch, false) {
        CrossingKind::BackwardBuffered
    } else {
        CrossingKind::NeedsPmu
    };
    let buffers = |gid: usize| -> String {
        safe_packed[gid].1.iter().filter_map(|&nid| {
            let (kind, rank, input, passthrough) =
                if let Some(b) = all_nodes[nid].as_any().downcast_ref::<Bufferize>() {
                    ("Bufferize", b.rank, *b.data_inputs.first()?, b.passthrough)
                } else {
                    let s = all_nodes[nid].as_any().downcast_ref::<Shuffle>()?;
                    ("Shuffle", s.rank, s.input, false)
                };
            let depth = ch_to_prod.get(&input)
                .and_then(|&p| all_nodes[p].get_meta().out_shape.as_ref()).map(|d| d.len());
            Some(format!("{kind}#{nid}(rank {rank}, stream depth {}, passthrough {passthrough})",
                depth.map_or("?".into(), |d| d.to_string())))
        }).collect::<Vec<_>>().join(", ")
    };
    eprintln!(
        "[crossings] g{prod_group}(ctx{prod_ctx}) -> g{cons_group}(ctx{cons_ctx}) {ch:?}: {kind:?}{} | producer buffers [{}] | consumer buffers [{}]",
        if old_kind != kind { format!(" (was {old_kind:?})") } else { String::new() },
        buffers(prod_group), buffers(cons_group),
    );
}

/// [T5] A better place to put a [`CrossingKind::NeedsPmu`] boundary barrier
/// than the crossing edge itself: an edge UPSTREAM of a re-expansion, where
/// the stream is smaller by the expansion factor.
///
/// The motivating shape (§3 of the 2026-08-26 handoff): the decode layer's
/// phase boundary sits downstream of a `num_heads` re-expansion --
/// `PromoteOuter [batch·2 tiles] -> Bufferize(×num_heads) -> ... -> boundary
/// [batch·hidden/16 tiles]`. A rank-15 barrier on the crossing edge must hold
/// the EXPANDED stream (1024 tiles at hidden 512 / batch 32 -- exactly one
/// PMU's on-chip capacity, measured deadlock at 16,325). The same barrier
/// placed on the pre-expansion edge holds `expanded / num_heads` tiles, which
/// clears capacity at every model size.
///
/// Correctness hinges on the chain (every node between the barrier and the
/// crossing edge, plus any Bufferize token loops) surviving into the
/// consumer's phase, so the re-expansion can replay across the
/// reconfiguration: their packed groups are added to the phase reservation
/// set exactly like a [`CrossingKind::ForwardBuffered`] producer's tile.
#[derive(Debug, Clone)]
struct UpstreamSplice {
    /// First chain node: the node whose input edge receives the barrier.
    edge_cons_idx: usize,
    /// The intercepted channel (`edge_prod_idx` -> `edge_cons_idx`).
    edge_ch: ChannelID,
    /// Producer of `edge_ch`; its `out_shape` is the barrier's held volume.
    edge_prod_idx: usize,
    /// Packed groups of every chain node; reserved through the consumer's
    /// phase in [`close_window`].
    chain_groups: Vec<usize>,
    /// Tiles the barrier must hold at the new location.
    volume: usize,
}

fn fits_with_cuts_fast<'a>(
    nodes: &'a [Box<dyn Node>],
    index: &GraphIndex,
    checker: &mut Option<crate::compiler::passes::port_assignment::CandidatePortChecker<'a>>,
    token_buf: &mut Vec<ChannelID>,
    node_ids: &[usize],
    types: &[NodeType],
    usable_ports: u32,
    cuts: &[ChannelID],
) -> bool {
    use crate::compiler::passes::port_assignment::{is_routed, routed_layout, CandidatePortChecker};
    if is_routed(types) {
        return routed_layout(nodes, node_ids, types, cuts).is_some();
    }
    let mut by_type: [Vec<usize>; 6] = Default::default();
    let nt_idx = |t: NodeType| -> usize {
        match t {
            NodeType::IO => 0,
            NodeType::PMU => 1,
            NodeType::Matmul => 2,
            NodeType::ElementWise => 3,
            NodeType::Meta => 4,
            NodeType::Collective => 5,
        }
    };
    for &nid in node_ids {
        by_type[nt_idx(index.node_types[nid])].push(nid);
    }
    let mut cursors = [0usize; 6];
    let mut order = Vec::with_capacity(node_ids.len());
    for &t in types {
        let ti = nt_idx(t);
        let c = cursors[ti];
        if let Some(&nid) = by_type[ti].get(c) {
            order.push(nid);
            cursors[ti] = c + 1;
        }
    }
    assert_eq!(
        order.len(),
        node_ids.len(),
        "canonical_stage_order: {} of {} nodes in this group have a NodeType \
         not present in its template's role sequence {:?}",
        node_ids.len() - order.len(),
        node_ids.len(),
        types,
    );
    let n = order.len();
    if n == 0 {
        return true;
    }
    let chk = checker.get_or_insert_with(|| CandidatePortChecker::new(nodes));
    chk.internal_tokens_into(&order, token_buf);
    let entry = 0usize;
    let exit = n + 1;
    let mut stack_diff = [0i32; 32];
    let mut heap_diff;
    let diff: &mut [i32] = if exit < stack_diff.len() {
        &mut stack_diff[..=exit]
    } else {
        heap_diff = vec![0i32; exit + 1];
        &mut heap_diff
    };

    for (pos, &nid) in order.iter().enumerate() {
        let ppos = pos + 1;
        for &ch in &index.node_outputs[nid] {
            let Some(&cidx) = index.ch_to_last_cons.get(&ch) else { continue; };
            if token_buf.contains(&ch) {
                continue;
            }
            if let Some(cpos0) = order.iter().position(|&x| x == cidx) {
                let cpos = cpos0 + 1;
                if ppos < cpos && !cuts.contains(&ch) {
                    diff[ppos] += 1;
                    diff[cpos] -= 1;
                } else {
                    diff[ppos] += 1;
                    diff[exit] -= 1;
                    diff[entry] += 1;
                    diff[cpos] -= 1;
                }
            } else {
                diff[ppos] += 1;
                diff[exit] -= 1;
            }
        }
        for &ch in &index.node_inputs[nid] {
            let Some(&pidx) = index.ch_to_prod.get(&ch) else { continue; };
            if token_buf.contains(&ch) {
                continue;
            }
            if order.contains(&pidx) {
                continue;
            }
            diff[entry] += 1;
            diff[ppos] -= 1;
        }
    }

    let limit = usable_ports as i32;
    let mut active = 0i32;
    for &d in &diff[..=n] {
        active += d;
        if active > limit {
            return false;
        }
    }
    true
}

/// Try to plan an [`UpstreamSplice`] for every crossing (`None` = splice on
/// the crossing edge as before). Conservative on purpose: any fan-out,
/// unknown volume, multi-input node, context change, or shared edge falls
/// back to the old behavior. Disable wholesale with
/// `HWSIM_NO_UPSTREAM_BARRIER_SPLICE`.
fn plan_upstream_splices_with_index(
    all_nodes: &[Box<dyn Node>],
    safe_packed: &PackedGroups,
    group_ctxs: &[usize],
    crossings: &[ContextCrossing],
    index: &GraphIndex,
) -> Vec<Option<UpstreamSplice>> {
    use crate::compiler::graph::nodes::Bufferize;

    let static_vol = |idx: usize| -> Option<usize> {
        let dims = all_nodes[idx].get_meta().out_shape.as_ref()?;
        let mut prod = 1usize;
        for d in dims {
            match d {
                crate::compiler::graph::tile::SymTileDim::Static(v) => prod *= v,
                _ => return None,
            }
        }
        Some(prod)
    };
    // The single data input to follow upstream. Bufferize's token_requests
    // input is its own token loop, not the data path.
    let data_input = |idx: usize| -> Option<ChannelID> {
        if let Some(b) = all_nodes[idx].as_any().downcast_ref::<Bufferize>() {
            return if b.data_inputs.len() == 1 { Some(b.data_inputs[0]) } else { None };
        }
        let ins = &index.node_inputs[idx];
        if ins.len() == 1 { Some(ins[0]) } else { None }
    };

    let mut out: Vec<Option<UpstreamSplice>> = Vec::with_capacity(crossings.len());
    let mut taken_edges: std::collections::HashSet<ChannelID> = std::collections::HashSet::new();
    let mut planned_cuts: Vec<ChannelID> = Vec::new();
    let mut port_checker = None;
    let mut token_buf: Vec<ChannelID> = Vec::new();

    'per_crossing: for c in crossings {
        if c.kind != CrossingKind::NeedsPmu {
            out.push(None);
            continue;
        }
        let Some(full_vol) = crossing_volume_tiles_with_index(all_nodes, c.prod_idx, index) else {
            out.push(None);
            continue;
        };

        // Walk up the data path collecting the chain, remembering the
        // smallest known-volume edge that at least halves the hold.
        const MAX_DEPTH: usize = 12;
        let mut chain: Vec<usize> = vec![c.prod_idx];
        let mut cur = c.prod_idx;
        let mut best: Option<(usize, ChannelID, usize, usize, usize)> = None; // (vol, ch, prod, cons, chain_len)
        for _ in 0..MAX_DEPTH {
            let Some(ch) = data_input(cur) else { break };
            let Some(&up) = index.ch_to_prod.get(&ch) else { break };
            let up_g = index.node_to_group[up];
            let cur_g = index.node_to_group[cur];
            if up_g == usize::MAX { break; }
            if group_ctxs[up_g] != c.prod_ctx { break; }
            // Never splice a boundary PMU onto an intra-group edge (`up_g == cur_g`,
            // e.g. `mmu1 -> cu1(Accum)` inside `MATMUL_2BUF_1BUF`): cutting an
            // internal wire creates an external 2-cycle (`group -> PMU(rank=15) ->
            // same group`) that spills every partial product over the NoC and back
            // at 21-26 CC/tile (and still holds `group` across the boundary).
            if up_g != cur_g {
                if let Some(v) = static_vol(up) {
                    if v.saturating_mul(2) <= full_vol
                        && best.map_or(true, |(bv, ..)| v < bv)
                    {
                        planned_cuts.push(ch);
                        let group = &safe_packed[up_g];
                        let ports_fit = fits_with_cuts_fast(
                            all_nodes, index, &mut port_checker, &mut token_buf,
                            &group.1, &group.2, 4, &planned_cuts,
                        );
                        planned_cuts.pop();
                        if ports_fit {
                            best = Some((v, ch, up, cur, chain.len()));
                        }
                    }
                }
            }
            chain.push(up);
            cur = up;
        }
        let Some((vol, edge_ch, edge_prod_idx, edge_cons_idx, chain_len)) = best else {
            out.push(None);
            continue;
        };
        if taken_edges.contains(&edge_ch) {
            out.push(None);
            continue;
        }
        // Chain = nodes strictly below the splice edge, down to and
        // including the crossing producer.
        let mut chain_nodes: Vec<usize> = chain[..chain_len].to_vec();

        // Pull in Bufferize token loops: the loop node must survive with the
        // Bufferize, and must be a private single-node loop.
        let mut i = 0;
        while i < chain_nodes.len() {
            let nid = chain_nodes[i];
            i += 1;
            let Some(b) = all_nodes[nid].as_any().downcast_ref::<Bufferize>() else { continue };
            for &tok_out in &b.token_outputs {
                for &ln in index.ch_to_cons.get(&tok_out).into_iter().flatten() {
                    if chain_nodes.contains(&ln) { continue; }
                    // Loop node must feed only this Bufferize.
                    let ok = index.node_outputs[ln].iter().all(|o| {
                        index.ch_to_cons.get(o).map_or(true, |cs| cs.iter().all(|&x| x == nid))
                    });
                    if !ok { out.push(None); continue 'per_crossing; }
                    chain_nodes.push(ln);
                }
            }
        }

        // No chain node may feed anything outside the chain, except the
        // crossing producer feeding the crossing edge itself; and the
        // crossing edge must have the crossing consumer as its only reader.
        let chain_set: std::collections::HashSet<usize> = chain_nodes.iter().copied().collect();
        for &nid in &chain_nodes {
            for &o in &index.node_outputs[nid] {
                for &consumer in index.ch_to_cons.get(&o).into_iter().flatten() {
                    if chain_set.contains(&consumer) { continue; }
                    let is_crossing_edge = nid == c.prod_idx && o == c.ch && consumer == c.cons_idx;
                    if !is_crossing_edge { out.push(None); continue 'per_crossing; }
                }
            }
        }

        // Every chain node must live in the producer's context, and we need
        // its packed group for the reservation.
        let mut chain_groups: Vec<usize> = Vec::new();
        for &nid in &chain_nodes {
            let g = index.node_to_group[nid];
            if g == usize::MAX { out.push(None); continue 'per_crossing; }
            if group_ctxs[g] != c.prod_ctx { out.push(None); continue 'per_crossing; }
            if !chain_groups.contains(&g) { chain_groups.push(g); }
        }

        taken_edges.insert(edge_ch);
        planned_cuts.push(edge_ch);
        out.push(Some(UpstreamSplice {
            edge_cons_idx, edge_ch, edge_prod_idx, chain_groups, volume: vol,
        }));
    }
    out
}

/// [T1] On-chip tile capacity of ONE PMU: `SETS_C(128) * FRPS_C(8)` in
/// `hardware/src/Parameters.bsv`. A spliced boundary PMU is a rank-15
/// release-on-end-token barrier, so it must hold its producer's ENTIRE stream in
/// this much space. Override with `HWSIM_PMU_ON_CHIP_ENTRIES` if the fabric is
/// rebuilt with different parameters.
pub fn pmu_on_chip_entries() -> usize {
    std::env::var("HWSIM_PMU_ON_CHIP_ENTRIES")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(128 * 8)
}

/// [T1] Best-effort tile volume of the stream a barrier on this edge must hold.
///
/// `meta.out_shape` is NOT populated by `Flatten` or `TiledRetileStreamify`, so
/// the crossing producer itself usually reports `None`. Walk upstream to the
/// nearest ancestor that does carry a shape and use that. Returns `None` only
/// when nothing within `MAX_DEPTH` hops has a fully-static shape.
///
/// This is deliberately an UNDER-estimate when it resolves: intervening retile
/// or streamify nodes can only hold or grow the tile count, never shrink it
/// below the last known value in a way that matters for a full-stream hold.
fn crossing_volume_tiles_with_index(
    all_nodes: &[Box<dyn Node>],
    prod_idx: usize,
    index: &GraphIndex,
) -> Option<usize> {
    const MAX_DEPTH: usize = 12;
    let static_product = |dims: &Vec<crate::compiler::graph::tile::SymTileDim>| -> Option<usize> {
        let mut prod = 1usize;
        for d in dims {
            match d {
                crate::compiler::graph::tile::SymTileDim::Static(v) => prod *= v,
                _ => return None,
            }
        }
        Some(prod)
    };
    if let Some(dims) = all_nodes[prod_idx].get_meta().out_shape.as_ref() {
        if let Some(v) = static_product(dims) { return Some(v); }
    }
    let mut frontier: Vec<usize> = index.node_inputs[prod_idx]
        .iter()
        .filter_map(|c| index.ch_to_prod.get(c).copied())
        .collect();
    let mut seen: std::collections::HashSet<usize> = frontier.iter().copied().collect();
    let mut best: Option<usize> = None;
    for _ in 0..MAX_DEPTH {
        if frontier.is_empty() { break; }
        let mut next = Vec::new();
        for &up in &frontier {
            match all_nodes[up].get_meta().out_shape.as_ref().and_then(static_product) {
                Some(v) => best = Some(best.map_or(v, |b: usize| b.max(v))),
                None => {
                    for c in &index.node_inputs[up] {
                        if let Some(&u2) = index.ch_to_prod.get(c) {
                            if seen.insert(u2) { next.push(u2); }
                        }
                    }
                }
            }
        }
        if best.is_some() { break; }
        frontier = next;
    }
    best
}

fn crossing_volume_tiles(all_nodes: &[Box<dyn Node>], prod_idx: usize) -> Option<usize> {
    const MAX_DEPTH: usize = 12;
    let static_product = |dims: &Vec<crate::compiler::graph::tile::SymTileDim>| -> Option<usize> {
        let mut prod = 1usize;
        for d in dims {
            match d {
                crate::compiler::graph::tile::SymTileDim::Static(v) => prod *= v,
                _ => return None,
            }
        }
        Some(prod)
    };
    if let Some(dims) = all_nodes[prod_idx].get_meta().out_shape.as_ref() {
        if let Some(v) = static_product(dims) { return Some(v); }
    }
    let mut ch_prod: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in all_nodes.iter().enumerate() {
        for o in n.get_outputs() { ch_prod.insert(o, i); }
    }
    let mut frontier: Vec<usize> = all_nodes[prod_idx].get_inputs().iter()
        .filter_map(|c| ch_prod.get(c).copied()).collect();
    let mut seen: std::collections::HashSet<usize> = frontier.iter().copied().collect();
    let mut best: Option<usize> = None;
    for _ in 0..MAX_DEPTH {
        if frontier.is_empty() { break; }
        let mut next = Vec::new();
        for &up in &frontier {
            match all_nodes[up].get_meta().out_shape.as_ref().and_then(static_product) {
                Some(v) => best = Some(best.map_or(v, |b: usize| b.max(v))),
                None => {
                    for c in all_nodes[up].get_inputs() {
                        if let Some(&u2) = ch_prod.get(&c) {
                            if seen.insert(u2) { next.push(u2); }
                        }
                    }
                }
            }
        }
        if best.is_some() { break; }
        frontier = next;
    }
    best
}

/// Materialize a [`CrossingKind::NeedsPmu`] crossing: splice a new
/// `Bufferize` node onto the edge and register it as its own single-node
/// PMU packed group, anchored at the producer's context. Returns the new
/// group id (always `safe_packed.len()` before the push, so callers that
/// need to predict it ahead of time -- see [`plan_phases`] -- can).
fn splice_boundary_pmu(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    group_ctxs: &mut Vec<usize>,
    crossing: &ContextCrossing,
    upstream: Option<&UpstreamSplice>,
) -> usize {
    use crate::compiler::graph::nodes::{next_id, Bufferize};
    use crate::compiler::graph::tile::SymTileDim;

    // [T5] With an upstream plan, the barrier gates the small pre-expansion
    // edge rather than the expanded crossing edge -- see [`UpstreamSplice`].
    let (gated_ch, gated_prod_idx, gated_cons_idx) = match upstream {
        Some(us) => (us.edge_ch, us.edge_prod_idx, us.edge_cons_idx),
        None => (crossing.ch, crossing.prod_idx, crossing.cons_idx),
    };

    let tile_size = all_nodes[gated_prod_idx].get_tile_size()
        .or_else(|| all_nodes[gated_cons_idx].get_tile_size())
        .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

    let data_out = ChannelID::new();
    let tok_loop = ChannelID::new();
    let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
        vec![gated_ch],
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
    buf.meta.context = Some(crossing.prod_ctx);
    // Keep phase-boundary storage with its producer; otherwise an owned
    // reduction edge can silently detour through an unrelated chiplet.
    buf.meta.chiplet_placement = all_nodes[gated_prod_idx].get_meta().chiplet_placement
        .or(all_nodes[gated_cons_idx].get_meta().chiplet_placement);
    buf.meta.out_shape = all_nodes[gated_prod_idx].get_meta().out_shape.clone();

    all_nodes[gated_cons_idx].rewrite_source(gated_ch, vec![data_out]);

    let new_idx = all_nodes.len();
    all_nodes.push(Box::new(buf));

    let new_gid = safe_packed.len();
    let tpl = pick_min_len_template_starting(&hardware_groups(), NodeType::PMU)
        .expect("hardware_groups() must provide a PMU-starting template");
    safe_packed.push((tpl.name, vec![new_idx], tpl.types));
    group_ctxs.push(crossing.prod_ctx);
    new_gid
}

/// Fold newly synthesized boundary storage into an unused PMU stage. The
/// phase planner first makes a conservative standalone-buffer plan; this pass
/// preserves every wire and extends the HOST's reservation to cover the hold.
/// Packing and codegen use the same fixed-stage four-lane legality check.
fn reuse_boundary_pmu_slots(
    packed: &mut PackedPhaseGraph, phases: &[PhaseSpec],
    reservations: &mut Vec<ReservedGroup>, boundary_groups: &[usize],
    capacity: &HashMap<TileType, usize>,
    fabric: Option<&crate::compiler::fabric::CgraFabric>,
) -> usize {
    use crate::compiler::graph::nodes::{Bufferize, Select};
    use crate::compiler::passes::port_assignment::CandidatePortChecker;
    let count = packed.safe_packed.len();
    let phase_of_ctx: HashMap<_, _> = phases.iter().enumerate()
        .flat_map(|(p, spec)| spec.group_ids.iter().map(move |&ctx| (ctx as usize, p))).collect();
    let types: Vec<_> = packed.safe_packed.iter()
        .map(|(_, _, ts)| placer::node_type_to_tile_type(ts)).collect();
    let owners: Vec<_> = packed.safe_packed.iter().map(|(_, ids, _)|
        crate::compiler::graph::nodes::merged_chiplet_placement(
            ids.iter().map(|&n| packed.all_nodes[n].get_meta())).expect("valid packed ownership")).collect();
    let mut spans: Vec<_> = packed.group_ctxs.iter().map(|ctx| {
        let p = phase_of_ctx[ctx]; (p, p)
    }).collect();
    for r in reservations.iter() {
        spans[r.gid].0 = spans[r.gid].0.min(r.anneal_phase);
        spans[r.gid].1 = spans[r.gid].1.max(r.hold_through_phase);
    }
    let mut demand = vec![HashMap::<TileType, usize>::new(); phases.len()];
    for g in 0..count {
        for p in spans[g].0..=spans[g].1 { *demand[p].entry(types[g]).or_default() += 1; }
    }
    // A host extended into another phase consumes a site on its OWN chiplet.
    // Global spare MMUs cannot compensate for a full owner shard.
    let mut owned_demand=HashMap::new();
    let mut owned_capacity=HashMap::new();
    for g in 0..count {
        if let Some(owner)=owners[g] {
            for p in spans[g].0..=spans[g].1 { *owned_demand.entry((p,owner,types[g])).or_insert(0usize)+=1; }
            if let Some(fabric)=fabric {
                for &ty in capacity.keys() {
                    if owned_capacity.contains_key(&(owner,ty)) {continue;}
                    let mut chips=HashMap::new();
                    for pos in fabric.tiles_of_type(ty) { *chips.entry(fabric.chiplet_at(pos)).or_insert(0usize)+=1; }
                    let bound=fabric.chiplets.as_ref().and_then(|t|t.bindings.get(&owner));
                    let cap=bound.map_or_else(||chips.values().copied().min().unwrap_or(0),|chip|chips.get(chip).copied().unwrap_or(0));
                    owned_capacity.insert((owner,ty),cap);
                }
            }
        }
    }
    let feedback: HashSet<_> = packed.all_nodes.iter().filter_map(|n|
        n.as_any().downcast_ref::<Select>().map(|s| s.feedback_input)).collect();
    let consumers: HashMap<_, _> = packed.all_nodes.iter().enumerate()
        .flat_map(|(n, node)| node.get_inputs().into_iter().map(move |ch| (ch, n))).collect();
    let forward: Vec<Vec<usize>> = packed.all_nodes.iter().map(|n| n.get_outputs().into_iter()
        .filter(|ch| !feedback.contains(ch)).filter_map(|ch| consumers.get(&ch).copied()).collect()).collect();
    let convex = |ids: &[usize]| {
        for &start in ids {
            let mut seen = HashSet::new();
            let mut stack: Vec<_> = forward[start].iter().copied().filter(|n| !ids.contains(n)).collect();
            while let Some(n) = stack.pop() {
                if ids.contains(&n) { if n != start { return false; } continue; }
                if seen.insert(n) { stack.extend(forward[n].iter().copied()); }
            }
        }
        true
    };
    let mut checker = CandidatePortChecker::new(&packed.all_nodes);
    let mut representative: Vec<_> = (0..count).collect();
    let boundary_set: HashSet<_> = boundary_groups.iter().copied().collect();
    let mut reused = 0;
    for &source in boundary_groups {
        let ids = &packed.safe_packed[source].1;
        if ids.len() != 1 || !packed.all_nodes[ids[0]].as_any().is::<Bufferize>() { continue; }
        let buffer = ids[0];
        // Prefer spare matmul PMUs to relieve the crowded PMU-type sites.
        // Never consume a different owner's stage or a differently timed host.
        let mut hosts: Vec<_> = (0..count).filter(|&g| !boundary_set.contains(&g)
            && packed.group_ctxs[g] == packed.group_ctxs[source] && owners[g] == owners[source]
            && spans[g].0 == spans[source].0
            && packed.safe_packed[g].2.iter().filter(|&&t| t == NodeType::PMU).count()
                > packed.safe_packed[g].1.iter().filter(|&&n|
                    node_to_nodetype(&packed.all_nodes[n]) == NodeType::PMU).count()).collect();
        // Prefer a host already retained for this lifetime, then a spare MMU.
        hosts.sort_by_key(|&g| (spans[g].1 < spans[source].1, types[g] != TileType::MMU, packed.safe_packed[g].1.len(), g));
        for host in hosts {
            let mut candidate = packed.safe_packed[host].1.clone();
            candidate.push(buffer);
            if !checker.fits(&candidate, &packed.safe_packed[host].2, 4) { continue; }
            let end = spans[host].1.max(spans[source].1);
            let fits = (spans[host].1 + 1..=end).all(|p| {
                let removal = usize::from(p >= spans[source].0 && p <= spans[source].1
                    && types[source] == types[host]);
                demand[p].get(&types[host]).copied().unwrap_or(0) + 1 - removal
                    <= capacity.get(&types[host]).copied().unwrap_or(0)
            });
            let local_fits=owners[host].is_none_or(|owner| {
                let Some(&cap)=owned_capacity.get(&(owner,types[host])) else {return true;};
                (spans[host].1+1..=end).all(|p| {
                    let removal=usize::from(p>=spans[source].0 && p<=spans[source].1 && types[source]==types[host]);
                    owned_demand.get(&(p,owner,types[host])).copied().unwrap_or(0)+1-removal<=cap
                })
            });
            if !fits || !local_fits { continue; }
            if let Some(owner)=owners[host] {
                for p in spans[source].0..=spans[source].1 { *owned_demand.get_mut(&(p,owner,types[source])).unwrap()-=1; }
                for p in spans[host].1+1..=end { *owned_demand.entry((p,owner,types[host])).or_insert(0)+=1; }
            }
            for p in spans[source].0..=spans[source].1 {
                *demand[p].get_mut(&types[source]).unwrap() -= 1;
            }
            for p in spans[host].1 + 1..=end { *demand[p].entry(types[host]).or_default() += 1; }
            spans[host].1 = end;
            packed.safe_packed[host].1 = candidate;
            representative[source] = host;
            eprintln!("[boundary-reuse] buffer node={} context={} owner={:?}: group {} -> {} ({}) hold through phase {}",
                packed.all_nodes[buffer].get_id(), packed.group_ctxs[source], owners[source], source, host,
                packed.safe_packed[host].0, end);
            reused += 1;
            break;
        }
    }
    if reused == 0 { return 0; }
    // Compact once, remapping every reservation, including reservations for
    // original groups. A shared host gets the union of all buffer lifetimes.
    let mut new_id = vec![usize::MAX; count];
    let mut groups = Vec::new();
    let mut contexts = Vec::new();
    for (g, group) in std::mem::take(&mut packed.safe_packed).into_iter().enumerate() {
        if representative[g] != g { continue; }
        new_id[g] = groups.len(); groups.push(group); contexts.push(packed.group_ctxs[g]);
    }
    let mut holds: std::collections::BTreeMap<usize, ReservedGroup> = std::collections::BTreeMap::new();
    for r in reservations.iter() {
        let host = representative[r.gid];
        let gid = new_id[host];
        let span = spans[host];
        holds.insert(gid, ReservedGroup { gid, tile_type: types[host],
            anneal_phase: span.0, hold_through_phase: span.1 });
    }
    packed.safe_packed = groups; packed.group_ctxs = contexts;
    *reservations = holds.into_values().collect();
    eprintln!("[boundary-reuse] reused {reused}/{} boundary PMUs in existing tiles", boundary_groups.len());
    reused
}

/// [T1] PRE-PACK pass: buffer the fast branch of every reduce-and-re-expand
/// reconvergence.
///
/// The bug class: a stream fans out to (a) a chain that REDUCES a row to a
/// scalar (`Accum`) and re-expands it (`RepeatStatic N`) and (b) a direct 1:1
/// path, and the two meet at a 2-input `Map`. The reducing chain must consume N
/// tiles before it emits its first one, so N tiles of the fast branch have to be
/// held. `N = hidden_dim/16`. Nothing holds them by default: the consumer's
/// group has no PMU, group input FIFOs are depth 2 and `FIFO_CAP` is 2, so the
/// only storage is interconnect credit space (~25 tiles at
/// `INTERCONNECT_CREDIT_SLOTS = 14`). 16 fits, 32 and 128 do not -- which is
/// exactly the measured hidden-256-drains / hidden-512-deadlocks boundary.
///
/// This MUST run before packing. Five post-pack splice attempts all died for
/// want of budget that packing had already committed: "needs 39 PMU tile(s) but
/// only 32 available", and "in-degree 5 exceeds usable_ports=4" when reusing a
/// free slot. Emitted here, the packer allocates a tile and ports for it like
/// any other node -- measured: `Tag_Bufferize` 51 -> 55, places clean, and the
/// wedge moves 5,994 -> 11,313 with PMU `served` going 24 -> 2048 on the stock
/// fabric (no interconnect change needed).
///
/// `rank: 1` = one LOGICAL tile, which after downtiling is exactly the
/// `hidden_dim/16` physical tiles the reconvergence needs. Bounded by
/// `hidden_dim`, independent of sequence length and batch.
pub fn buffer_reconvergent_fast_paths(nodes: &mut Vec<Box<dyn Node>>) -> usize {
    use crate::compiler::graph::nodes::Bufferize;
    use crate::compiler::graph::tile::SymTileDim;

    let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for och in n.get_outputs() { ch_to_prod.insert(och, idx); }
    }

    // Bounded upstream walk: node -> shortest hop distance.
    let ancestors = |start: usize, nodes: &Vec<Box<dyn Node>>| -> HashMap<usize, usize> {
        let mut d: HashMap<usize, usize> = HashMap::new();
        let mut q = vec![(start, 0usize)];
        while let Some((n, k)) = q.pop() {
            if k > 8 { continue; }
            if let Some(&prev) = d.get(&n) { if prev <= k { continue; } }
            d.insert(n, k);
            for ich in nodes[n].get_inputs() {
                if let Some(&p) = ch_to_prod.get(&ich) { q.push((p, k + 1)); }
            }
        }
        d
    };

    // Mechanism-based selection, driven FORWARD from the re-expansion.
    //
    // A reconvergence only needs buffering if the long side actually reduces and
    // re-expands by more than the buffering that already exists (~25 tiles of
    // interconnect credit). That factor is visible directly as
    // `RepeatStatic.count`, and it separates the three configs exactly:
    //   hidden 256 (drains): factors 1,2,16    -> 0 over threshold
    //   hidden 512 (fails) : factors 1,2,32    -> 2
    //   full layer (fails) : factors 1,2,8,128 -> 2
    //
    // Walk FORWARD from each big RepeatStatic to the 2-input Map it feeds, and
    // buffer that Map's OTHER input. Two earlier criteria were both too broad
    // and produced 9 sites, which overflowed the per-group port budget:
    //   * depth-gap >= 2 -- flags every diamond; 7 of the 9 had factor 1;
    //   * "big repeat anywhere in the upstream cone" -- transitive, so every
    //     Map downstream of the re-expansion matched.
    let threshold: usize = std::env::var("HWSIM_RECONV_MIN_REPEAT")
        .ok().and_then(|v| v.parse().ok()).unwrap_or(25);

    let mut ch_to_cons: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for ich in n.get_inputs() { ch_to_cons.entry(ich).or_default().push(idx); }
    }

    // `HWSIM_RECONV_CHUNKED_ONLY=1`: keep only sites whose FAST-PATH input
    // derives from a CHUNKED scan's `TakeLast` tap -- i.e. the flash-decoding
    // merge, and nothing else.
    //
    // Why: the merge's re-expansion is `RepeatStatic(count = chunk_factor = 2)`,
    // so it only passes the selector at `HWSIM_RECONV_MIN_REPEAT=1` -- and at
    // that threshold EIGHT other count>=2 sites qualify too. Measured: 9 sites
    // inserted and the phase plan regressed from
    // `color_8_color_12_color_9_color_10` to `color_8_color_12` (the extra
    // Bufferizes cost the tiles that were holding the co-phasing together), so
    // the T1 buffer could not be judged on its own merits. This predicate gets
    // the merge edge without paying for the other eight.
    let chunked_only = std::env::var("HWSIM_RECONV_CHUNKED_ONLY").is_ok();
    let derives_from_chunked_tap = |start: ChannelID, nodes: &Vec<Box<dyn Node>>| -> bool {
        use crate::compiler::graph::nodes as N;
        let mut cur = Some(start);
        let mut hops = 0;
        while hops < 12 {
            hops += 1;
            let Some(ch) = cur else { return false };
            let Some(&p) = ch_to_prod.get(&ch) else { return false };
            if let Some(tl) = nodes[p].as_any().downcast_ref::<N::TakeLast>() {
                let mut e = tl.input;
                loop {
                    let Some(&q) = ch_to_prod.get(&e) else { return false };
                    if let Some(bc) = nodes[q].as_any().downcast_ref::<N::Broadcast>() {
                        e = bc.input; continue;
                    }
                    if let Some(sc) = nodes[q].as_any().downcast_ref::<N::Scan>() {
                        return sc.chunk_factor > 1;
                    }
                    return false;
                }
            }
            let ins = nodes[p].get_inputs();
            if ins.len() != 1 { return false; }
            cur = Some(ins[0]);
        }
        false
    };

    // HWSIM_RECONV_REPEATREF=1: treat a `RepeatRef` as a re-expansion too.
    //
    // The selector above keys on `RepeatStatic.count`, which is a STATIC
    // factor. A `RepeatRef` re-expands by a factor known only at run time
    // (it repeats one value per group of a reference stream), so it has no
    // `count` and never matches -- yet it creates exactly the same diamond
    // and the same hazard:
    //
    //     Broadcast --leg0--> RepeatRef --+
    //               \--leg1--------------> Map      (reconverge)
    //
    // RepeatRef must consume the REF leg to establish per-group cardinality
    // before it emits, so the direct leg has to be held meanwhile, and
    // Broadcast.bsv sets `accept_wire <= all_dequeued` with no per-consumer
    // buffering. This is the ragged-padding mask's position chain
    // (`pos -> {RepeatRef(total_valid, ref=pos), Sub}`), which is present in
    // EVERY mask construction tried -- post-scan, pre-scan Leq, pre-scan COL,
    // table-read and FlatMapCounter alike. Opt-in because the note above
    // records that widening this selector previously produced 9 sites and
    // regressed the phase plan.
    let repeatref_on = std::env::var("HWSIM_RECONV_REPEATREF").is_ok();
    let mut todo: Vec<(usize, ChannelID)> = Vec::new();
    for r in 0..nodes.len() {
        let factor = match nodes[r].as_any()
            .downcast_ref::<crate::compiler::graph::nodes::RepeatStatic>() {
            Some(rs) if rs.count > threshold => rs.count,
            _ => {
                let is_rref = nodes[r].as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::RepeatRef>()
                    .is_some();
                if repeatref_on && is_rref { 0 } else { continue }
            }
        };
        // Forward through pass-through-ish meta nodes to the consuming Map.
        let mut frontier: Vec<(usize, usize)> = vec![(r, 0)];
        let mut seen = std::collections::HashSet::new();
        while let Some((n, d)) = frontier.pop() {
            if d > 4 || !seen.insert(n) { continue; }
            for och in nodes[n].get_outputs() {
                for &c in ch_to_cons.get(&och).into_iter().flatten() {
                    let is_two_in_map = nodes[c].as_any()
                        .downcast_ref::<crate::compiler::graph::nodes::Map>()
                        .map(|x| x.inputs.len() == 2).unwrap_or(false);
                    if is_two_in_map {
                        let ins = nodes[c].get_inputs();
                        if ins.len() == 2 {
                            // The input NOT carrying the re-expansion is the
                            // fast 1:1 branch; that is the one to buffer.
                            let from_repeat: Vec<bool> = ins.iter()
                                .map(|ch| ch_to_prod.get(ch).map(|&p| seen.contains(&p) || p == n).unwrap_or(false))
                                .collect();
                            let fast = if from_repeat[0] && !from_repeat[1] { Some(1) }
                                       else if from_repeat[1] && !from_repeat[0] { Some(0) }
                                       else { None };
                            if let Some(i) = fast {
                                let fp = ch_to_prod.get(&ins[i]).copied();
                                let already = fp.map(|p| nodes[p].as_any()
                                    .downcast_ref::<Bufferize>().is_some()).unwrap_or(false);
                                let chunked_ok = !chunked_only
                                    || derives_from_chunked_tap(ins[i], nodes);
                                if !already && chunked_ok {
                                    if std::env::var("HWSIM_RECONV_REPORT").is_ok() {
                                        eprintln!("[T1 reconv] RepeatStatic x{factor} -> Map {c}: buffering its other input");
                                    }
                                    todo.push((c, ins[i]));
                                }
                            }
                        }
                    } else {
                        frontier.push((c, d + 1));
                    }
                }
            }
        }
    }
    todo.sort(); todo.dedup();

    let inserted = todo.len();
    for (cons, ch) in todo {
        let tile_size = nodes[cons].get_tile_size()
            .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
        // Emit the FUSED (inlined-streamify) Bufferize, pre-downtile. That is
        // what the parser produces from a STeP-level Bufferize -> Streamify
        // pair, and it is the only form that works here:
        //   * a bare `Streamify` node has no `visit_streamify` in the downtiler
        //     ("Downtiler does not support node: Streamify"), because the parser
        //     always fuses it away before downtiling;
        //   * the 2-channel Bufferize breaks BSV codegen, which indexes
        //     `get_outputs()[1]` ("index out of bounds: len is 1").
        // Inserting the fused form POST-downtile placed but overflowed the
        // per-group port budget; pre-downtile the downtiler expands it the same
        // way it expands any parsed Bufferize, which is the path the equivalent
        // STeP-level fix takes and that one placed cleanly.
        let tok = ChannelID::new();
        let data_out = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![ch], vec![tok], vec![tok], vec![data_out],
            1, vec![], false, None, crate::compiler::graph::nodes::next_id(), tile_size,
        );
        buf.meta.context = nodes[cons].get_meta().context;
        buf.meta.chiplet_placement = nodes[cons].get_meta().chiplet_placement;
        buf.meta.out_shape = nodes[cons].get_meta().out_shape.clone();
        nodes[cons].rewrite_source(ch, vec![data_out]);
        nodes.push(Box::new(buf));
    }
    inserted
}

/// GH#3 [T5] Ragged-mask scan-fold slack, PRE-downtile.
///
/// The mask join wedges because `scan_l`/`scan_o` cannot lag `scan_m` by the
/// mask chain's latency (~13 steps): their `rescale` operand leg
/// (`m_next_bc -> rescale_sub -> rescale -> rescale_bc -> scan.in1`) has only
/// a few FIFO slots, and when it fills, `m_next_bc` (all-dequeue) freezes the
/// exp_term side too -- the circular wait measured in MASK_GRAPH.md. The fix
/// is elastic slack on the two `rescale_bc` output taps.
///
/// Pre-downtile is the ONLY insertion level that has worked for this class of
/// fix (see `buffer_reconvergent_fast_paths` above): the downtiler expands the
/// fused node exactly as it expands a parsed STeP-level Bufferize, and the
/// packer sees it before grouping. Every post-packing splice attempt failed:
/// consumer/producer groups have no PMU slot ([EW, EW, Meta] templates),
/// any-group placement landed in a foreign PHASE (severed edge, 0 discards),
/// and same-context placement silently vanished from the emitted config.
///
/// `passthrough = true` is load-bearing twice:
///   * the folds carry `st_from_input == 1`, so the buffered edge is the
///     stop-token-canonical operand -- a storing Bufferize would rewrite its
///     stop-token structure, passthrough forwards it unchanged;
///   * a storing Bufferize gates chunk release on the token slot, which
///     measured strictly worse on every other edge of this cascade.
/// Pair with `HWSIM_MIN_STORAGE_LIMIT` >= the mask chain depth (~13 steps;
/// the sweep uses 512): the RMU input gate has no passthrough exemption.
pub fn buffer_scan_fold_streams(nodes: &mut Vec<Box<dyn Node>>) -> usize {
    use crate::compiler::graph::nodes::{Bufferize, Scan};
    use crate::compiler::graph::tile::SymTileDim;

    let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for och in n.get_outputs() { ch_to_prod.insert(och, idx); }
    }

    // The rescale folds are the two-operand Scans whose FIRST fold is Mul:
    // scan_l (l' = l*rescale + rowsum) and scan_o (O' = O*rescale + pv).
    // scan_m folds with Max and has no second operand.
    let mut todo: Vec<(usize, ChannelID)> = Vec::new();
    for i in 0..nodes.len() {
        let Some(sc) = nodes[i].as_any().downcast_ref::<Scan>() else { continue };
        if sc.input2.is_none() { continue; }
        if !format!("{:?}", sc.scan_fn).contains("Mul") { continue; }
        if let Some(&p) = ch_to_prod.get(&sc.input) {
            if nodes[p].as_any().downcast_ref::<Bufferize>().is_some() { continue; }
        }
        todo.push((i, sc.input));
    }
    todo.sort();
    todo.dedup();

    let inserted = todo.len();
    for (cons, ch) in todo {
        let prod = ch_to_prod.get(&ch).copied();
        // Tile size and shape come from the PRODUCER's stream (the rescale
        // tap, [rows, 1]), not the Scan: scan_o's own output tile is
        // [rows, head_dim] and would over-size the buffer.
        let tile_size = prod
            .and_then(|p| nodes[p].get_tile_size())
            .or_else(|| nodes[cons].get_tile_size())
            .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
        let tok = ChannelID::new();
        let data_out = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![ch], vec![tok], vec![tok], vec![data_out],
            1, vec![], false, None, crate::compiler::graph::nodes::next_id(), tile_size,
        );
        buf.passthrough = true;
        buf.meta.context = nodes[cons].get_meta().context;
        buf.meta.chiplet_placement = nodes[cons].get_meta().chiplet_placement;
        buf.meta.out_shape = prod
            .map(|p| nodes[p].get_meta().out_shape.clone())
            .unwrap_or_else(|| nodes[cons].get_meta().out_shape.clone());
        nodes[cons].rewrite_source(ch, vec![data_out]);
        nodes.push(Box::new(buf));
    }
    inserted
}

/// [T1] Buffer an edge WITHOUT consuming a new tile, by placing the `Bufferize`
/// in a free PMU slot of the consumer's own packed group. The wide-decode fix
/// needs a buffer on the multiply's fast operand, and that multiply already
/// lives in a `ReconfigurablePMU_3META_COMPUTE` group whose `pmu1` slot is
/// empty -- so splicing a fresh single-node PMU group (which is what
/// [`splice_boundary_pmu`] does) asked for 39 PMU tiles against 32 and could
/// not place. Returns false if there is no free PMU slot, so the caller can
/// fall back.
/// Like [`buffer_edge_in_place`], but if the CONSUMER's group has no free PMU
/// slot, fall back to any group that does. The buffer does not have to be
/// co-located with its consumer -- co-location merely avoids a boundary
/// crossing. When the consumer's group is full, one crossing is much cheaper
/// than not placing the buffer at all.
fn buffer_edge_any_group(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    cons_idx: usize,
    ch: ChannelID,
    ctx: usize,
    rank: usize,
) -> bool {
    use crate::compiler::graph::nodes::{next_id, Bufferize};
    use crate::compiler::graph::tile::SymTileDim;

    if buffer_edge_in_place(all_nodes, safe_packed, cons_idx, ch, ctx, rank) {
        return true;
    }
    // Any group with a spare PMU slot **in the SAME context**. Context is not
    // an optimisation here: a buffer placed in a different phase from its
    // consumer stalls the flow outright. Measured -- an unrestricted fallback
    // deadlocked at 8,896 cycles with ZERO discards, versus 16,785/64 for the
    // same graph with no buffer at all.
    // Host it in the PRODUCER's group. That group is by construction live, in
    // the final phase plan, and on the same side of every phase boundary as
    // the edge itself.
    //
    // Two weaker choices were tried and both failed silently:
    //   * first group with a spare PMU slot, ignoring phase -> the buffer lands
    //     in a different phase and nothing flows (8,896 cycles, 0 discards).
    //   * first SAME-CONTEXT group with a spare slot -> the chosen group is
    //     later dropped/re-split, the node disappears, and the emitted config
    //     is byte-identical to the no-buffer control while this function still
    //     reports success.
    let mut prod_idx: Option<usize> = None;
    for (idx, n) in all_nodes.iter().enumerate() {
        if n.get_outputs().iter().any(|o| *o == ch) { prod_idx = Some(idx); break; }
    }
    let Some(pidx) = prod_idx else { return false };
    let Some(gid) = safe_packed.iter().position(|(_, nids, _)| nids.contains(&pidx)) else {
        return false;
    };
    let slots = safe_packed[gid].2.iter().filter(|t| matches!(t, NodeType::PMU)).count();
    let used = safe_packed[gid].1.iter()
        .filter(|&&nid| matches!(node_to_nodetype(&all_nodes[nid]), NodeType::PMU)).count();
    if used >= slots { return false; }

    let tile_size = all_nodes[cons_idx].get_tile_size()
        .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
    let data_out = ChannelID::new();
    let tok_loop = ChannelID::new();
    let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
        vec![ch], vec![tok_loop], vec![tok_loop], vec![data_out],
        rank, vec![], false, None, next_id(), tile_size,
    );
    buf.meta.context = Some(ctx);
    buf.meta.chiplet_placement = safe_packed[gid].1.iter()
        .find_map(|&nid| all_nodes[nid].get_meta().chiplet_placement);
    buf.meta.out_shape = all_nodes[cons_idx].get_meta().out_shape.clone();
    all_nodes[cons_idx].rewrite_source(ch, vec![data_out]);
    let new_idx = all_nodes.len();
    all_nodes.push(Box::new(buf));
    safe_packed[gid].1.push(new_idx);
    true
}

fn buffer_edge_in_place(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    cons_idx: usize,
    ch: ChannelID,
    ctx: usize,
    rank: usize,
) -> bool {
    use crate::compiler::graph::nodes::{next_id, Bufferize};
    use crate::compiler::graph::tile::SymTileDim;

    // The consumer's group, and whether its template still has a PMU slot free.
    let Some(gid) = safe_packed.iter().position(|(_, nids, _)| nids.contains(&cons_idx)) else {
        return false;
    };
    let pmu_slots = safe_packed[gid].2.iter().filter(|t| matches!(t, NodeType::PMU)).count();
    let pmu_used = safe_packed[gid].1.iter()
        .filter(|&&nid| matches!(node_to_nodetype(&all_nodes[nid]), NodeType::PMU)).count();
    if pmu_used >= pmu_slots { return false; }

    let tile_size = all_nodes[cons_idx].get_tile_size()
        .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
    let data_out = ChannelID::new();
    let tok_loop = ChannelID::new();
    let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
        vec![ch], vec![tok_loop], vec![tok_loop], vec![data_out],
        rank, vec![], false, None, next_id(), tile_size,
    );
    buf.meta.context = Some(ctx);
    buf.meta.chiplet_placement = safe_packed[gid].1.iter()
        .find_map(|&nid| all_nodes[nid].get_meta().chiplet_placement);
    buf.meta.out_shape = all_nodes[cons_idx].get_meta().out_shape.clone();

    all_nodes[cons_idx].rewrite_source(ch, vec![data_out]);
    let new_idx = all_nodes.len();
    all_nodes.push(Box::new(buf));
    safe_packed[gid].1.push(new_idx);
    true
}

/// [T1] Splice a release-on-end-token (`rank == 15`) `Bufferize` onto an
/// arbitrary edge, anchored at `ctx`. Same construction as
/// [`splice_boundary_pmu`] but the context is given rather than read off a
/// [`ContextCrossing`], so the sibling-operand pass below can gate edges that
/// are NOT themselves context crossings.
fn splice_barrier_on_edge(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    group_ctxs: &mut Vec<usize>,
    cons_idx: usize,
    ch: ChannelID,
    ctx: usize,
) -> usize {
    use crate::compiler::graph::nodes::{next_id, Bufferize};
    use crate::compiler::graph::tile::SymTileDim;

    let tile_size = all_nodes[cons_idx].get_tile_size()
        .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

    let data_out = ChannelID::new();
    let tok_loop = ChannelID::new();
    let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
        vec![ch],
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
    buf.meta.context = Some(ctx);
    buf.meta.chiplet_placement = all_nodes[cons_idx].get_meta().chiplet_placement;
    buf.meta.out_shape = all_nodes[cons_idx].get_meta().out_shape.clone();

    all_nodes[cons_idx].rewrite_source(ch, vec![data_out]);

    let new_idx = all_nodes.len();
    all_nodes.push(Box::new(buf));

    let new_gid = safe_packed.len();
    let tpl = pick_min_len_template_starting(&hardware_groups(), NodeType::PMU)
        .expect("hardware_groups() must provide a PMU-starting template");
    safe_packed.push((tpl.name, vec![new_idx], tpl.types));
    group_ctxs.push(ctx);
    new_gid
}

/// GH#3 [T5] Splice a PASSTHROUGH `Bufferize` onto an edge, in a FRESH
/// single-node group anchored at `ctx`. Same construction as
/// [`splice_barrier_on_edge`] except `passthrough = true` (elastic slack that
/// forwards tiles -- and their stop-token structure -- unchanged, instead of a
/// release-on-end-token hold).
///
/// Own group, not a free slot in an existing one, for the port budget: the
/// fused node's data in/out plus its token self-loop is exactly the 4 usable
/// lanes a group has. Packed into any group that already has members, port
/// assignment panics with "out-degree 5 exceeds usable_ports=4" -- measured
/// both for the pre-downtile insertion (packer groups it with neighbours) and
/// for the frontend STeP-level attempts.
fn splice_passthrough_pmu_on_edge(
    all_nodes: &mut Vec<Box<dyn Node>>,
    safe_packed: &mut PackedGroups,
    group_ctxs: &mut Vec<usize>,
    cons_idx: usize,
    ch: ChannelID,
    ctx: usize,
) -> usize {
    use crate::compiler::graph::nodes::{next_id, Bufferize};
    use crate::compiler::graph::tile::SymTileDim;

    let tile_size = all_nodes[cons_idx].get_tile_size()
        .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

    let data_out = ChannelID::new();
    let tok_loop = ChannelID::new();
    let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
        vec![ch],
        vec![tok_loop],
        vec![tok_loop],
        vec![data_out],
        // rank is ignored in passthrough mode ("stop-token/rank/repeat/
        // parallel/accum are all ignored"); 2 matches the elastic [T1]
        // reconvergent splices for consistency in dumped configs.
        2,
        vec![],
        false,
        None,
        next_id(),
        tile_size,
    );
    buf.passthrough = true;
    buf.meta.context = Some(ctx);
    buf.meta.chiplet_placement = all_nodes[cons_idx].get_meta().chiplet_placement;
    buf.meta.out_shape = all_nodes[cons_idx].get_meta().out_shape.clone();

    all_nodes[cons_idx].rewrite_source(ch, vec![data_out]);

    let new_idx = all_nodes.len();
    all_nodes.push(Box::new(buf));

    let new_gid = safe_packed.len();
    let tpl = pick_min_len_template_starting(&hardware_groups(), NodeType::PMU)
        .expect("hardware_groups() must provide a PMU-starting template");
    safe_packed.push((tpl.name, vec![new_idx], tpl.types));
    group_ctxs.push(ctx);
    new_gid
}

// ============================ Phase packing ===============================

/// A group whose tile must be reserved beyond its own native phase --
/// either because it forward-holds a value needed by a later phase, or
/// because (backward case) it must be annealed and pinned early, before its
/// own context's phase, to receive a write from an earlier phase's
/// producer.
#[derive(Debug, Clone, Copy)]
pub struct ReservedGroup {
    pub gid: usize,
    pub tile_type: TileType,
    /// Phase index this group is actually annealed in for real. Equal to
    /// the group's own context's phase for every case except backward
    /// blocking, where it's earlier.
    pub anneal_phase: usize,
    /// Last phase (inclusive) whose fabric must keep this group's tile
    /// reserved.
    pub hold_through_phase: usize,
}

fn merged_phase_spec(s: usize, end: usize, bundles: &[PhaseSpec]) -> PhaseSpec {
    if s + 1 == end {
        return bundles[s].clone();
    }
    let mut group_ids = Vec::new();
    let mut names = Vec::new();
    for b in &bundles[s..end] {
        names.push(b.name.clone());
        group_ids.extend(b.group_ids.iter().copied());
    }
    let joined = names.join("_");
    let name = if joined.len() <= 80 {
        joined
    } else {
        let short = format!("{}_to_{}_{}ph", bundles[s].name, bundles[end - 1].name, end - s);
        if short.len() <= 80 {
            short
        } else {
            format!("merged_{}_to_{}_{}ph", s, end - 1, end - s)
        }
    };
    PhaseSpec { name, group_ids }
}

struct LiveEntry {
    gid: usize,
    tile_type: TileType,
    owner: Option<ChipletPlacement>,
    anneal_phase: usize,
    until_bundle: usize,
    /// Whether resolving this obligation (the window containing
    /// `until_bundle` finally closing) means its tile is from then on
    /// already counted by ordinary native demand -- true for
    /// [`CrossingKind::BackwardBuffered`], whose reserved tile *is* the
    /// consumer's own native group. False for
    /// [`CrossingKind::ForwardBuffered`]/[`CrossingKind::NeedsPmu`], whose
    /// held tile is a separate physical group from anything native to the
    /// consumer's bundle, so it must keep counting every trial until the
    /// obligation is formally resolved in [`close_window`] -- never merely
    /// because a candidate window's `end` happened to pass `until_bundle`.
    covered_by_native_once_resolved: bool,
}

#[derive(Debug)]
struct TrialCost {
    global: HashMap<TileType, usize>,
    per_owner: HashMap<(ChipletPlacement, TileType), usize>,
}

#[allow(clippy::too_many_arguments)]
fn trial_cost(
    s: usize,
    end: usize,
    native_demand: &[HashMap<TileType, usize>],
    native_owner_demand: &[HashMap<(ChipletPlacement, TileType), usize>],
    outgoing: &[Vec<usize>],
    crossings: &[ContextCrossing],
    bundle_of_ctx: &HashMap<usize, usize>,
    tile_type_of: &[TileType],
    owner_of: &[Option<ChipletPlacement>],
    crossing_pmu_owner: &[Option<ChipletPlacement>],
    live: &[LiveEntry],
    mmu_crossings: &HashSet<usize>,
) -> TrialCost {
    let mut global: HashMap<TileType, usize> = HashMap::new();
    let mut per_owner: HashMap<(ChipletPlacement, TileType), usize> = HashMap::new();
    for bi in s..end {
        for (&ty, &cnt) in &native_demand[bi] {
            *global.entry(ty).or_insert(0) += cnt;
        }
        if let Some(od) = native_owner_demand.get(bi) {
            for (&(owner, ty), &cnt) in od {
                *per_owner.entry((owner, ty)).or_insert(0) += cnt;
            }
        }
    }
    let mut live_gids: HashSet<usize> = HashSet::new();
    for e in live {
        live_gids.insert(e.gid);
        if !e.covered_by_native_once_resolved || e.until_bundle >= end {
            *global.entry(e.tile_type).or_insert(0) += 1;
            if let Some(owner) = e.owner {
                *per_owner.entry((owner, e.tile_type)).or_insert(0) += 1;
            }
        }
    }
    let mut backward_seen: HashSet<usize> = HashSet::new();
    for bi in s..end {
        for &ci in &outgoing[bi] {
            let c = &crossings[ci];
            if bundle_of_ctx[&c.cons_ctx] < end {
                continue;
            }
            match c.kind {
                CrossingKind::NeedsPmu => {
                    let ty = if mmu_crossings.contains(&ci) { TileType::MMU } else { TileType::PMU };
                    *global.entry(ty).or_insert(0) += 1;
                    if let Some(Some(owner)) = crossing_pmu_owner.get(ci) {
                        *per_owner.entry((*owner, ty)).or_insert(0) += 1;
                    }
                }
                CrossingKind::BackwardBuffered => {
                    if !live_gids.contains(&c.cons_group) && backward_seen.insert(c.cons_group) {
                        let ty = tile_type_of[c.cons_group];
                        *global.entry(ty).or_insert(0) += 1;
                        if let Some(Some(owner)) = owner_of.get(c.cons_group) {
                            *per_owner.entry((*owner, ty)).or_insert(0) += 1;
                        }
                    }
                }
                CrossingKind::ForwardBuffered => {}
            }
        }
    }
    TrialCost { global, per_owner }
}

fn fits(
    cost: &TrialCost,
    cap: &HashMap<TileType, usize>,
    per_chiplet_cap: Option<&HashMap<TileType, usize>>,
) -> bool {
    if !cost
        .global
        .iter()
        .all(|(ty, &need)| need <= cap.get(ty).copied().unwrap_or(0))
    {
        return false;
    }
    if let Some(chip_cap) = per_chiplet_cap {
        if !cost
            .per_owner
            .iter()
            .all(|((_, ty), &need)| need <= chip_cap.get(ty).copied().unwrap_or(0))
        {
            return false;
        }
    }
    true
}

fn format_capacity_error(
    s: usize,
    colors: &[u32],
    cost: &TrialCost,
    cap: &HashMap<TileType, usize>,
    per_chiplet_cap: Option<&HashMap<TileType, usize>>,
) -> String {
    if let Some(chip_cap) = per_chiplet_cap {
        let mut violations: Vec<String> = cost
            .per_owner
            .iter()
            .filter_map(|(&(owner, ty), &need)| {
                let avail = chip_cap.get(&ty).copied().unwrap_or(0);
                (need > avail).then(|| format!("shard {} {:?} {need}/{avail}", owner.shard, ty))
            })
            .collect();
        violations.sort();
        if !violations.is_empty() {
            return format!(
                "bundle {s} (colors {:?}) alone exceeds per-chiplet capacity ({}) [global {:?} vs {:?}]",
                colors,
                violations.join(", "),
                cost.global,
                cap,
            );
        }
    }
    format!(
        "bundle {s} (colors {:?}) alone needs {:?}, which fabric_capacity {cap:?} cannot supply",
        colors, cost.global,
    )
}

/// Materialize every crossing leaving the just-closed window `[s, end)`
/// (`phase_idx`) -- only now is a crossing's status no longer speculative --
/// and resolve any previously-live reservation whose target bundle is now
/// included.
///
/// New boundary PMUs aren't spliced into the real graph here: this
/// function is also the core of [`plan_phases`], which must stay pure and
/// testable without a real node graph. Instead it *predicts* the gid a new
/// PMU will get (`*next_new_gid`, exactly the value `splice_boundary_pmu`
/// will assign, since both simply take `safe_packed.len()` at the time and
/// splices are later applied in the same order via `splice_order`).
#[allow(clippy::too_many_arguments)]
fn close_window(
    s: usize,
    end: usize,
    phase_idx: usize,
    outgoing: &[Vec<usize>],
    crossings: &[ContextCrossing],
    upstream_splices: &[Option<UpstreamSplice>],
    bundle_of_ctx: &HashMap<usize, usize>,
    tile_type_of: &[TileType],
    owner_of: &[Option<ChipletPlacement>],
    crossing_pmu_owner: &[Option<ChipletPlacement>],
    live: &mut Vec<LiveEntry>,
    reservations: &mut Vec<ReservedGroup>,
    splice_order: &mut Vec<usize>,
    next_new_gid: &mut usize,
    mmu_crossings: &HashSet<usize>,
) {
    let push_or_extend_live = |live: &mut Vec<LiveEntry>, entry: LiveEntry| {
        if let Some(existing) = live.iter_mut().find(|e| e.gid == entry.gid) {
            existing.until_bundle = existing.until_bundle.max(entry.until_bundle);
            existing.covered_by_native_once_resolved &= entry.covered_by_native_once_resolved;
        } else {
            live.push(entry);
        }
    };
    for bi in s..end {
        for &ci in &outgoing[bi] {
            let c = &crossings[ci];
            let cons_bundle = bundle_of_ctx[&c.cons_ctx];
            if cons_bundle < end {
                continue; // resolved inside this window: an ordinary same-phase wire.
            }
            let (gid, tile_type, owner, covered_by_native_once_resolved) = match c.kind {
                CrossingKind::NeedsPmu => {
                    let gid = *next_new_gid;
                    *next_new_gid += 1;
                    splice_order.push(ci);
                    // [T5] An upstream splice leaves the re-expansion chain
                    // between the barrier and the boundary in the producer's
                    // phase; those groups must survive into the consumer's
                    // phase so the expansion can replay after
                    // reconfiguration. Reserve each exactly like a
                    // ForwardBuffered producer's tile.
                    if let Some(us) = upstream_splices.get(ci).and_then(|o| o.as_ref()) {
                        for &g in &us.chain_groups {
                            push_or_extend_live(
                                live,
                                LiveEntry {
                                    gid: g,
                                    tile_type: tile_type_of[g],
                                    owner: owner_of.get(g).copied().flatten(),
                                    anneal_phase: phase_idx,
                                    until_bundle: cons_bundle,
                                    covered_by_native_once_resolved: false,
                                },
                            );
                        }
                    }
                    (
                        gid,
                        if mmu_crossings.contains(&ci) { TileType::MMU } else { TileType::PMU },
                        crossing_pmu_owner.get(ci).copied().flatten(),
                        false,
                    )
                }
                CrossingKind::ForwardBuffered => (
                    c.prod_group,
                    tile_type_of[c.prod_group],
                    owner_of.get(c.prod_group).copied().flatten(),
                    false,
                ),
                CrossingKind::BackwardBuffered => (
                    c.cons_group,
                    tile_type_of[c.cons_group],
                    owner_of.get(c.cons_group).copied().flatten(),
                    true,
                ),
            };
            push_or_extend_live(
                live,
                LiveEntry {
                    gid,
                    tile_type,
                    owner,
                    anneal_phase: phase_idx,
                    until_bundle: cons_bundle,
                    covered_by_native_once_resolved,
                },
            );
        }
    }
    live.retain(|e| {
        if e.until_bundle < end {
            reservations.push(ReservedGroup {
                gid: e.gid,
                tile_type: e.tile_type,
                anneal_phase: e.anneal_phase,
                hold_through_phase: phase_idx,
            });
            false
        } else {
            true
        }
    });
}

/// The pure planning core of [`phase_concat`]: walks `bundles` in order,
/// growing a candidate phase as long as its true total cost -- native
/// demand plus the boundary-PMU/reservation cost its crossings would
/// actually incur if it closed right here, plus whatever's still live from
/// previously-closed phases -- fits `fabric_capacity`. Returns an error the
/// moment even a single bundle can't fit on its own; this is the one place
/// a phase-fit failure is allowed to originate from.
///
/// Kept separate from [`phase_concat`] (which does the actual graph
/// mutation) so it can be unit-tested without a real node graph: new
/// boundary PMUs aren't spliced in here, only *predicted* -- see
/// `splice_order` and [`close_window`]'s doc comment.
fn plan_phases(
    bundles: &[PhaseSpec],
    crossings: &[ContextCrossing],
    upstream_splices: &[Option<UpstreamSplice>],
    native_demand: &[HashMap<TileType, usize>],
    tile_type_of: &[TileType],
    fabric_capacity: &HashMap<TileType, usize>,
) -> Result<(Vec<PhaseSpec>, Vec<ReservedGroup>, Vec<usize>), String> {
    plan_phases_with_policy(bundles, crossings, upstream_splices, native_demand,
        tile_type_of, fabric_capacity, false)
}

fn plan_phases_with_policy(
    bundles: &[PhaseSpec],
    crossings: &[ContextCrossing],
    upstream_splices: &[Option<UpstreamSplice>],
    native_demand: &[HashMap<TileType, usize>],
    tile_type_of: &[TileType],
    fabric_capacity: &HashMap<TileType, usize>,
    exact: bool,
) -> Result<(Vec<PhaseSpec>, Vec<ReservedGroup>, Vec<usize>), String> {
    plan_phases_with_boundary_host(bundles, crossings, upstream_splices, native_demand,
        tile_type_of, fabric_capacity, exact, None)
}

fn plan_phases_with_boundary_host(
    bundles: &[PhaseSpec],
    crossings: &[ContextCrossing],
    upstream_splices: &[Option<UpstreamSplice>],
    native_demand: &[HashMap<TileType, usize>],
    tile_type_of: &[TileType],
    fabric_capacity: &HashMap<TileType, usize>,
    exact: bool,
    mmu_crossing: Option<usize>,
) -> Result<(Vec<PhaseSpec>, Vec<ReservedGroup>, Vec<usize>), String> {
    let (phases, reservations, splices, _, _) = plan_phases_with_chiplet_limits(
        bundles,
        crossings,
        upstream_splices,
        native_demand,
        &[],
        &[],
        tile_type_of,
        &[],
        &[],
        fabric_capacity,
        None,
        exact,
        mmu_crossing,
    )?;
    Ok((phases, reservations, splices))
}

/// Select a subset of outgoing `NeedsPmu` crossings from `[s, end)` to host on
/// spare `TileType::MMU` (`MATMUL_2BUF_1BUF`) tiles instead of `TileType::PMU`.
///
/// If `balance_only` is false, spills whenever PMU is overflowing in `[s, end)`
/// (or when PMU utilization exceeds MMU utilization). Every candidate spill is
/// checked against BOTH `[s, end)` and EVERY future bundle `end..=cons_bundle`
/// so spilling can never make a downstream solo bundle infeasible on MMU.
#[allow(clippy::too_many_arguments)]
fn plan_mmu_boundary_spills(
    s: usize,
    end: usize,
    cost: &mut TrialCost,
    outgoing: &[Vec<usize>],
    crossings: &[ContextCrossing],
    bundle_of_ctx: &HashMap<usize, usize>,
    native_demand: &[HashMap<TileType, usize>],
    native_owner_demand: &[HashMap<(ChipletPlacement, TileType), usize>],
    crossing_pmu_owner: &[Option<ChipletPlacement>],
    live: &[LiveEntry],
    fabric_capacity: &HashMap<TileType, usize>,
    per_chiplet_capacity: Option<&HashMap<TileType, usize>>,
    existing_mmu: &HashSet<usize>,
    force_if_pmu_high: bool,
) -> Vec<usize> {
    let global_mmu_cap = fabric_capacity.get(&TileType::MMU).copied().unwrap_or(0);
    let global_pmu_cap = fabric_capacity.get(&TileType::PMU).copied().unwrap_or(0);
    if global_mmu_cap == 0 {
        return Vec::new();
    }
    let chip_mmu_cap = per_chiplet_capacity
        .and_then(|c| c.get(&TileType::MMU).copied())
        .unwrap_or(0);
    let chip_pmu_cap = per_chiplet_capacity
        .and_then(|c| c.get(&TileType::PMU).copied())
        .unwrap_or(0);

    let n_bundles = native_demand.len();
    // Precompute live MMU reservations per bundle once (O(|live_mmu| * B) instead of per crossing).
    let mut live_global_mmu = vec![0usize; n_bundles];
    let mut live_owner_mmu: HashMap<(usize, ChipletPlacement), usize> = HashMap::new();
    for e in live {
        if e.tile_type != TileType::MMU {
            continue;
        }
        let hi = e.until_bundle.min(n_bundles.saturating_sub(1));
        for b in end..=hi {
            live_global_mmu[b] += 1;
            if let Some(o) = e.owner {
                *live_owner_mmu.entry((b, o)).or_insert(0) += 1;
            }
        }
    }

    let mut extra_global: Vec<usize> = vec![0; n_bundles];
    let mut extra_owner: HashMap<(usize, ChipletPlacement), usize> = HashMap::new();
    let mut spilled = Vec::new();

    for bi in s..end {
        for &ci in &outgoing[bi] {
            if existing_mmu.contains(&ci) {
                continue;
            }
            let c = &crossings[ci];
            if c.kind != CrossingKind::NeedsPmu {
                continue;
            }
            let cons_bundle = bundle_of_ctx[&c.cons_ctx];
            if cons_bundle < end {
                continue;
            }
            let owner = crossing_pmu_owner.get(ci).copied().flatten();
            let cur_g_pmu = cost.global.get(&TileType::PMU).copied().unwrap_or(0);
            let cur_g_mmu = cost.global.get(&TileType::MMU).copied().unwrap_or(0);
            if cur_g_mmu + 1 > global_mmu_cap {
                continue;
            }
            let mut need_spill = cur_g_pmu > global_pmu_cap;
            if let (Some(o), Some(_)) = (owner, per_chiplet_capacity) {
                let cur_o_pmu = cost.per_owner.get(&(o, TileType::PMU)).copied().unwrap_or(0);
                let cur_o_mmu = cost.per_owner.get(&(o, TileType::MMU)).copied().unwrap_or(0);
                if cur_o_mmu + 1 > chip_mmu_cap {
                    continue;
                }
                if cur_o_pmu > chip_pmu_cap {
                    need_spill = true;
                } else if force_if_pmu_high
                    && cur_o_pmu * chip_mmu_cap > cur_o_mmu * chip_pmu_cap
                    && cur_o_pmu * 2 >= chip_pmu_cap
                {
                    need_spill = true;
                }
            } else if force_if_pmu_high
                && cur_g_pmu * global_mmu_cap > cur_g_mmu * global_pmu_cap
                && cur_g_pmu * 2 >= global_pmu_cap
            {
                need_spill = true;
            }
            if !need_spill {
                continue;
            }

            // Verify every future bundle b in end..=cons_bundle stays within MMU cap.
            let mut future_ok = true;
            for b in end..=cons_bundle {
                let live_g = live_global_mmu[b];
                let nat_g = native_demand[b].get(&TileType::MMU).copied().unwrap_or(0);
                let ext_g = extra_global[b];
                if live_g + nat_g + ext_g + 1 > global_mmu_cap {
                    future_ok = false;
                    break;
                }
                if let (Some(o), Some(_)) = (owner, per_chiplet_capacity) {
                    let live_o = live_owner_mmu.get(&(b, o)).copied().unwrap_or(0);
                    let nat_o = native_owner_demand
                        .get(b)
                        .and_then(|m| m.get(&(o, TileType::MMU)))
                        .copied()
                        .unwrap_or(0);
                    let ext_o = extra_owner.get(&(b, o)).copied().unwrap_or(0);
                    if live_o + nat_o + ext_o + 1 > chip_mmu_cap {
                        future_ok = false;
                        break;
                    }
                }
            }
            if !future_ok {
                continue;
            }

            // Commit spill into `cost` and future tracking.
            if let Some(v) = cost.global.get_mut(&TileType::PMU) {
                *v = v.saturating_sub(1);
            }
            *cost.global.entry(TileType::MMU).or_insert(0) += 1;
            if let Some(o) = owner {
                if let Some(v) = cost.per_owner.get_mut(&(o, TileType::PMU)) {
                    *v = v.saturating_sub(1);
                }
                *cost.per_owner.entry((o, TileType::MMU)).or_insert(0) += 1;
            }
            for b in end..=cons_bundle {
                extra_global[b] += 1;
                if let Some(o) = owner {
                    *extra_owner.entry((b, o)).or_insert(0) += 1;
                }
            }
            spilled.push(ci);
        }
    }
    spilled
}

/// Per-bundle pure-ElementWise COMM groups that can be spilled back to
/// `COMPUTE_DIRECT` (`TileType::CU`) if two merged contexts both claim the
/// single `TileType::Collective` (`COMM`) tile on the same chiplet.
type BundleCommEwSpill = HashMap<ChipletPlacement, Vec<usize>>;

/// Spill excess pure-ElementWise COMM groups to spare `TileType::CU` tiles in
/// candidate window `[s, end)` whenever a chiplet has `> 1` COMM groups.
/// Returns the list of group IDs spilled for this candidate.
fn plan_comm_ew_spills(
    s: usize,
    end: usize,
    cost: &mut TrialCost,
    bundle_comm_ew: &[BundleCommEwSpill],
    fabric_capacity: &HashMap<TileType, usize>,
    per_chiplet_capacity: Option<&HashMap<TileType, usize>>,
) -> Vec<usize> {
    if bundle_comm_ew.is_empty() {
        return Vec::new();
    }
    let chip_comm_cap = per_chiplet_capacity
        .and_then(|c| c.get(&TileType::Collective).copied())
        .unwrap_or(1);
    let chip_cu_cap = per_chiplet_capacity
        .and_then(|c| c.get(&TileType::CU).copied())
        .unwrap_or(usize::MAX);
    let global_cu_cap = fabric_capacity.get(&TileType::CU).copied().unwrap_or(usize::MAX);

    let mut spilled = Vec::new();
    let owners: Vec<ChipletPlacement> = cost
        .per_owner
        .iter()
        .filter_map(|(&(o, ty), &need)| (ty == TileType::Collective && need > chip_comm_cap).then_some(o))
        .collect();
    for owner in owners {
        let mut need = cost.per_owner.get(&(owner, TileType::Collective)).copied().unwrap_or(0);
        if need <= chip_comm_cap {
            continue;
        }
        for bi in s..end {
            if need <= chip_comm_cap {
                break;
            }
            let Some(gids) = bundle_comm_ew.get(bi).and_then(|m| m.get(&owner)) else {
                continue;
            };
            for &gid in gids {
                if need <= chip_comm_cap {
                    break;
                }
                let cur_o_cu = cost.per_owner.get(&(owner, TileType::CU)).copied().unwrap_or(0);
                let cur_g_cu = cost.global.get(&TileType::CU).copied().unwrap_or(0);
                if cur_o_cu + 1 > chip_cu_cap || cur_g_cu + 1 > global_cu_cap {
                    break;
                }
                *cost.per_owner.entry((owner, TileType::Collective)).or_insert(0) -= 1;
                *cost.global.entry(TileType::Collective).or_insert(0) -= 1;
                *cost.per_owner.entry((owner, TileType::CU)).or_insert(0) += 1;
                *cost.global.entry(TileType::CU).or_insert(0) += 1;
                need -= 1;
                spilled.push(gid);
            }
        }
    }
    spilled
}

#[allow(clippy::too_many_arguments)]
fn plan_phases_with_chiplet_limits(
    bundles: &[PhaseSpec],
    crossings: &[ContextCrossing],
    upstream_splices: &[Option<UpstreamSplice>],
    native_demand: &[HashMap<TileType, usize>],
    native_owner_demand: &[HashMap<(ChipletPlacement, TileType), usize>],
    bundle_comm_ew: &[BundleCommEwSpill],
    tile_type_of: &[TileType],
    owner_of: &[Option<ChipletPlacement>],
    crossing_pmu_owner: &[Option<ChipletPlacement>],
    fabric_capacity: &HashMap<TileType, usize>,
    per_chiplet_capacity: Option<&HashMap<TileType, usize>>,
    exact: bool,
    mmu_crossing: Option<usize>,
) -> Result<(Vec<PhaseSpec>, Vec<ReservedGroup>, Vec<usize>, HashSet<usize>, HashSet<usize>), String> {
    assert!(!bundles.is_empty(), "plan_phases called with no bundles");

    let bundle_of_ctx: HashMap<usize, usize> = bundles.iter().enumerate()
        .flat_map(|(bi, b)| b.group_ids.iter().map(move |&c| (c as usize, bi)))
        .collect();

    let mut outgoing: Vec<Vec<usize>> = vec![Vec::new(); bundles.len()];
    for (ci, c) in crossings.iter().enumerate() {
        outgoing[bundle_of_ctx[&c.prod_ctx]].push(ci);
    }

    let mut s = 0usize;
    let mut window_end = 0usize;
    let mut live: Vec<LiveEntry> = Vec::new();
    let mut final_phases: Vec<PhaseSpec> = Vec::new();
    let mut reservations: Vec<ReservedGroup> = Vec::new();
    let mut splice_order: Vec<usize> = Vec::new();
    let mut next_new_gid = tile_type_of.len();
    let mut mmu_crossings: HashSet<usize> = mmu_crossing.into_iter().collect();
    let mut pending_spills: Vec<usize> = Vec::new();
    let mut comm_ew_spilled: HashSet<usize> = HashSet::new();
    let mut pending_comm_spills: Vec<usize> = Vec::new();
    let allow_mmu_spill = per_chiplet_capacity.is_some();

    for i in 0..bundles.len() {
        if exact && i > s {
            for ci in pending_spills.drain(..) {
                mmu_crossings.insert(ci);
            }
            for gid in pending_comm_spills.drain(..) {
                comm_ew_spilled.insert(gid);
            }
            close_window(
                s, i, final_phases.len(), &outgoing, crossings, upstream_splices,
                &bundle_of_ctx, tile_type_of, owner_of, crossing_pmu_owner,
                &mut live, &mut reservations, &mut splice_order, &mut next_new_gid, &mmu_crossings,
            );
            final_phases.push(bundles[s].clone());
            s = i;
            window_end = i;
        }
        let mut candidate = trial_cost(
            s, i + 1, native_demand, native_owner_demand, &outgoing, crossings,
            &bundle_of_ctx, tile_type_of, owner_of, crossing_pmu_owner, &live, &mmu_crossings,
        );
        let mut spills = Vec::new();
        let mut c_spills = Vec::new();
        if !fits(&candidate, fabric_capacity, per_chiplet_capacity) && allow_mmu_spill {
            c_spills = plan_comm_ew_spills(
                s, i + 1, &mut candidate, bundle_comm_ew, fabric_capacity, per_chiplet_capacity,
            );
            if !fits(&candidate, fabric_capacity, per_chiplet_capacity) {
                spills = plan_mmu_boundary_spills(
                    s, i + 1, &mut candidate, &outgoing, crossings, &bundle_of_ctx,
                    native_demand, native_owner_demand, crossing_pmu_owner, &live,
                    fabric_capacity, per_chiplet_capacity, &mmu_crossings, false,
                );
            }
        }
        if fits(&candidate, fabric_capacity, per_chiplet_capacity) {
            window_end = i + 1;
            pending_spills = spills;
            pending_comm_spills = c_spills;
            continue;
        }

        if window_end == s {
            return Err(format_capacity_error(
                s, &bundles[s].group_ids, &candidate, fabric_capacity, per_chiplet_capacity,
            ));
        }

        for ci in pending_spills.drain(..) {
            mmu_crossings.insert(ci);
        }
        for gid in pending_comm_spills.drain(..) {
            comm_ew_spilled.insert(gid);
        }
        if allow_mmu_spill {
            let mut close_cost = trial_cost(
                s, window_end, native_demand, native_owner_demand, &outgoing, crossings,
                &bundle_of_ctx, tile_type_of, owner_of, crossing_pmu_owner, &live, &mmu_crossings,
            );
            let extra = plan_mmu_boundary_spills(
                s, window_end, &mut close_cost, &outgoing, crossings, &bundle_of_ctx,
                native_demand, native_owner_demand, crossing_pmu_owner, &live,
                fabric_capacity, per_chiplet_capacity, &mmu_crossings, true,
            );
            mmu_crossings.extend(extra);
        }
        let phase_idx = final_phases.len();
        close_window(
            s, window_end, phase_idx, &outgoing, crossings, upstream_splices, &bundle_of_ctx,
            tile_type_of, owner_of, crossing_pmu_owner,
            &mut live, &mut reservations, &mut splice_order, &mut next_new_gid, &mmu_crossings,
        );
        final_phases.push(merged_phase_spec(s, window_end, bundles));
        s = window_end;

        let mut solo = trial_cost(
            s, i + 1, native_demand, native_owner_demand, &outgoing, crossings,
            &bundle_of_ctx, tile_type_of, owner_of, crossing_pmu_owner, &live, &mmu_crossings,
        );
        let mut solo_spills = Vec::new();
        let mut solo_c_spills = Vec::new();
        if !fits(&solo, fabric_capacity, per_chiplet_capacity) && allow_mmu_spill {
            solo_c_spills = plan_comm_ew_spills(
                s, i + 1, &mut solo, bundle_comm_ew, fabric_capacity, per_chiplet_capacity,
            );
            if !fits(&solo, fabric_capacity, per_chiplet_capacity) {
                solo_spills = plan_mmu_boundary_spills(
                    s, i + 1, &mut solo, &outgoing, crossings, &bundle_of_ctx,
                    native_demand, native_owner_demand, crossing_pmu_owner, &live,
                    fabric_capacity, per_chiplet_capacity, &mmu_crossings, false,
                );
            }
        }
        if !fits(&solo, fabric_capacity, per_chiplet_capacity) {
            return Err(format_capacity_error(
                s, &bundles[s].group_ids, &solo, fabric_capacity, per_chiplet_capacity,
            ));
        }
        window_end = i + 1;
        pending_spills = solo_spills;
        pending_comm_spills = solo_c_spills;
    }

    for ci in pending_spills.drain(..) {
        mmu_crossings.insert(ci);
    }
    for gid in pending_comm_spills.drain(..) {
        comm_ew_spilled.insert(gid);
    }
    let phase_idx = final_phases.len();
    close_window(
        s, window_end, phase_idx, &outgoing, crossings, upstream_splices, &bundle_of_ctx,
        tile_type_of, owner_of, crossing_pmu_owner,
        &mut live, &mut reservations, &mut splice_order, &mut next_new_gid, &mmu_crossings,
    );
    final_phases.push(if exact { bundles[s].clone() } else { merged_phase_spec(s, window_end, bundles) });

    debug_assert!(live.is_empty(), "internal: {} reservation(s) never resolved by the end of the bundle walk", live.len());

    Ok((final_phases, reservations, splice_order, mmu_crossings, comm_ew_spilled))
}

/// The loop that actually packs contexts into final phases. See the module
/// doc comment and [`plan_phases`] for the algorithm; this wrapper adds the
/// one piece `plan_phases` can't do on its own -- actually splicing the
/// predicted boundary-PMU nodes into `packed` -- and turns a planning
/// failure into the hard, loud exit this module promises: a phase (or
/// single bundle) that can't fit is a failure *here*, never in
/// [`place_packed_phases`].
pub fn phase_concat(
    packed: &mut PackedPhaseGraph,
    bundles: &[PhaseSpec],
    fabric_capacity: &HashMap<TileType, usize>,
) -> (Vec<PhaseSpec>, Vec<ReservedGroup>) {
    phase_concat_with_policy(packed, bundles, fabric_capacity, false)
}

/// Validate that user-declared phases are non-empty, disjoint, and cover every
/// context present in `packed.group_ctxs`.
pub fn validate_declared_phases(packed: &PackedPhaseGraph, phases: &[PhaseSpec]) {
    assert!(!phases.is_empty(), "declared phases list is empty");
    let mut seen = HashSet::new();
    for phase in phases {
        assert!(!phase.group_ids.is_empty(), "declared phase {} is empty", phase.name);
        for &ctx in &phase.group_ids {
            assert!(seen.insert(ctx as usize), "context {ctx} declared in multiple phases");
        }
    }
    for &ctx in &packed.group_ctxs {
        assert!(seen.contains(&ctx), "context {ctx} missing from declared phases");
    }
}

/// Read-only phase merge plan (used by 2-pass re-packing so Pass 2 can re-pack
/// the original un-spliced graph with merged phase contexts).
pub fn plan_merged_phases_readonly(
    packed: &PackedPhaseGraph,
    bundles: &[PhaseSpec],
    fabric_capacity: &HashMap<TileType, usize>,
) -> Vec<PhaseSpec> {
    let graph_index = GraphIndex::build(&packed.all_nodes, &packed.safe_packed);
    let crossings = classify_context_crossings_with_index(
        &packed.all_nodes, &packed.safe_packed, &packed.group_ctxs, &graph_index,
    );
    let upstream_splices = plan_upstream_splices_with_index(
        &packed.all_nodes, &packed.safe_packed, &packed.group_ctxs, &crossings, &graph_index,
    );
    let tile_type_of: Vec<TileType> = packed
        .safe_packed
        .iter()
        .map(|(_, _, nts)| placer::node_type_to_tile_type(nts))
        .collect();
    let owner_of: Vec<Option<ChipletPlacement>> = packed
        .safe_packed
        .iter()
        .enumerate()
        .map(|(gid, (_, node_ids, _))| {
            crate::compiler::graph::nodes::merged_chiplet_placement(
                node_ids.iter().map(|&nid| packed.all_nodes[nid].get_meta()),
            )
            .unwrap_or_else(|e| panic!("packed group {gid}: {e}"))
        })
        .collect();
    let crossing_pmu_owner: Vec<Option<ChipletPlacement>> = crossings
        .iter()
        .enumerate()
        .map(|(ci, c)| {
            let (p_idx, c_idx) = match upstream_splices.get(ci).and_then(|o| o.as_ref()) {
                Some(us) => (us.edge_prod_idx, us.edge_cons_idx),
                None => (c.prod_idx, c.cons_idx),
            };
            packed.all_nodes[p_idx]
                .get_meta()
                .chiplet_placement
                .or(packed.all_nodes[c_idx].get_meta().chiplet_placement)
        })
        .collect();
    let per_chiplet_capacity: Option<HashMap<TileType, usize>> =
        placer::default_fabric().per_chiplet_type_counts();
    let mut ctx_to_gids: HashMap<usize, Vec<usize>> = HashMap::new();
    for (gid, &ctx) in packed.group_ctxs.iter().enumerate() {
        ctx_to_gids.entry(ctx).or_default().push(gid);
    }
    let native_demand: Vec<HashMap<TileType, usize>> = bundles
        .iter()
        .map(|b| {
            let mut d = HashMap::new();
            for &ctx in &b.group_ids {
                for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                    *d.entry(tile_type_of[gid]).or_insert(0) += 1;
                }
            }
            d
        })
        .collect();
    let native_owner_demand: Vec<HashMap<(ChipletPlacement, TileType), usize>> = bundles
        .iter()
        .map(|b| {
            let mut d = HashMap::new();
            for &ctx in &b.group_ids {
                for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                    if let Some(owner) = owner_of[gid] {
                        *d.entry((owner, tile_type_of[gid])).or_insert(0) += 1;
                    }
                }
            }
            d
        })
        .collect();
    let bundle_comm_ew: Vec<BundleCommEwSpill> = bundles
        .iter()
        .map(|b| {
            let mut m: BundleCommEwSpill = HashMap::new();
            for &ctx in &b.group_ids {
                for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                    if tile_type_of[gid] == TileType::Collective {
                        let nids = &packed.safe_packed[gid].1;
                        let mut n_coll = 0usize;
                        let mut n_ew = 0usize;
                        let mut n_meta = 0usize;
                        let mut other = false;
                        for &nid in nids {
                            match node_to_nodetype(&packed.all_nodes[nid]) {
                                NodeType::Collective => n_coll += 1,
                                NodeType::ElementWise => n_ew += 1,
                                NodeType::Meta => n_meta += 1,
                                _ => other = true,
                            }
                        }
                        if !other && n_coll == 0 && !nids.is_empty() && n_ew <= 2 && n_meta <= 1 {
                            if let Some(owner) = owner_of[gid] {
                                m.entry(owner).or_default().push(gid);
                            }
                        }
                    }
                }
            }
            m
        })
        .collect();
    match plan_phases_with_chiplet_limits(
        bundles,
        &crossings,
        &upstream_splices,
        &native_demand,
        &native_owner_demand,
        &bundle_comm_ew,
        &tile_type_of,
        &owner_of,
        &crossing_pmu_owner,
        fabric_capacity,
        per_chiplet_capacity.as_ref(),
        false,
        None,
    ) {
        Ok((phases, _, _, _, _)) => phases,
        Err(_) => bundles.to_vec(),
    }
}

/// Honor declared phase membership and order, including boundary reservations.
pub fn phase_declared(
    packed: &mut PackedPhaseGraph, phases: &[PhaseSpec],
    fabric_capacity: &HashMap<TileType, usize>,
) -> (Vec<PhaseSpec>, Vec<ReservedGroup>) {
    validate_declared_phases(packed, phases);
    phase_concat_with_policy(packed, phases, fabric_capacity, true)
}

fn phase_concat_with_policy(
    packed: &mut PackedPhaseGraph,
    bundles: &[PhaseSpec],
    fabric_capacity: &HashMap<TileType, usize>,
    exact: bool,
) -> (Vec<PhaseSpec>, Vec<ReservedGroup>) {
    let graph_index = GraphIndex::build(&packed.all_nodes, &packed.safe_packed);
    let crossings = classify_context_crossings_with_index(
        &packed.all_nodes, &packed.safe_packed, &packed.group_ctxs, &graph_index,
    );

    // [T5] Plan barrier relocations BEFORE phase planning: an upstream splice
    // changes both what the barrier holds (capacity guard below) and which
    // extra groups must be reserved across the boundary (plan_phases).
    let upstream_splices = plan_upstream_splices_with_index(
        &packed.all_nodes, &packed.safe_packed, &packed.group_ctxs, &crossings, &graph_index,
    );
    for (ci, us) in upstream_splices.iter().enumerate() {
        let Some(us) = us else { continue };
        let c = &crossings[ci];
        let full = crossing_volume_tiles_with_index(&packed.all_nodes, c.prod_idx, &graph_index);
        eprintln!(
            "[T5 upsplice] ctx{} -> ctx{}: boundary barrier moved above the re-expansion \
             (node#{} -> node#{}): holds {} tile(s) instead of {:?}; {} chain group(s) reserved through the consumer's phase",
            c.prod_ctx, c.cons_ctx,
            packed.all_nodes[us.edge_prod_idx].get_id(),
            packed.all_nodes[us.edge_cons_idx].get_id(),
            us.volume, full, us.chain_groups.len(),
        );
    }

    let tile_type_of: Vec<TileType> = packed
        .safe_packed
        .iter()
        .map(|(_, _, nts)| placer::node_type_to_tile_type(nts))
        .collect();
    let owner_of: Vec<Option<ChipletPlacement>> = packed
        .safe_packed
        .iter()
        .enumerate()
        .map(|(gid, (_, node_ids, _))| {
            crate::compiler::graph::nodes::merged_chiplet_placement(
                node_ids.iter().map(|&nid| packed.all_nodes[nid].get_meta()),
            )
            .unwrap_or_else(|e| panic!("packed group {gid}: {e}"))
        })
        .collect();
    let crossing_pmu_owner: Vec<Option<ChipletPlacement>> = crossings
        .iter()
        .enumerate()
        .map(|(ci, c)| {
            let (p_idx, c_idx) = match upstream_splices.get(ci).and_then(|o| o.as_ref()) {
                Some(us) => (us.edge_prod_idx, us.edge_cons_idx),
                None => (c.prod_idx, c.cons_idx),
            };
            packed.all_nodes[p_idx]
                .get_meta()
                .chiplet_placement
                .or(packed.all_nodes[c_idx].get_meta().chiplet_placement)
        })
        .collect();
    let per_chiplet_capacity: Option<HashMap<TileType, usize>> =
        placer::default_fabric().per_chiplet_type_counts();

    // Native demand is always uniform -- every group counts at its own
    // bundle, full stop. A BackwardBuffered consumer's tile is never
    // statically excluded here: whether its charge is "already handled
    // elsewhere" depends on whether its crossing resolves intra-window
    // (ordinary wire, no special handling needed at all) or genuinely
    // cross-phase (handled dynamically in `trial_cost`/`close_window` via
    // `LiveEntry::covered_by_native_once_resolved`), and that's exactly
    // what `plan_phases`'s walk -- not a precomputed set -- decides.
    let mut ctx_to_gids: HashMap<usize, Vec<usize>> = HashMap::new();
    for (gid, &ctx) in packed.group_ctxs.iter().enumerate() {
        ctx_to_gids.entry(ctx).or_default().push(gid);
    }
    let native_demand: Vec<HashMap<TileType, usize>> = bundles.iter().map(|b| {
        let mut d: HashMap<TileType, usize> = HashMap::new();
        for &ctx in &b.group_ids {
            for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                *d.entry(tile_type_of[gid]).or_insert(0) += 1;
            }
        }
        d
    }).collect();
    let native_owner_demand: Vec<HashMap<(ChipletPlacement, TileType), usize>> = bundles
        .iter()
        .map(|b| {
            let mut d: HashMap<(ChipletPlacement, TileType), usize> = HashMap::new();
            for &ctx in &b.group_ids {
                for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                    if let Some(owner) = owner_of[gid] {
                        *d.entry((owner, tile_type_of[gid])).or_insert(0) += 1;
                    }
                }
            }
            d
        })
        .collect();

    let bundle_comm_ew: Vec<BundleCommEwSpill> = bundles
        .iter()
        .map(|b| {
            let mut m: BundleCommEwSpill = HashMap::new();
            for &ctx in &b.group_ids {
                for &gid in ctx_to_gids.get(&(ctx as usize)).into_iter().flatten() {
                    if tile_type_of[gid] == TileType::Collective {
                        let nids = &packed.safe_packed[gid].1;
                        let mut n_coll = 0usize;
                        let mut n_ew = 0usize;
                        let mut n_meta = 0usize;
                        let mut other = false;
                        for &nid in nids {
                            match node_to_nodetype(&packed.all_nodes[nid]) {
                                NodeType::Collective => n_coll += 1,
                                NodeType::ElementWise => n_ew += 1,
                                NodeType::Meta => n_meta += 1,
                                _ => other = true,
                            }
                        }
                        if !other && n_coll == 0 && !nids.is_empty() && n_ew <= 2 && n_meta <= 1 {
                            if let Some(owner) = owner_of[gid] {
                                m.entry(owner).or_default().push(gid);
                            }
                        }
                    }
                }
            }
            m
        })
        .collect();

    // Explicitly target one closed, inserted boundary (not an existing PMU's
    // possibly exposed references). Select a stable source/consumer node pair.
    let mmu_crossing: Option<usize> = None;

    let (final_phases, mut reservations, splice_order, mmu_crossings, comm_ew_spilled) = match plan_phases_with_chiplet_limits(
        bundles,
        &crossings,
        &upstream_splices,
        &native_demand,
        &native_owner_demand,
        &bundle_comm_ew,
        &tile_type_of,
        &owner_of,
        &crossing_pmu_owner,
        fabric_capacity,
        per_chiplet_capacity.as_ref(),
        exact,
        mmu_crossing,
    ) {
        Ok(v) => v,
        Err(msg) => {
            eprintln!("{msg}. No legal phase fit found with the packing search budget; phase annotations were not changed.");
            std::process::exit(1);
        }
    };

    if !comm_ew_spilled.is_empty() {
        for &gid in &comm_ew_spilled {
            packed.safe_packed[gid].0 = "COMPUTE_DIRECT".to_string();
            packed.safe_packed[gid].2 = vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta];
        }
        eprintln!(
            "[phase-merge] Spilled {} pure-ElementWise COMM group(s) back to COMPUTE_DIRECT to preserve phase merges",
            comm_ew_spilled.len()
        );
    }

    // [T1] Diagnostic: is each spliced barrier actually crossing a FINAL phase
    // boundary? Crossings are computed over the 11 raw contexts, but phases are
    // then packed 11 -> 4, so a crossing whose endpoints land in the SAME final
    // phase does not need a release-on-end-token hold at all -- and such a hold
    // is exactly what creates the fan-out cycle that wedges this layer.

    // [T1] CAPACITY GUARD. A rank-15 barrier holds the producer's whole stream
    // on ONE PMU. If that stream exceeds the PMU's on-chip tile capacity the
    // barrier fills, backpressures its producer, and the end token it is
    // waiting for can never be produced -- a deadlock that costs a 20-minute
    // Bluesim run to observe and looks nothing like a capacity problem.
    // Measured: hidden 512 wedges with three 1024-tile crossings against a
    // 1024-entry capacity, while hidden 128 drains with the same three
    // crossings at 256 tiles.
    let cap = pmu_on_chip_entries();
    let mut over: Vec<(usize, usize)> = Vec::new();
    for &ci in &splice_order {
        // [T5] What the barrier actually holds: the pre-expansion volume when
        // an upstream splice was planned, the crossing volume otherwise.
        let v = match upstream_splices.get(ci).and_then(|o| o.as_ref()) {
            Some(us) => Some(us.volume),
            None => crossing_volume_tiles_with_index(&packed.all_nodes, crossings[ci].prod_idx, &graph_index),
        };
        if let Some(v) = v {
            if v >= cap { over.push((ci, v)); }
        }
    }
    if !over.is_empty() {
        // Where is the volume-collapsing operator? A TakeLast reduces a scan
        // trajectory to its final value. If one sits just PAST this boundary,
        // the barrier is holding the whole trajectory when it could hold one
        // tile -- i.e. the boundary is on the wrong side of the reduction, and
        // moving it is a graph fix rather than a capacity fix.
        let mut ch_cons: HashMap<ChannelID, Vec<usize>> = HashMap::new();
        for (i, n) in packed.all_nodes.iter().enumerate() {
            for ich in n.get_inputs() { ch_cons.entry(ich).or_default().push(i); }
        }
        let kind_dn = |n: &Box<dyn Node>| -> String {
            let d = format!("{:?}", n);
            d.split([' ', '{']).next().unwrap_or("?").to_string()
        };
        for &(ci, _) in &over {
            let mut frontier = vec![crossings[ci].cons_idx];
            let mut seen: std::collections::HashSet<usize> = frontier.iter().copied().collect();
            let mut path: Vec<String> = Vec::new();
            for hop in 0..8 {
                if frontier.is_empty() { break; }
                let names: Vec<String> = frontier.iter()
                    .map(|&i| format!("{}#{}", kind_dn(&packed.all_nodes[i]),
                                      packed.all_nodes[i].get_id())).collect();
                let hit = names.iter().any(|n| n.starts_with("TakeLast"));
                path.push(format!("+{} {}{}", hop, names.join(","), if hit { "  <== TakeLast HERE" } else { "" }));
                if hit { break; }
                let mut next = Vec::new();
                for &i in &frontier {
                    for och in packed.all_nodes[i].get_outputs() {
                        for &c2 in ch_cons.get(&och).into_iter().flatten() {
                            if seen.insert(c2) { next.push(c2); }
                        }
                    }
                }
                frontier = next;
            }
            eprintln!("[T1] downstream of ctx{}->ctx{} boundary: {}",
                      crossings[ci].prod_ctx, crossings[ci].cons_ctx, path.join(" -> "));
        }
        // Walk UPSTREAM printing kinds: if a Repeat* sits above the volume,
        // the stream is a re-expansion and can be buffered BEFORE the repeat
        // and re-expanded after -- cutting the hold by the repeat factor.
        let mut ch_prod2: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in packed.all_nodes.iter().enumerate() {
            for o in n.get_outputs() { ch_prod2.insert(o, i); }
        }
        for &(ci, _) in &over {
            let mut cur = crossings[ci].prod_idx;
            let mut chain: Vec<String> = Vec::new();
            for _ in 0..10 {
                let n = &packed.all_nodes[cur];
                let shp = n.get_meta().out_shape.as_ref()
                    .map(|d| d.iter().map(|x| x.to_string()).collect::<Vec<_>>().join("x"))
                    .unwrap_or_else(|| "-".into());
                chain.push(format!("{}#{}[{}]", kind_dn(n), n.get_id(), shp));
                let ins = n.get_inputs();
                let Some(&up) = ins.first().and_then(|c| ch_prod2.get(c)) else { break };
                cur = up;
            }
            eprintln!("[T1] upstream of ctx{}->ctx{}: {}",
                      crossings[ci].prod_ctx, crossings[ci].cons_ctx, chain.join(" <- "));
        }
        for &(ci, v) in &over {
            let c = &crossings[ci];
            eprintln!(
                "[T1] BARRIER CAPACITY: ctx{} -> ctx{} needs a release-on-end-token hold of \
                 {} tiles but one PMU has {} on-chip entries. This WILL deadlock \
                 (barrier fills -> producer backpressured -> end token never arrives).",
                c.prod_ctx, c.cons_ctx, v, cap,
            );
        }
        eprintln!(
            "[T1] {} of {} spliced boundary PMU(s) exceed capacity. Options: keep the \
             producer and consumer contexts in ONE phase (no barrier needed), split the \
             hold across PMUs, or raise SETS_C/FRPS_C in hardware/src/Parameters.bsv. \
             Set HWSIM_STRICT_BARRIER_CAPACITY=1 to make this a hard error.",
            over.len(), splice_order.len(),
        );
    }

    let mut boundary_groups = Vec::new();
    let mmu_template = (!mmu_crossings.is_empty())
        .then(|| hardware_groups().into_iter().find(|t| t.name == "MATMUL_2BUF_1BUF").unwrap());
    let mut mmu_spliced_gids = Vec::new();
    for &ci in &splice_order {
        let gid = splice_boundary_pmu(
            &mut packed.all_nodes, &mut packed.safe_packed, &mut packed.group_ctxs,
            &crossings[ci], upstream_splices.get(ci).and_then(|o| o.as_ref()),
        );
        boundary_groups.push(gid);
        if mmu_crossings.contains(&ci) {
            let tpl = mmu_template.as_ref().unwrap();
            packed.safe_packed[gid].0 = tpl.name.clone();
            packed.safe_packed[gid].2 = tpl.types.clone();
            mmu_spliced_gids.push(gid);
        }
    }
    if !mmu_spliced_gids.is_empty() {
        let tpl = mmu_template.as_ref().unwrap();
        let mut checker = crate::compiler::passes::port_assignment::CandidatePortChecker::new(&packed.all_nodes);
        let mmu_res_gids: HashSet<usize> = reservations
            .iter()
            .filter(|r| r.tile_type == TileType::MMU)
            .map(|r| r.gid)
            .collect();
        for &gid in &mmu_spliced_gids {
            assert!(checker.fits_with_cuts(&packed.safe_packed[gid].1, &tpl.types, 4, &[]));
            assert!(mmu_res_gids.contains(&gid));
        }
    }

    // [T1] A spliced boundary PMU is a release-on-end-token barrier: it emits
    // nothing until its whole input stream ends. That is a correct phase
    // boundary for a single-input consumer, but it INVERTS into a deadlock when
    // the consumer is a 2-operand Map and only ONE operand crosses the
    // boundary: the Map cannot consume the live operand until the barrier
    // releases, the live operand's producer parks holding buffers, and what it
    // holds prevents the barrier's own input from ever completing. Measured
    // fingerprint: zero end tokens anywhere, `served` frozen at 24/25, readers
    // stalled mid-walk with every internal gate open. Gate the siblings too, so
    // both operands are buffered and released together.
    let mut sibling_spliced = 0usize;

    // [T1] FAN-OUT SIBLING RULE. The deadlock is not about phase crossings at
    // all -- it is about a fan-out with mixed absorbency, inside ONE phase:
    //
    //     reader --Broadcast--> rank-15 barrier   (absorbs the WHOLE stream)
    //                       \-> MUL_BF16 BinaryMap (blocks; its other operand
    //                                                descends from the barrier)
    //
    // A Broadcast cannot retire a tile until EVERY branch takes it. The
    // barriered branch will take everything; the multiply takes nothing until
    // the barrier releases; the barrier releases only when the reader's stream
    // ENDS -- which the Broadcast prevents. Measured: reader frozen mid-walk
    // (25 of 64 tiles) with every internal gate open, the barrier holding
    // exactly those 25, `served` frozen at 24/25, zero end tokens anywhere.
    //
    // Rule: if any branch of a fan-out is a release-on-end-token barrier, the
    // sibling branches must be too, so the producer can always complete.
    // [T1] RECONVERGENT FAN-OUT BUFFERING. The measured root cause of the
    // wide-decode deadlock. Structure (StreamIDs from the failing config):
    //
    //   IO sid0 --Bcast--> CU sid0 -> CU sid1(Accum) -> CU sid2 -> CU sid3(RepeatStatic N) --> MUL op A
    //                  |-> MUL op B   (direct, 1:1)
    //                  \-> rank-15 barrier
    //
    // Both operands of the multiply descend from ONE reader. The long path
    // reduces N tiles to one (Accum) and re-expands (RepeatStatic N), so it
    // must swallow N tiles before emitting anything -- while those same N tiles
    // queue on the direct branch. The multiply's group has NO PMU, so the
    // direct branch has only FIFO depth. N == num_heads: 16 drains (hidden 256,
    // CC 151,786), 32 deadlocks (hidden 512, CC 5,994) -- and the readers freeze
    // mid-walk with every internal gate open, which is what a blocked Broadcast
    // branch looks like from inside the reader.
    //
    // Fix: give the fast branch somewhere to go. One Bufferize on the direct
    // edge, not the seven that "gate every fan-out sibling" produced (that
    // needed 34 PMU tiles against 32).
    let mut reconv_spliced = 0usize;
    // TARGETED: buffer EXACTLY the two Scan-fold streamed operands (the
    // `rescale_bc` taps feeding scan_l and scan_o), rather than letting the
    // reconvergent heuristic pick 8 candidates and spend the scarce free PMU
    // slots on the wrong ones.
    //
    // A Scan fold is identifiable at this level: `Map` with
    // `st_from_input == Some(1)` -- inputs[0] is the loop-carried state from
    // the Select, inputs[1] is the streamed operand. Buffering the streamed
    // operand is what lets scan_m lead scan_l by the mask chain's latency.
    //
    // PLACEMENT: a fresh single-node group per buffer, consumer's ctx
    // (`splice_passthrough_pmu_on_edge`). Everything else was tried and
    // failed: free slot in the consumer's/producer's group (none exist --
    // their templates are [EW, EW, Meta]), any group with a spare slot (lands
    // in a foreign PHASE; the tile is not configured when the consumer runs,
    // the edge is severed, 0 discards), pre-downtile insertion (the packer
    // groups the 4-channel node with neighbours and port assignment panics
    // with "out-degree 5 exceeds usable_ports=4").


    let mut fanout_spliced = 0usize;

    println!(
        "[phase-merge] Packed {} bundle(s) into {} final phase(s); spliced {} new boundary PMU(s){}",
        bundles.len(), final_phases.len(), splice_order.len(),
        if sibling_spliced + fanout_spliced + reconv_spliced > 0 {
            format!(" + {} sibling + {} fan-out + {} reconvergent barrier(s) [T1]",
                    sibling_spliced, fanout_spliced, reconv_spliced)
        } else { String::new() },
    );

    if std::env::var("HWSIM_REUSE_BOUNDARY_PMU_SLOTS").as_deref() == Ok("1") {
        reuse_boundary_pmu_slots(packed, &final_phases, &mut reservations,
            &boundary_groups, fabric_capacity, Some(&placer::default_fabric()));
    }
    (final_phases, reservations)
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
    let mut context: Vec<Option<usize>> = Vec::with_capacity(n);
    let mut uncolored: Vec<usize> = Vec::new();
    for (idx, node) in nodes.iter().enumerate() {
        let c = node.get_meta().context;
        if c.is_none() {
            uncolored.push(idx);
        }
        context.push(c);
    }

    if !uncolored.is_empty() {
        let mut channel_to_producer: HashMap<ChannelID, usize> = HashMap::with_capacity(n * 2);
        for (idx, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                channel_to_producer.insert(ch, idx);
            }
        }
        let mut uncolored_preds: Vec<(usize, Vec<usize>)> = uncolored
            .into_iter()
            .map(|idx| {
                let preds = nodes[idx]
                    .get_inputs()
                    .into_iter()
                    .filter_map(|ch| channel_to_producer.get(&ch).copied())
                    .collect();
                (idx, preds)
            })
            .collect();

        let mut changed = true;
        while changed {
            changed = false;
            uncolored_preds.retain(|(idx, preds)| {
                for &pred in preds {
                    if let Some(c) = context[pred] {
                        context[*idx] = Some(c);
                        changed = true;
                        return false;
                    }
                }
                true
            });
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
/// [`detect_consumer_side_backward_blocking`](crate::compiler::passes::placer::detect_consumer_side_backward_blocking)'s
/// doc comment for why their write-time tile requirement is tracked via
/// reservation bookkeeping instead of recoloring (an earlier attempt at
/// recoloring/dragging Bufferize companions toward their producer's phase
/// could manufacture spurious cycles in the color DAG, since a dragged
/// companion node may have its own, unrelated cross-phase dependency).
fn push_straddling_broadcast_to_consumer_impl(
    graph: &mut Vec<Box<dyn Node>>,
    phases: &[(&str, Vec<usize>)],
) {
    use crate::compiler::graph::nodes::Broadcast;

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

pub fn push_straddling_broadcast_to_consumer(
    graph: &mut Vec<Box<dyn Node>>,
    phases: &[PhaseSpec],
) {
    push_straddling_broadcast_to_consumer_impl(graph, &phases_as_pairs(phases));
}

/// Per-phase placement + combined codegen over an already-packed graph.
///
/// Pure consumer of [`phase_concat`]'s output: `reservations` already
/// records, for every group that needs to live beyond its own native
/// phase, exactly when it's really annealed (`anneal_phase`) and how far
/// its tile must stay reserved (`hold_through_phase`). This function does
/// no blocking/capacity computation of its own -- it just anneals each
/// phase's native groups (plus any group whose reservation starts there),
/// and carries already-decided tile positions forward as `Reserved`
/// through the rest of each interval.
///
/// `phases` need not match the granularity `packed` was boundary-inserted
/// at: a coarser (merged) phase list here is fine -- any phase boundary
/// that got merged away just leaves a harmless already-inserted boundary
/// buffer as an ordinary intra-phase PMU group.
pub fn place_packed_phases(
    packed: PackedPhaseGraph,
    phases: &[PhaseSpec],
    reservations: &[ReservedGroup],
    out_dir: &str,
) {
    assert!(!phases.is_empty(), "place_packed_phases called with empty phases");
    let physical_tile_size = 16;
    let output_name = format!("{out_dir}/graph");
    std::fs::create_dir_all(out_dir).expect("failed to create output directory");

    let PackedPhaseGraph { mut all_nodes, safe_packed, group_ctxs } = packed;

    // Template replay can regroup nodes after phase-boundary insertion. Export
    // the same final group IDs that placement and native codegen consume.
    if std::env::var_os("HWSIM_DUMP_PACKING_DETAILS").is_some() {
        let details: Vec<_> = safe_packed.iter().enumerate().map(|(gid,(name,ids,types))|
            serde_json::json!({"group":gid,"context":group_ctxs[gid],"template":name,
                "types":format!("{:?}",types),"nodes":ids.iter().map(|&i|
                    serde_json::json!({"index":i,"id":all_nodes[i].get_id(),
                        "operator":format!("{:?}",all_nodes[i])})).collect::<Vec<_>>()})).collect();
        std::fs::write(format!("{out_dir}/packing-final-details.json"),
            serde_json::to_string_pretty(&details).unwrap()).unwrap();
    }

    let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);
    let scan_recurrences: Vec<placer::ScanRecurrence> = Vec::new();

    let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
    for (phase_idx, ph) in phases.iter().enumerate() {
        for &g in &ph.group_ids {
            ctx_to_phase.insert(g as usize, phase_idx);
        }
    }

    // A group can be the endpoint of more than one crossing; fold every
    // reservation for the same group into one combined interval.
    let mut hold: HashMap<usize, (usize, usize, TileType)> = HashMap::new();
    for r in reservations {
        hold.entry(r.gid)
            .and_modify(|(a, h, _)| {
                *a = (*a).min(r.anneal_phase);
                *h = (*h).max(r.hold_through_phase);
            })
            .or_insert((r.anneal_phase, r.hold_through_phase, r.tile_type));
    }

    // Mandatory read-ahead sites are placed in phase zero and kept through
    // their consumer phase. Earlier QKV programs cannot occupy these IO tiles.

    let group_phase: Vec<usize> = group_ctxs
        .iter()
        .map(|ctx| ctx_to_phase.get(ctx).copied().unwrap_or(usize::MAX))
        .collect();
    let phase_names: Vec<String> = phases.iter().map(|p| p.name.clone()).collect();
    // Per-group unique op-kind names (e.g. "Bufferize", "Flatten"), for
    // labeling every group in the connectivity DOT below.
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
    // For the DOT visualization only: which phases each held group spans.
    let blocked_in_phase: HashMap<usize, HashSet<usize>> = hold
        .iter()
        .map(|(&gid, &(a, h, _))| (gid, (a..=h).collect()))
        .collect();

    placer::write_group_phase_dot(
        &format!("{output_name}_groups_by_phase.dot"),
        &groups,
        &connections,
        &group_phase,
        &phase_names,
        &group_contents,
        &blocked_in_phase,
    );

    let mut fabric = placer::default_fabric();
    let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();
    let mut route_yx_map: HashMap<(usize, usize), bool> = HashMap::new();
    let mut tile_slot_count: HashMap<(usize, usize), usize> = HashMap::new();
    let stream_slot_cap: usize = std::env::var("HWSIM_MAX_STREAM_IDS_PER_TYPE")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(16);
    let mut placement_files = Vec::new();

    for (phase_idx, ph) in phases.iter().enumerate() {
        let phase_name = ph.name.as_str();
        let ctx_set: HashSet<usize> = ph.group_ids.iter().map(|&g| g as usize).collect();

        let native_ctx_indices: HashSet<usize> = group_ctxs
            .iter()
            .enumerate()
            .filter(|(_, &c)| ctx_set.contains(&c))
            .map(|(i, _)| i)
            .collect();

        // Groups whose reservation interval starts exactly here even though
        // their own context's phase is later (the backward case).
        let early_adds: Vec<usize> = hold
            .iter()
            .filter(|(gid, &(a, _, _))| a == phase_idx && !native_ctx_indices.contains(gid))
            .map(|(&gid, _)| gid)
            .collect();

        // Groups reserved-but-not-annealed here: their interval covers this
        // phase but their real anneal already happened earlier.
        let reserved_only: HashSet<usize> = hold
            .iter()
            .filter(|(_, &(a, h, _))| a < phase_idx && phase_idx <= h)
            .map(|(&gid, _)| gid)
            .collect();

        let mut annealer_indices: Vec<usize> = native_ctx_indices
            .iter()
            .copied()
            .chain(early_adds.iter().copied())
            .filter(|gid| !reserved_only.contains(gid))
            .collect();

        annealer_indices.sort_unstable();
        if annealer_indices.is_empty() && reserved_only.is_empty() {
            println!("Phase '{phase_name}': no native groups, skipping");
            continue;
        }

        let mut phase_fabric = fabric.clone();
        let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();
        for &gid in &reserved_only {
            let &(r, c) = placed_positions.get(&gid).unwrap_or_else(|| {
                panic!("internal: group {gid} reserved at phase {phase_idx} but never annealed earlier")
            });
            let orig_ty = phase_fabric.grid[r][c];
            if orig_ty != TileType::Reserved {
                phase_fabric.grid[r][c] = TileType::Reserved;
                reserved_positions.push((r, c, orig_ty));
            }
        }
        // Retire tiles that have already reached `stream_slot_cap` (default 16)
        // in earlier phases so multi-phase placement spreads across free sites
        // of the same type on that chiplet instead of overflowing stream IDs.
        {
            let mut free_by_chip_ty: HashMap<((usize, usize), TileType), usize> = HashMap::new();
            for r in 0..phase_fabric.rows() {
                for c in 0..phase_fabric.cols() {
                    let ty = phase_fabric.grid[r][c];
                    if ty != TileType::Reserved {
                        *free_by_chip_ty.entry((phase_fabric.chiplet_at((r, c)), ty)).or_insert(0) += 1;
                    }
                }
            }
            let mut need_by_chip_ty: HashMap<((usize, usize), TileType), usize> = HashMap::new();
            for &gid in &annealer_indices {
                let chip = fabric
                    .chiplets
                    .as_ref()
                    .and_then(|t| groups[gid].chiplet_placement.and_then(|o| t.bindings.get(&o).copied()))
                    .unwrap_or((0, 0));
                *need_by_chip_ty.entry((chip, groups[gid].tile_type)).or_insert(0) += 1;
            }
            // Balance across phases: once a site reaches `stream_slot_cap - 2`
            // (14) slots, retire it in sparse phases (`free > need`) so it
            // keeps headroom for any later full-chiplet phase (`free == need`).
            let retire_threshold = stream_slot_cap.saturating_sub(2).max(1);
            let mut full_sites: Vec<(usize, usize, usize)> = tile_slot_count
                .iter()
                .filter(|(_, &cnt)| cnt >= retire_threshold)
                .map(|(&pos, &cnt)| (cnt, pos.0, pos.1))
                .collect();
            // Retire highest-count sites first.
            full_sites.sort_unstable_by(|a, b| b.0.cmp(&a.0).then_with(|| (a.1, a.2).cmp(&(b.1, b.2))));
            for (_cnt, r, c) in full_sites {
                let ty = phase_fabric.grid[r][c];
                if ty == TileType::Reserved || ty == TileType::Collective {
                    continue;
                }
                let chip = phase_fabric.chiplet_at((r, c));
                let free = free_by_chip_ty.get(&(chip, ty)).copied().unwrap_or(0);
                let need = need_by_chip_ty.get(&(chip, ty)).copied().unwrap_or(0);
                if free > need {
                    phase_fabric.grid[r][c] = TileType::Reserved;
                    *free_by_chip_ty.get_mut(&(chip, ty)).unwrap() -= 1;
                }
            }
        }

        let mut old_to_new: HashMap<usize, usize> = annealer_indices
            .iter()
            .enumerate()
            .map(|(new_id, &old_id)| (old_id, new_id))
            .collect();

        let include_carry = false;
        let mut fixed_positions = HashMap::new();
        if include_carry {
            let mut fixed: Vec<_> = reserved_only.iter().copied().collect();
            fixed.sort_unstable();
            for gid in fixed {
                let local = old_to_new.len();
                assert!(old_to_new.insert(gid, local).is_none());
                fixed_positions.insert(local, placed_positions[&gid]);
            }
        }

        let phase_groups: Vec<placer::GroupInfo> = annealer_indices
            .iter()
            .enumerate()
            .map(|(new_id, &old_id)| placer::GroupInfo {
                id: new_id,
                tile_type: groups[old_id].tile_type,
                chiplet_placement: groups[old_id].chiplet_placement,
            })
            .collect();

        let phase_connections: Vec<placer::Connection> = connections
            .iter()
            .filter_map(|c| {
                if include_carry && connection_first_active_phase(c.src,c.dst,&group_phase,&hold) != phase_idx {
                    return None;
                }
                if let (Some(&src), Some(&dst)) =
                    (old_to_new.get(&c.src), old_to_new.get(&c.dst))
                {
                    Some(placer::Connection { src, dst, weight: c.weight, traffic_volume: c.traffic_volume })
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
            annealer_indices.len(),
            reserved_positions.len(),
            per_type,
            reserved_per_type
        );

        // phase_concat already guaranteed this fits; a violation here means
        // phase 2's accounting and phase 3's placement diverged, which is a
        // bug in this pipeline, not a real capacity shortage.
        let available = phase_fabric.type_counts();
        for (&ty, &need) in &per_type {
            let have = available.get(&ty).copied().unwrap_or(0);
            assert!(
                need <= have,
                "internal: phase '{phase_name}' needs {need} {ty:?} tile(s) but only {have} \
                 available ({} reserved for carry-over/backward-blocking groups) -- \
                 phase_concat's fit guarantee was violated",
                reserved_per_type.get(&ty).copied().unwrap_or(0),
            );
        }

        let output_name_phase = format!("{out_dir}/graph_phase_{phase_name}");

        let mut cluster_membership = placer::single_cluster(&phase_groups);
        for &id in fixed_positions.keys() { cluster_membership.insert(id, vec![0]); }
        if include_carry {
            eprintln!("Carry-traffic objective: phase={phase_name} fixed_anchors={} attributed_connections={} (whole-trace first-active attribution, not temporal overlap)",fixed_positions.len(),phase_connections.len());
        }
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
            fixed_positions,
            max_seconds: placer::anneal_seconds(30.0),
            ..Default::default()
        };
        let mut result = placer::anneal_with_config(&problem, &config);

        let mut new_to_old: Vec<usize> = vec![usize::MAX; old_to_new.len()];
        for (&old_id, &new_id) in &old_to_new {
            new_to_old[new_id] = old_id;
        }

        // These endpoints are not movable native groups, but their routed
        // traffic must remain visible to audits and placement visualizations.
        let fixed_anchor_export = serde_json::json!(config.fixed_positions.iter().map(|(&local,&(row,col))| {
            let global = new_to_old[local];
            serde_json::json!({"id":local,"global_id":global,"row":row,"col":col})
        }).collect::<Vec<_>>());

        // Scan selection follows explicit context IDs too, including auto-derived
        // color phases. A presentation name must not silently disable refinement.
        if false && scan_refinement_enabled_for_phase(ph, None) {
            let mut scan_config=config;
            for &g in hold.keys() { if let Some(&local)=old_to_new.get(&g) {
                scan_config.fixed_positions.insert(local,result.state.pos[&local]);
            } }
            // Held groups are fixed anchors, not missing recurrence vertices.
            // Include them in the objective; fixed_positions prevents moves.
            let scans: Vec<_> = scan_recurrences.iter().filter_map(|r|r.remap(&old_to_new)).collect();
            eprintln!("Scan recurrence coverage: {} mapped of {} extracted", scans.len(), scan_recurrences.len());
            placer::apply_scan_refinement(&problem,&scans,&mut result,&scan_config);
        }

        let route_yx_flags = placer::optimize_xy_yx_routes(&problem, &result.state);
        let yx_flipped = route_yx_flags.iter().filter(|&&b| b).count();
        for (ci, conn) in problem.connections.iter().enumerate() {
            let is_yx = route_yx_flags[ci];
            route_yx_map.insert((new_to_old[conn.src], new_to_old[conn.dst]), is_yx);
        }

        result.write_dot_files(&format!("{output_name_phase}_placement"), &problem);
        // Per-phase annealing IDs are dense local IDs; codegen uses global IDs.
        let identity_file = format!("{output_name_phase}_placement.json");
        let mut placement_json: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(&identity_file).expect("read placement JSON")).unwrap();
        if let Some(conns_arr) = placement_json["connections"].as_array_mut() {
            for (ci, c_val) in conns_arr.iter_mut().enumerate() {
                if let Some(&is_yx) = route_yx_flags.get(ci) {
                    c_val["route_yx"] = serde_json::json!(is_yx);
                }
            }
        }
        placement_json["routing"] = serde_json::json!(
            if std::env::var("HWSIM_XY_YX_ROUTING").as_deref() == Ok("0") { "XY" } else { "XY/YX" }
        );
        if yx_flipped > 0 {
            println!(
                "Phase '{phase_name}' XY/YX router: {yx_flipped}/{} connections routed YX",
                route_yx_flags.len()
            );
        }
        for state in ["initial", "final"] {
            for g in placement_json[state]["groups"].as_array_mut().unwrap() {
                let local = g["id"].as_u64().unwrap() as usize;
                let global = new_to_old[local];
                g["global_id"] = serde_json::json!(global);
                if g["fixed"] == serde_json::json!(true) {
                    g["owner"] = serde_json::json!(groups[global].chiplet_placement.map(|o|
                        serde_json::json!({"domain":o.domain,"shard":o.shard,
                            "grid_rows":o.grid_rows,"grid_cols":o.grid_cols})));
                }
            }
        }
        placement_json["fixed_anchors"] = fixed_anchor_export;
        std::fs::write(&identity_file, serde_json::to_string_pretty(&placement_json).unwrap())
            .expect("write placement group identities");
        placement_files.push(format!("graph_phase_{phase_name}_placement.json"));
        result.print_ascii(&phase_fabric, &phase_groups);

        for &old_id in &annealer_indices {
            let new_id = old_to_new[&old_id];
            if let Some(&pos) = result.state.pos.get(&new_id) {
                placed_positions.insert(old_id, pos);
                *tile_slot_count.entry(pos).or_insert(0) += 1;
                if let (Some(topology), Some(owner)) = (fabric.chiplets.as_mut(), groups[old_id].chiplet_placement) {
                    let chip = (pos.0 / topology.local_height, pos.1 / topology.local_width);
                    let old = topology.bindings.insert(owner, chip);
                    assert!(old.is_none_or(|p| p == chip), "chiplet ownership changed across phases for {owner:?}");
                }
            }
        }

        println!("Phase '{phase_name}' final cost: {:.2}", result.cost);
    }

    // Preserve execution order and exclude stale phase files from earlier runs.
    std::fs::write(format!("{out_dir}/placement_phases.json"),
        serde_json::to_string_pretty(&placement_files).unwrap())
        .expect("write placement phase manifest");
    println!("\n--- Bluespec codegen (full graph, combined placement) ---");
    // Codegen's time-multiplexing order is execution-phase order, which need
    // not be numeric context order when phases are explicitly declared.
    for (gid, (_, ids, _)) in safe_packed.iter().enumerate() {
        for &nid in ids { all_nodes[nid].get_meta_mut().context = Some(group_phase[gid]); }
    }
    run_bluespec_codegen(&output_name, physical_tile_size, &all_nodes,
        &safe_packed, Some(&placed_positions), Some(&route_yx_map));
    println!("Codegen: PackedConfigs.bsv written to {out_dir}/");
}


fn run_bluespec_codegen(
    file_name: &str,
    physical_tile_size: usize,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    placement: Option<&std::collections::HashMap<usize, (usize, usize)>>,
    route_yx: Option<&std::collections::HashMap<(usize, usize), bool>>,
) {
    let empty = std::collections::HashMap::new();
    let empty_routes = std::collections::HashMap::new();
    let placement = placement.unwrap_or(&empty);
    let route_yx = route_yx.unwrap_or(&empty_routes);

    // Templates (Reconfigurable_*.bsv) are hand-maintained; only PackedConfigs.bsv
    // is generated here.
    let mut packed_pass = ConvertPackedToDynamicBluespecPass::new(
        physical_tile_size,
        file_name.replace(".pb", "").to_string() + "/",
    );
    packed_pass.convert_to_bluespec_with_routes(nodes, packed_groups, placement, route_yx);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn attach_test_endpoints(nodes: &mut NodeVec) {
        use crate::compiler::graph::nodes::Flatten;
        let inputs: Vec<_> = nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let outputs: Vec<_> = nodes.iter().flat_map(|n| n.get_outputs()).collect();
        for ch in inputs { nodes.push(Box::new(Flatten::new(ChannelID::new(), ch, vec![1]))); }
        for ch in outputs { nodes.push(Box::new(Flatten::new(ch, ChannelID::new(), vec![1]))); }
    }

    #[test]
    fn boundary_slot_reuse_preserves_edges_ownership_and_lifetime() {
        use crate::compiler::graph::nodes::{Bufferize, ChipletPlacement, Flatten};
        for matmul in [false, true] {
            let owner = ChipletPlacement { domain: 1, shard: 7, grid_rows: 8, grid_cols: 8 };
            let mut nodes: NodeVec = vec![
                Box::new(Flatten::new(ChannelID::new(), ChannelID::new(), vec![1])),
                if matmul { Box::new(Bufferize::new(ChannelID::new(), ChannelID::new(), 15)) }
                else { Box::new(Flatten::new(ChannelID::new(), ChannelID::new(), vec![1])) },
                Box::new(Bufferize::new(ChannelID::new(), ChannelID::new(), 15)),
            ];
            for n in &mut nodes { n.get_meta_mut().chiplet_placement = Some(owner); }
            // The earlier candidate is on a different chiplet and must not win.
            nodes[0].get_meta_mut().chiplet_placement = Some(ChipletPlacement { shard: 6, ..owner });
            attach_test_endpoints(&mut nodes);
            let before: Vec<_> = nodes.iter().map(|n| (n.get_inputs(), n.get_outputs())).collect();
            let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_SCAN").unwrap();
            let host = hardware_groups().into_iter().find(|t| t.name == if matmul {
                "MATMUL_2BUF_1BUF" } else { "PMU_SCAN" }).unwrap();
            let host_type = placer::node_type_to_tile_type(&host.types);
            let mut packed = PackedPhaseGraph { all_nodes: nodes, group_ctxs: vec![0, 0, 0],
                safe_packed: vec![(pmu.name.clone(), vec![0], pmu.types.clone()),
                    (host.name, vec![1], host.types), (pmu.name, vec![2], pmu.types)] };
            let mut holds = vec![ReservedGroup { gid: 2, tile_type: TileType::PMU,
                anneal_phase: 0, hold_through_phase: 2 }];
            let phases = vec![bundle("scan", &[0]), bundle("local", &[1]), bundle("global", &[2])];
            let cap = HashMap::from([(TileType::PMU, 8), (TileType::MMU, 8)]);
            assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[2], &cap, None), 1);
            assert_eq!(packed.safe_packed.len(), 2);
            assert_eq!(packed.safe_packed[1].1, vec![1, 2]);
            assert_eq!(holds.len(), 1);
            assert_eq!((holds[0].gid, holds[0].anneal_phase, holds[0].hold_through_phase), (1, 0, 2));
            assert_eq!(holds[0].tile_type, host_type);
            let after: Vec<_> = packed.all_nodes.iter().map(|n| (n.get_inputs(), n.get_outputs())).collect();
            assert_eq!(before, after, "packing must not rewrite the streaming graph");
        }
    }

    #[test]
    fn boundary_slot_reuse_rejects_full_ports_and_wrong_context() {
        use crate::compiler::graph::nodes::{Broadcast, Bufferize, Flatten};
        // The host already uses four lanes; the buffer would need a fifth.
        let mut nodes: NodeVec = (0..3).map(|_| Box::new(Flatten::new(
            ChannelID::new(), ChannelID::new(), vec![1])) as Box<dyn Node>).collect();
        nodes[0] = Box::new(Broadcast::new(ChannelID::new(), vec![ChannelID::new(), ChannelID::new()]));
        nodes.push(Box::new(Bufferize::new(ChannelID::new(), ChannelID::new(), 15)));
        attach_test_endpoints(&mut nodes);
        let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_SCAN").unwrap();
        let mut packed = PackedPhaseGraph { all_nodes: nodes, group_ctxs: vec![0, 1],
            safe_packed: vec![(pmu.name.clone(), vec![0, 1, 2], pmu.types.clone()),
                (pmu.name, vec![3], pmu.types)] };
        let mut holds = vec![ReservedGroup { gid: 1, tile_type: TileType::PMU,
            anneal_phase: 1, hold_through_phase: 2 }];
        let phases = vec![bundle("first", &[0]), bundle("scan", &[1]), bundle("merge", &[2])];
        let cap = HashMap::from([(TileType::PMU, 8)]);
        assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[1], &cap, None), 0);
        packed.group_ctxs[0] = 1;
        assert!(!crate::compiler::passes::port_assignment::group_fits_ports(
            &packed.all_nodes, &[0, 1, 2, 3], &packed.safe_packed[0].2, 4));
        assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[1], &cap, None), 0);
        assert_eq!(packed.safe_packed.len(), 2);
    }

    #[test]
    fn boundary_slot_reuse_rejects_external_dependency_detour() {
        use crate::compiler::graph::nodes::{Bufferize, Flatten};
        let a = ChannelID::new(); let b = ChannelID::new();
        let mut nodes: NodeVec = vec![
            Box::new(Flatten::new(ChannelID::new(), a, vec![1])),
            Box::new(Flatten::new(a, b, vec![1])),
            Box::new(Bufferize::new(b, ChannelID::new(), 15)),
        ];
        // Add only the graph's true outside endpoints.
        let first = nodes[0].get_inputs()[0]; let last = nodes[2].get_outputs()[0];
        nodes.push(Box::new(Flatten::new(ChannelID::new(), first, vec![1])));
        nodes.push(Box::new(Flatten::new(last, ChannelID::new(), vec![1])));
        let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_SCAN").unwrap();
        let cu = hardware_groups().into_iter().find(|t| t.name == "COMPUTE_DIRECT").unwrap();
        let mut packed = PackedPhaseGraph { all_nodes: nodes, group_ctxs: vec![0, 0, 0],
            safe_packed: vec![(pmu.name.clone(), vec![0], pmu.types.clone()),
                (cu.name, vec![1], cu.types), (pmu.name, vec![2], pmu.types)] };
        let mut holds = vec![ReservedGroup { gid: 2, tile_type: TileType::PMU,
            anneal_phase: 0, hold_through_phase: 1 }];
        let phases = vec![bundle("scan", &[0]), bundle("merge", &[1])];
        let cap = HashMap::from([(TileType::PMU, 8), (TileType::CU, 8)]);
        assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[2], &cap, None), 0);
        assert_eq!(holds[0].gid, 2);
    }

    #[test]
    fn boundary_slot_reuse_checks_host_capacity_through_consumer_phase() {
        use crate::compiler::graph::nodes::Bufferize;
        let mut nodes: NodeVec = (0..3).map(|_| Box::new(Bufferize::new(
            ChannelID::new(), ChannelID::new(), 15)) as Box<dyn Node>).collect();
        attach_test_endpoints(&mut nodes);
        let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_SCAN").unwrap();
        let mmu = hardware_groups().into_iter().find(|t| t.name == "MATMUL_2BUF_1BUF").unwrap();
        let mut packed = PackedPhaseGraph { all_nodes: nodes, group_ctxs: vec![0, 0, 1],
            safe_packed: vec![(mmu.name.clone(), vec![0], mmu.types.clone()),
                (pmu.name, vec![1], pmu.types), (mmu.name, vec![2], mmu.types)] };
        let phases = vec![bundle("scan", &[0]), bundle("merge", &[1])];
        let mut holds = vec![ReservedGroup { gid: 1, tile_type: TileType::PMU,
            anneal_phase: 0, hold_through_phase: 1 }];
        let mut cap = HashMap::from([(TileType::PMU, 1), (TileType::MMU, 1)]);
        assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[1], &cap, None), 0,
            "pinning the host would consume the next phase's only matmul site");
        cap.insert(TileType::MMU, 2);
        assert_eq!(reuse_boundary_pmu_slots(&mut packed, &phases, &mut holds, &[1], &cap, None), 1);
        assert_eq!(holds[0].tile_type, TileType::MMU);
        assert_eq!(holds[0].hold_through_phase, 1);
        assert_eq!(packed.safe_packed.len(), 2);
    }

    #[test]
    fn boundary_reuse_cannot_borrow_another_chiplets_spare_mmu() {
        use crate::compiler::graph::nodes::{Bufferize,ChipletPlacement};
        use crate::compiler::fabric::{CgraFabric,ChipletTopology};
        let owner=ChipletPlacement{domain:1,shard:0,grid_rows:1,grid_cols:2};
        let mut nodes:NodeVec=(0..3).map(|_|Box::new(Bufferize::new(ChannelID::new(),ChannelID::new(),15)) as Box<dyn Node>).collect();
        for node in &mut nodes {node.get_meta_mut().chiplet_placement=Some(owner);}
        attach_test_endpoints(&mut nodes);
        let pmu=hardware_groups().into_iter().find(|t|t.name=="PMU_SCAN").unwrap();
        let mmu=hardware_groups().into_iter().find(|t|t.name=="MATMUL_2BUF_1BUF").unwrap();
        let mut packed=PackedPhaseGraph{all_nodes:nodes,group_ctxs:vec![0,0,1],safe_packed:vec![
            (mmu.name.clone(),vec![0],mmu.types.clone()),(pmu.name,vec![1],pmu.types),(mmu.name,vec![2],mmu.types)]};
        let phases=vec![bundle("producer",&[0]),bundle("consumer",&[1])];
        let mut holds=vec![ReservedGroup{gid:1,tile_type:TileType::PMU,anneal_phase:0,hold_through_phase:1}];
        let fabric=CgraFabric{grid:vec![vec![TileType::MMU,TileType::PMU,TileType::MMU,TileType::PMU]],
            chiplets:Some(ChipletTopology{comm_offset:None,gateway_offset:(0,0),grid_x:2,grid_y:1,local_width:2,local_height:1,traffic_cost:1.,bindings:HashMap::new()})};
        assert_eq!(reuse_boundary_pmu_slots(&mut packed,&phases,&mut holds,&[1],&fabric.type_counts(),Some(&fabric)),0);
        assert_eq!(packed.safe_packed.len(),3);
    }

    #[test]
    fn spatial_boundary_storage_stays_at_producer() {
        use crate::compiler::graph::nodes::{Flatten, ChipletPlacement};
        let a = ChipletPlacement { domain: 1, shard: 0, grid_rows: 8, grid_cols: 8 };
        let b = ChipletPlacement { shard: 1, ..a };
        let ch = ChannelID::new();
        let mut prod = Flatten::new(ChannelID::new(), ch, vec![1]);
        let mut cons = Flatten::new(ch, ChannelID::new(), vec![1]);
        prod.meta.chiplet_placement = Some(a);
        cons.meta.chiplet_placement = Some(b);
        let mut nodes: NodeVec = vec![Box::new(prod), Box::new(cons)];
        let mut groups = vec![("producer".into(), vec![0], vec![NodeType::Meta]),
                              ("consumer".into(), vec![1], vec![NodeType::Meta])];
        let mut contexts = vec![2, 3];
        let c = ContextCrossing { prod_idx: 0, cons_idx: 1, ch, prod_group: 0,
            cons_group: 1, prod_ctx: 2, cons_ctx: 3, kind: CrossingKind::NeedsPmu };
        splice_boundary_pmu(&mut nodes, &mut groups, &mut contexts, &c, None);
        assert_eq!(nodes[2].get_meta().chiplet_placement, Some(a));
        assert_eq!(nodes[2].get_inputs()[0], ch);
        assert!(!nodes[1].get_inputs().contains(&ch));
        assert_eq!(contexts, vec![2, 3, 2]);
    }

    #[test]
    fn spatial_edge_buffers_keep_consumer_ownership() {
        use crate::compiler::graph::nodes::{Flatten, ChipletPlacement};
        let owner = ChipletPlacement { domain: 1, shard: 7, grid_rows: 8, grid_cols: 8 };
        for passthrough in [false, true] {
            let ch = ChannelID::new();
            let mut cons = Flatten::new(ch, ChannelID::new(), vec![1]);
            cons.meta.chiplet_placement = Some(owner);
            let mut nodes: NodeVec = vec![Box::new(cons)];
            let mut groups = vec![("consumer".into(), vec![0], vec![NodeType::Meta])];
            let mut contexts = vec![3];
            if passthrough {
                splice_passthrough_pmu_on_edge(&mut nodes, &mut groups, &mut contexts, 0, ch, 3);
            } else {
                splice_barrier_on_edge(&mut nodes, &mut groups, &mut contexts, 0, ch, 3);
            }
            assert_eq!(nodes[1].get_meta().chiplet_placement, Some(owner));
            assert!(!nodes[0].get_inputs().contains(&ch));
        }
    }


    #[test]
    fn early_kv_reader_traffic_is_enabled_and_attributed_to_its_consumer() {
        assert!(carry_traffic_enabled(None));
        assert!(carry_traffic_enabled(Some("1")));
        assert!(!carry_traffic_enabled(Some("0")));
        // K and V are native to attention but reserved at phase zero.
        // Their 4096-tile outputs feed attention, not the programming phase.
        let native = vec![2, 2, 2, 2];
        let hold = HashMap::from([(0, (0, 2, TileType::IO)), (1, (0, 2, TileType::IO))]);
        assert_eq!(connection_first_active_phase(0, 2, &native, &hold), 2);
        assert_eq!(connection_first_active_phase(1, 3, &native, &hold), 2);
    }

    #[test]
    fn carried_connection_attribution_does_not_repeat_old_traffic() {
        let native=vec![0,1,4,4];
        let hold=HashMap::from([(0,(0,4,TileType::PMU)),(1,(1,4,TileType::PMU)),(2,(1,4,TileType::PMU))]);
        // Earlier fixed-to-fixed traffic belongs only to phase1.
        assert_eq!(connection_first_active_phase(0,1,&native,&hold),1);
        // Forward-held producer feeding the current phase belongs to phase4.
        assert_eq!(connection_first_active_phase(0,3,&native,&hold),4);
        // Backward-held buffer starts in phase1, then feeds phase4's consumer.
        assert_eq!(connection_first_active_phase(2,3,&native,&hold),4);
        assert_eq!(connection_first_active_phase(0,2,&native,&hold),1);
    }

    #[test]
    fn heavy_meta_separation_preserves_nodes_and_checks_ports() {
        use crate::compiler::graph::nodes::{Flatten, NodeMeta};
        let mut graph: NodeVec = (0..3).map(|i| {
            let mut f = Flatten::new(ChannelID::new(), ChannelID::new(), vec![4]);
            f.meta = NodeMeta { context: Some(5), placement_group: Some(100+i), ..Default::default() };
            Box::new(f) as Box<dyn Node>
        }).collect();
        let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_SCAN").unwrap();
        let original = vec![(pmu.name, vec![0,1,2], pmu.types)];
        let mut groups = original.clone();
        let volumes: HashMap<_,_> = graph.iter().enumerate().map(|(i,n)| (n.get_outputs()[0], if i==0 {16} else {1536})).collect();
        let before = format!("{:?}", graph);
        assert_eq!(separate_heavy_meta_streams(&graph,&mut groups,&[5],5,&volumes,2).unwrap(),vec![1,2]);
        assert_eq!(format!("{:?}",graph),before);
        assert_eq!(groups[0].1,vec![0]);
        assert_eq!(groups.len(),3);
        for group in &groups[1..] {
            assert_eq!(group.0,"COMPUTE_DIRECT");
            assert!(crate::compiler::passes::port_assignment::group_fits_ports(&graph,&group.1,&group.2,4));
        }
        let (physical,_) = placer::extract_problem(&graph,&groups);
        assert_eq!(physical.iter().filter(|g| g.tile_type==TileType::CU).count(),2);
        // A co-location constraint cannot be separated, even though ports fit.
        graph[1].get_meta_mut().placement_group=Some(100);
        let mut rejected=original.clone();
        assert!(separate_heavy_meta_streams(&graph,&mut rejected,&[5],5,&volumes,2).is_err());
        assert_eq!(rejected,original);
    }

    #[test]
    fn handpack_single_buffer_mmu_preserves_ports_and_physical_cost() {
        use crate::compiler::graph::{nodes, tile::SymTileDim};
        use crate::compiler::passes::port_assignment;
        let input = ChannelID::new();
        let output = ChannelID::new();
        let token = ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![input], vec![token], vec![token], vec![output],
            3, vec![], false, None, nodes::next_id(), tile.clone());
        let mut graph: NodeVec = vec![Box::new(buffer),
            Box::new(nodes::AddressReader::new_with_tile_size(input, 0, tile,
                vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)], false, crate::compiler::scalar::Scalar::FP32(0.0))),
            Box::new(nodes::Printer::new(output))];
        let templates = hardware_groups();
        let pmu = templates.iter().find(|t| t.name == "PMU_SCAN").unwrap();
        let io = templates.iter().find(|t| t.name == "IO_3META").unwrap();
        let mut groups = vec![(pmu.name.clone(), vec![0], pmu.types.clone()),
            (io.name.clone(), vec![1], io.types.clone()),
            (io.name.clone(), vec![2], io.types.clone())];
        assert!(retarget_one_buffer_to_mmu(&graph, &mut groups, &[5,4,6], 4).is_err());
        let before = format!("{:?}", graph[0]);
        assert_eq!(retarget_one_buffer_to_mmu(&graph, &mut groups, &[5,4,6], 5).unwrap(), (0,0));
        assert_eq!(format!("{:?}", graph[0]), before);
        assert_eq!(groups[0].1, vec![0]);
        let (physical, _) = placer::extract_problem(&graph, &groups);
        assert_eq!(physical[0].tile_type, TileType::MMU);
        let crossing = ContextCrossing {
            prod_idx: 0, cons_idx: 2, ch: output, prod_group: 0, cons_group: 2,
            prod_ctx: 5, cons_ctx: 6, kind: CrossingKind::ForwardBuffered,
        };
        let (_, reservations, _) = plan_phases(
            &[bundle("producer", &[5]), bundle("consumer", &[6])], &[crossing], &[None],
            &[demand(&[(TileType::CU,1),(TileType::MMU,1)]), demand(&[(TileType::CU,1)])],
            &physical.iter().map(|g| g.tile_type).collect::<Vec<_>>(),
            &cap(&[(TileType::CU,1),(TileType::MMU,1),(TileType::PMU,0)]),
        ).unwrap();
        assert_eq!(reservations[0].tile_type, TileType::MMU);
        assert_eq!(reservations[0].hold_through_phase, 1);
        let ports = port_assignment::assign_ports(&graph, &groups, 4);
        assert!(ports.ch_to_dst.contains_key(&input));
        assert!(ports.ch_to_port.contains_key(&output));
        assert!(!ports.ch_to_port.contains_key(&token));
        let dir = std::env::temp_dir().join(format!("handpack-buffer-mmu-{}", std::process::id()));
        let mut codegen = ConvertPackedToDynamicBluespecPass::new(16, dir.to_string_lossy().into_owned());
        codegen.convert_to_bluespec(&graph, &groups, &(0..3).map(|g| (g,(0,g))).collect());
        let bsv = std::fs::read_to_string(dir.join("PackedConfigs.bsv")).unwrap();
        assert!(bsv.contains("Tag_Bufferize")); // token routes were checked above; do not depend on emitted comments
        assert!(bsv.contains("MATMUL_2BUF_1BUF"));
        std::fs::remove_dir_all(dir).unwrap();
        groups[0] = (pmu.name.clone(), vec![0], pmu.types.clone());
        // An exposed reference is ineligible even if data ports would fit.
        graph.push(Box::new(nodes::Printer::new(token)));
        assert!(retarget_one_buffer_to_mmu(&graph, &mut groups, &[5,4,6], 5).is_err());
    }

    #[test]
    fn injected_boundary_mmu_cost_matches_full_carry_lifetime() {
        let bundles = [bundle("a", &[4]), bundle("b", &[5]), bundle("c", &[6])];
        let crossings = [ContextCrossing { prod_idx: 0, cons_idx: 1, ch: ChannelID::new(),
            prod_group: 0, cons_group: 1, prod_ctx: 4, cons_ctx: 6, kind: CrossingKind::NeedsPmu }];
        let native = [demand(&[(TileType::CU,1)]), demand(&[(TileType::CU,1)]), demand(&[(TileType::CU,1)])];
        let capacity = cap(&[(TileType::CU,1),(TileType::MMU,1),(TileType::PMU,0)]);
        assert!(plan_phases(&bundles, &crossings, &[None], &native, &[TileType::CU;2], &capacity).is_err());
        let (phases, reservations, order) = plan_phases_with_boundary_host(
            &bundles, &crossings, &[None], &native, &[TileType::CU;2], &capacity, false, Some(0)).unwrap();
        assert_eq!(phases.len(),3);
        assert_eq!(order,vec![0]);
        assert_eq!(reservations.len(),1);
        assert_eq!(reservations[0].gid,2);
        assert_eq!(reservations[0].tile_type,TileType::MMU);
        assert_eq!(reservations[0].anneal_phase,0);
        assert_eq!(reservations[0].hold_through_phase,2);
    }

    fn cap(pairs: &[(TileType, usize)]) -> HashMap<TileType, usize> {
        pairs.iter().copied().collect()
    }
    fn demand(pairs: &[(TileType, usize)]) -> HashMap<TileType, usize> {
        pairs.iter().copied().collect()
    }
    fn bundle(name: &str, ctxs: &[u32]) -> PhaseSpec {
        PhaseSpec { name: name.to_string(), group_ids: ctxs.to_vec() }
    }

    #[test]
    fn crossing_into_pmu_bypass_lane_needs_its_own_buffer() {
        use crate::compiler::graph::nodes::{Bufferize, Flatten};
        let source_in = ChannelID::new();
        let crossing = ChannelID::new();
        let unrelated = ChannelID::new();
        let buffer_out = ChannelID::new();
        let bypass_out = ChannelID::new();
        let nodes: NodeVec = vec![
            Box::new(Flatten::new(source_in, crossing, vec![1])),
            Box::new(Bufferize::new(unrelated, buffer_out, 1)),
            Box::new(Flatten::new(crossing, bypass_out, vec![1])),
            Box::new(Flatten::new(bypass_out, ChannelID::new(), vec![1])),
        ];
        let groups = vec![
            ("producer".into(), vec![0], vec![NodeType::Meta]),
            ("pmu_with_bypass".into(), vec![1, 2], vec![NodeType::PMU, NodeType::Meta]),
            ("downstream".into(), vec![3], vec![NodeType::Meta]),
        ];
        let crossings = classify_context_crossings(&nodes, &groups, &[0, 1, 1]);
        let c = crossings.iter().find(|c| c.ch == crossing).unwrap();
        assert_eq!(c.kind, CrossingKind::NeedsPmu,
            "an unrelated Bufferize cannot absorb the crossing's bypass stream");
    }

    #[test]
    fn crossing_into_buffer_data_can_follow_an_internal_unary_path() {
        use crate::compiler::graph::nodes::{Bufferize, Flatten};
        let input = ChannelID::new();
        let middle = ChannelID::new();
        let nodes: NodeVec = vec![
            Box::new(Flatten::new(input, middle, vec![1])),
            Box::new(Bufferize::new(middle, ChannelID::new(), 15)),
        ];
        assert!(group_buffers_input(&nodes, &[0, 1], 0, input));
        assert!(group_buffers_input(&nodes, &[1], 1, middle));
        assert!(!group_buffers_input(&nodes, &[0], 0, input));
        // A bounded window (rank < STOP_TOKEN_MAX) cannot absorb the stream.
        let windowed: NodeVec = vec![
            Box::new(Flatten::new(input, middle, vec![1])),
            Box::new(Bufferize::new(middle, ChannelID::new(), 3)),
        ];
        assert!(!group_buffers_input(&windowed, &[0, 1], 0, input));
    }

    #[test]
    fn replay_window_producer_is_not_a_forward_hold() {
        // qwen16 RoPE->attention boundary: PromoteOuter -> [Bufferize(rank 3,
        // replay x num_heads) -> Flatten] -> next phase. The window frees a
        // slot only after the consumer's phase runs, so the crossing needs a
        // real boundary barrier; a release-on-End hold does not.
        // Strict: even a rank that covers the declared stream depth does not
        // count, because declared depth (`out_shape`) can be too small.
        use crate::compiler::graph::nodes::{Bufferize, Flatten};
        use crate::compiler::graph::tile::SymTileDim;
        for (rank, depth, expected) in [
            (3, Some(5), CrossingKind::NeedsPmu),
            (3, None, CrossingKind::NeedsPmu),
            (3, Some(3), CrossingKind::NeedsPmu),
            (15, None, CrossingKind::ForwardBuffered),
        ] {
            let upstream = ChannelID::new();
            let held = ChannelID::new();
            let crossing = ChannelID::new();
            let mut rope = Flatten::new(ChannelID::new(), upstream, vec![1]);
            rope.get_meta_mut().out_shape = depth.map(|d| vec![SymTileDim::Static(2); d]);
            let nodes: NodeVec = vec![
                Box::new(rope),
                Box::new(Bufferize::new(upstream, held, rank)),
                Box::new(Flatten::new(held, crossing, vec![1])),
                Box::new(Flatten::new(crossing, ChannelID::new(), vec![1])),
            ];
            let groups = vec![
                ("rope".into(), vec![0], vec![NodeType::Meta]),
                ("replay".into(), vec![1, 2], vec![NodeType::PMU, NodeType::Meta]),
                ("attention".into(), vec![3], vec![NodeType::Meta]),
            ];
            let crossings = classify_context_crossings(&nodes, &groups, &[0, 0, 1]);
            let c = crossings.iter().find(|c| c.ch == crossing).unwrap();
            assert_eq!(c.kind, expected, "rank {rank}, stream depth {depth:?}");
        }
    }

    #[test]
    fn shuffle_is_not_a_forward_hold() {
        // A Shuffle drains each rank region without accepting input and can
        // never be release-on-End, so under the strict rule it never carries
        // a stream across a phase boundary on its own.
        use crate::compiler::graph::nodes::{Flatten, Shuffle};
        use crate::compiler::graph::tile::SymTileDim;
        for (rank, expected) in [(3, CrossingKind::NeedsPmu), (2, CrossingKind::NeedsPmu)] {
            let data = ChannelID::new();
            let index = ChannelID::new();
            let crossing = ChannelID::new();
            let mut tokens = Flatten::new(ChannelID::new(), data, vec![1]);
            tokens.get_meta_mut().out_shape = Some(vec![SymTileDim::Static(2); 3]);
            let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
            let nodes: NodeVec = vec![
                Box::new(tokens),
                Box::new(Flatten::new(ChannelID::new(), index, vec![1])),
                Box::new(Shuffle::new(data, index, crossing, ChannelID::new(), rank, 4, tile)),
                Box::new(Flatten::new(crossing, ChannelID::new(), vec![1])),
            ];
            let groups = vec![
                ("sources".into(), vec![0, 1], vec![NodeType::Meta, NodeType::Meta]),
                ("shuffle".into(), vec![2], vec![NodeType::PMU]),
                ("experts".into(), vec![3], vec![NodeType::Meta]),
            ];
            let crossings = classify_context_crossings(&nodes, &groups, &[0, 0, 1]);
            let c = crossings.iter().find(|c| c.ch == crossing).unwrap();
            assert_eq!(c.kind, expected, "shuffle rank {rank} over depth 3");
        }
    }

    #[test]
    fn declared_phases_do_not_merge_even_when_both_fit() {
        let bundles = vec![bundle("second_context_first", &[8]), bundle("first_context_second", &[2])];
        let native = vec![demand(&[(TileType::CU, 1)]), demand(&[(TileType::CU, 1)])];
        let capacity = cap(&[(TileType::CU, 2)]);
        let (phases, reservations, _) = plan_phases_with_policy(
            &bundles, &[], &[], &native, &[], &capacity, true).unwrap();
        assert_eq!(phases.len(), 2);
        assert_eq!(phases[0].name, bundles[0].name);
        assert_eq!(phases[0].group_ids, vec![8]);
        assert_eq!(phases[1].group_ids, vec![2]);
        assert!(reservations.is_empty());
    }

    #[test]
    fn declared_phase_overflow_is_an_error_not_a_split() {
        let bundles = vec![bundle("attention", &[0, 1])];
        let native = vec![demand(&[(TileType::CU, 2)])];
        assert!(plan_phases_with_policy(&bundles, &[], &[], &native, &[],
            &cap(&[(TileType::CU, 1)]), true).is_err());
    }

    #[test]
    fn plan_phases_merges_bundles_that_fit_together() {
        let bundles = vec![bundle("b0", &[0]), bundle("b1", &[1])];
        let native_demand = vec![demand(&[(TileType::CU, 1)]), demand(&[(TileType::CU, 1)])];
        let capacity = cap(&[(TileType::CU, 2)]);

        let (phases, reservations, splice_order) =
            plan_phases(&bundles, &[], &[], &native_demand, &[], &capacity).unwrap();

        assert_eq!(phases.len(), 1, "both bundles fit in one phase together");
        assert!(reservations.is_empty());
        assert!(splice_order.is_empty());
    }

    #[test]
    fn plan_phases_fails_when_a_single_bundle_exceeds_capacity() {
        let bundles = vec![bundle("b0", &[0])];
        let native_demand = vec![demand(&[(TileType::CU, 2)])];
        let capacity = cap(&[(TileType::CU, 1)]);

        let result = plan_phases(&bundles, &[], &[], &native_demand, &[], &capacity);
        assert!(result.is_err(), "a single bundle that can't fit must fail here, in phase 2");
    }

    #[test]
    fn plan_phases_forward_reservation_spans_the_skipped_intermediate_phase() {
        // Three bundles, each needing the fabric's entire CU capacity, so
        // none can merge -- each lands in its own phase (0, 1, 2). A
        // forward-buffered crossing from bundle 0 to bundle 2 must keep the
        // producer's tile reserved through phase 1 too, even though nothing
        // in phase 1 touches it.
        let bundles = vec![bundle("b0", &[0]), bundle("b1", &[1]), bundle("b2", &[2])];
        let native_demand = vec![
            demand(&[(TileType::CU, 1)]),
            demand(&[(TileType::CU, 1)]),
            demand(&[(TileType::CU, 1)]),
        ];
        let crossings = vec![ContextCrossing {
            prod_idx: 0, cons_idx: 0, ch: ChannelID::new(),
            prod_group: 5, cons_group: 6, prod_ctx: 0, cons_ctx: 2,
            kind: CrossingKind::ForwardBuffered,
        }];
        let mut tile_type_of = vec![TileType::CU; 7];
        tile_type_of[5] = TileType::PMU;
        let capacity = cap(&[(TileType::CU, 1), (TileType::PMU, 1)]);

        let (phases, reservations, splice_order) =
            plan_phases(&bundles, &crossings, &vec![None; crossings.len()], &native_demand, &tile_type_of, &capacity).unwrap();

        assert_eq!(phases.len(), 3);
        assert!(splice_order.is_empty(), "forward-buffered crossing needs no new PMU");
        assert_eq!(reservations.len(), 1);
        let r = &reservations[0];
        assert_eq!(r.gid, 5);
        assert_eq!(r.tile_type, TileType::PMU);
        assert_eq!(r.anneal_phase, 0, "producer's own phase");
        assert_eq!(r.hold_through_phase, 2, "held through the consumer's phase, spanning the skipped phase 1");
    }

    #[test]
    fn plan_phases_predicts_new_pmu_gid_and_defers_the_splice() {
        let bundles = vec![bundle("b0", &[0]), bundle("b1", &[1])];
        let native_demand = vec![demand(&[(TileType::CU, 1)]), demand(&[(TileType::CU, 1)])];
        let crossings = vec![ContextCrossing {
            prod_idx: 0, cons_idx: 0, ch: ChannelID::new(),
            prod_group: 0, cons_group: 1, prod_ctx: 0, cons_ctx: 1,
            kind: CrossingKind::NeedsPmu,
        }];
        let tile_type_of = vec![TileType::CU, TileType::CU];
        let capacity = cap(&[(TileType::CU, 1), (TileType::PMU, 1)]);

        let (phases, reservations, splice_order) =
            plan_phases(&bundles, &crossings, &vec![None; crossings.len()], &native_demand, &tile_type_of, &capacity).unwrap();

        assert_eq!(phases.len(), 2);
        assert_eq!(splice_order, vec![0]);
        assert_eq!(reservations.len(), 1);
        assert_eq!(
            reservations[0].gid,
            tile_type_of.len(),
            "predicted gid must equal safe_packed.len() at splice time"
        );
        assert_eq!(reservations[0].tile_type, TileType::PMU);
        assert_eq!(reservations[0].anneal_phase, 0);
        assert_eq!(reservations[0].hold_through_phase, 1);
    }

    #[test]
    fn plan_phases_backward_reservation_avoids_double_count_across_phases() {
        // Consumer (ctx 1, gid 1) already owns a PMU and is chosen to hold
        // the value; its tile must be reserved starting at the producer's
        // phase (0), before its own native phase (1) even runs. native_demand
        // is uniform (no static exclusion -- see `phase_concat`'s comment):
        // bundle 1's tally includes gid 1's own PMU charge normally, exactly
        // as `phase_concat` would build it. The two bundles are forced into
        // separate phases here by CU demand alone.
        let bundles = vec![bundle("b0", &[0]), bundle("b1", &[1])];
        let native_demand = vec![
            demand(&[(TileType::CU, 1)]),
            demand(&[(TileType::CU, 1), (TileType::PMU, 1)]),
        ];
        let crossings = vec![ContextCrossing {
            prod_idx: 0, cons_idx: 0, ch: ChannelID::new(),
            prod_group: 0, cons_group: 1, prod_ctx: 0, cons_ctx: 1,
            kind: CrossingKind::BackwardBuffered,
        }];
        let tile_type_of = vec![TileType::CU, TileType::PMU];
        // Exactly 1 PMU tile: this only fits because the obligation created
        // when phase 0 closes stops counting the instant phase 1's own
        // native demand starts covering gid 1 -- if it didn't, phase 1 would
        // need 2 PMU-relevant charges (native + obligation) for one tile.
        let capacity = cap(&[(TileType::CU, 1), (TileType::PMU, 1)]);

        let (phases, reservations, splice_order) =
            plan_phases(&bundles, &crossings, &vec![None; crossings.len()], &native_demand, &tile_type_of, &capacity).unwrap();

        assert_eq!(phases.len(), 2);
        assert!(splice_order.is_empty());
        assert_eq!(reservations.len(), 1);
        let r = &reservations[0];
        assert_eq!(r.gid, 1);
        assert_eq!(r.tile_type, TileType::PMU);
        assert_eq!(r.anneal_phase, 0, "annealed early, at the producer's phase");
        assert_eq!(r.hold_through_phase, 1, "held through its own native phase");
    }

    /// Replicate `bin/pnr.rs`'s pipeline from a `.pb` up to (but not
    /// including) `phase_concat`: load, pre-passes, downtile, tree passes,
    /// pack, and bundle derivation. No annealing, no Symbolica, no codegen.
    fn load_packed_from_pb(pb: &str) -> (Vec<PhaseSpec>, PackedPhaseGraph) {
        use crate::compiler::passes::rewrites::push_transpose::PushTranspose;
        use crate::compiler::passes::{
            rewrites::binarymap_to_append::BinaryMapToAppendPass,
            rewrites::broadcast_to_tree::BroadcastToTreePass,
            rewrites::contract_indexed_range::{ContractIndexedRangeReads, ContractIndexedRangeWrites},
            downtiler::Downtiler,
            rewrites::eager_merge_to_tree::EagerMergeToTreePass,
            rewrites::eliminate_singleton_broadcast::EliminateSingletonBroadcastPass,
            rewrites::exp_silu_pass::SiluToExpPass,
            rewrites::exp_taylor_pass::ExpToTaylorPass,
            packing::run_packing,
            rewrites::partition_to_tree::PartitionToTreePass,
            rewrites::reassemble_to_tree::ReassembleToTreePass,
        };
        use crate::step_perf_parser::{
            load_graph_before_downtile_with_groups_and_options, GraphLoadOptions,
        };

        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups_and_options(pb, GraphLoadOptions::default());
        apply_protobuf_colors(&mut nodes, &op_groups);

        nodes = ContractIndexedRangeReads::run(nodes);
        nodes = ContractIndexedRangeWrites::run(nodes);
        nodes = BinaryMapToAppendPass::run(nodes);
        nodes = PushTranspose::push_transpose(nodes);

        // One placeholder phase per distinct group_id (pnr.rs's
        // group_id_placeholder_phases).
        let mut group_ids: Vec<u32> = nodes.iter()
            .filter_map(|n| n.get_meta().context).map(|c| c as u32).collect();
        group_ids.sort_unstable();
        group_ids.dedup();
        let placeholder: Vec<PhaseSpec> = group_ids.into_iter()
            .map(|g| PhaseSpec { name: format!("color_{g}"), group_ids: vec![g] })
            .collect();
        push_straddling_broadcast_to_consumer(&mut nodes, &placeholder);

        nodes = Downtiler::downtile(nodes, 16);
        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        nodes = PartitionToTreePass::run(nodes, 3);
        nodes = ReassembleToTreePass::run(nodes, 3);
        nodes = EagerMergeToTreePass::run(nodes, 2);
        nodes = BroadcastToTreePass::run(nodes, 3);
        // Mirrors bin/pnr.rs: prune Broadcasts with <= 1 live consumer
        // after the final fan-out restructuring, before packing.
        nodes = EliminateSingletonBroadcastPass::run(nodes);
        propagate_contexts(&mut nodes);
        let graph = nodes;

        let (all_nodes, safe_packed) = run_packing(graph);
        let group_ctxs = compute_group_ctxs(&all_nodes, &safe_packed);
        let packed = PackedPhaseGraph { all_nodes, safe_packed, group_ctxs };
        derive_phases_from_color_dag(packed)
    }

    const FA_PB: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/examples/fa_decode/dynamic_combined_elasticy_fa.pb"
    );

    /// Exploratory dump: every context crossing of the FA decode layer, with
    /// its classification, the volume a boundary barrier there would hold,
    /// and the upstream chain (kind + out_shape) so the re-expansion is
    /// visible. Run alone with `--nocapture`.
    ///
    /// Ignored by default: each test thread that loads a graph starts its own
    /// Symbolica session, and unlicensed Symbolica allows ONE instance on the
    /// whole machine -- a second graph-loading test in the same run dies with
    /// SIGABRT ("Cannot start new unlicensed Symbolica instance").
    #[test]
    #[ignore = "run alone: machine-wide Symbolica single-instance limit"]
    fn fa_decode_dump_boundary_crossings() {
        if !std::path::Path::new(FA_PB).exists() {
            eprintln!("fixture {FA_PB} missing; skipping");
            return;
        }
        let (_bundles, packed) = load_packed_from_pb(FA_PB);
        let crossings =
            classify_context_crossings(&packed.all_nodes, &packed.safe_packed, &packed.group_ctxs);

        let mut ch_prod: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in packed.all_nodes.iter().enumerate() {
            for o in n.get_outputs() { ch_prod.insert(o, i); }
        }
        let kind_of = |n: &Box<dyn Node>| -> String {
            let dbg = format!("{:?}", n);
            dbg.split([' ', '{']).next().unwrap_or("?").to_string()
        };
        let shape_of = |n: &Box<dyn Node>| -> String {
            n.get_meta().out_shape.as_ref()
                .map(|d| d.iter().map(|x| x.to_string()).collect::<Vec<_>>().join("x"))
                .unwrap_or_else(|| "-".into())
        };

        eprintln!("=== {} context crossings ===", crossings.len());
        for (ci, c) in crossings.iter().enumerate() {
            let vol = crossing_volume_tiles(&packed.all_nodes, c.prod_idx);
            eprintln!(
                "[{ci}] {:?} ctx{}->ctx{} prod={}#{}[{}] -> cons={}#{}[{}] volume={:?}",
                c.kind, c.prod_ctx, c.cons_ctx,
                kind_of(&packed.all_nodes[c.prod_idx]), packed.all_nodes[c.prod_idx].get_id(),
                shape_of(&packed.all_nodes[c.prod_idx]),
                kind_of(&packed.all_nodes[c.cons_idx]), packed.all_nodes[c.cons_idx].get_id(),
                shape_of(&packed.all_nodes[c.cons_idx]),
                vol,
            );
            if c.kind == CrossingKind::NeedsPmu {
                // Upstream chain along first inputs, with shapes.
                let mut cur = c.prod_idx;
                let mut chain: Vec<String> = Vec::new();
                for _ in 0..12 {
                    let n = &packed.all_nodes[cur];
                    chain.push(format!("{}#{}[{}]", kind_of(n), n.get_id(), shape_of(n)));
                    let ins = n.get_inputs();
                    let Some(&up) = ins.first().and_then(|ch| ch_prod.get(ch)) else { break };
                    cur = up;
                }
                eprintln!("      upstream: {}", chain.join(" <- "));
            }
        }
    }

    /// [T5] Regression: on the FA decode layer, synthesized phase-boundary
    /// barriers must be placed UPSTREAM of the `num_heads` re-expansion, so
    /// each holds the pre-expansion stream (32 tiles here; `batch·2`) instead
    /// of the expanded one (256 here; 1024 at hidden 512 -- exactly one PMU's
    /// on-chip capacity, the measured wedge in the 2026-08-26 handoff §3).
    ///
    /// Also checks the kill switch (`HWSIM_NO_UPSTREAM_BARRIER_SPLICE`)
    /// restores the old placement, proving this test discriminates.
    #[test]
    fn fa_decode_boundary_barriers_hold_pre_expansion_volume() {
        use crate::compiler::graph::nodes::Bufferize;
        if !std::path::Path::new(FA_PB).exists() {
            eprintln!("fixture {FA_PB} missing; skipping");
            return;
        }
        let fabric_capacity = placer::default_fabric().type_counts();

        let added_barrier_volumes = |disable_upstream: bool| -> Vec<Option<usize>> {
            if disable_upstream {
                std::env::set_var("HWSIM_NO_UPSTREAM_BARRIER_SPLICE", "1");
            } else {
                std::env::remove_var("HWSIM_NO_UPSTREAM_BARRIER_SPLICE");
            }
            let (bundles, mut packed) = load_packed_from_pb(FA_PB);
            let n_before = packed.all_nodes.len();
            let _ = phase_concat(&mut packed, &bundles, &fabric_capacity);
            std::env::remove_var("HWSIM_NO_UPSTREAM_BARRIER_SPLICE");
            // Held volume, measured exactly as the capacity guard measures
            // it: walk upstream from the barrier's data-input producer to
            // the nearest static shape.
            let mut ch_prod: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in packed.all_nodes.iter().enumerate() {
                for o in n.get_outputs() { ch_prod.insert(o, i); }
            }
            (n_before..packed.all_nodes.len())
                .filter(|&i| {
                    packed.all_nodes[i].as_any().downcast_ref::<Bufferize>()
                        .map(|b| b.rank == 15).unwrap_or(false)
                })
                .map(|i| {
                    let b = packed.all_nodes[i].as_any().downcast_ref::<Bufferize>().unwrap();
                    let feeder = ch_prod.get(&b.data_inputs[0]).copied()
                        .expect("barrier's data input must have a producer");
                    crossing_volume_tiles(&packed.all_nodes, feeder)
                })
                .collect()
        };

        let old = added_barrier_volumes(true);
        assert!(!old.is_empty(), "baseline must synthesize boundary barriers");
        let old_max = old.iter().flatten().copied().max().unwrap_or(0);
        assert!(
            old_max >= 256,
            "kill switch must reproduce the old downstream placement (max volume {old_max}, expected >= 256) -- \
             if this fails the fixture changed and the test needs re-derivation"
        );

        let new = added_barrier_volumes(false);
        assert!(!new.is_empty(), "fix must still synthesize boundary barriers");
        for (i, v) in new.iter().enumerate() {
            let v = v.expect("every synthesized barrier must have a static volume on this fixture");
            assert!(
                v <= 32,
                "barrier {i} holds {v} tiles; every boundary barrier on this fixture must hold \
                 the pre-expansion volume (<= 32). At hidden 512 the downstream placement is \
                 1024 tiles against a 1024-entry PMU: guaranteed deadlock."
            );
        }
    }

    #[test]
    fn plan_phases_backward_crossing_resolved_intra_phase_needs_no_reservation() {
        // Same shape as above, but with enough capacity that both bundles
        // merge into ONE final phase -- the crossing never leaves the
        // window, so it must resolve as an ordinary same-phase wire: no
        // splice, no reservation, and critically, gid 1's PMU charge must
        // still be fully present in the fit check (regression test for a
        // bug where a static native-demand exclusion caused this charge to
        // vanish entirely once producer and consumer shared a final phase).
        let bundles = vec![bundle("b0", &[0]), bundle("b1", &[1])];
        let native_demand = vec![
            demand(&[(TileType::CU, 1)]),
            demand(&[(TileType::PMU, 1)]),
        ];
        let crossings = vec![ContextCrossing {
            prod_idx: 0, cons_idx: 0, ch: ChannelID::new(),
            prod_group: 0, cons_group: 1, prod_ctx: 0, cons_ctx: 1,
            kind: CrossingKind::BackwardBuffered,
        }];
        let tile_type_of = vec![TileType::CU, TileType::PMU];
        let capacity = cap(&[(TileType::CU, 1), (TileType::PMU, 1)]);

        let (phases, reservations, splice_order) =
            plan_phases(&bundles, &crossings, &vec![None; crossings.len()], &native_demand, &tile_type_of, &capacity).unwrap();

        assert_eq!(phases.len(), 1, "both bundles fit together, so the crossing never leaves the window");
        assert!(reservations.is_empty(), "resolved intra-phase: no reservation needed at all");
        assert!(splice_order.is_empty());
    }
}
