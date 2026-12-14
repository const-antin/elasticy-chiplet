//! Bounded read-ahead in the otherwise unused PMU of a chiplet IO group.
//!
//! Insert after packing so the storage is guaranteed to be in the IO tile,
//! before its metadata stages. No extra physical group or network connection
//! is needed. A direct identity reference loop preserves the stream's ranks.
//! Storage is returned by replay retirement, never just by token acceptance.
use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::compiler::graph::{nodes::{self, AddressReader, Bufferize, Node}, nodetype::NodeType, tile::SymTileDim};
use crate::step_perf_parser::{NodeVec, PackedGroups};

/// Matches `prefetchIORead(cfg.io1)` in `Reconfigurable_IO_3META_PMU.bsv`:
/// every IO read that lowers to `AddressStreamCfg { direction: Read }` uses
/// `pmu1.fifo_context` in hardware.
pub fn is_prefetched_io_reader(node: &Box<dyn Node>) -> bool {
    node.as_any().is::<AddressReader>()
        || node.as_any().is::<nodes::AddressReaderRef>()
        || node.as_any().is::<nodes::RandomAddressReader>()
        || node.as_any().is::<nodes::SelectGen>()
        || node.as_any().is::<nodes::IndexedRangeReader>()
}

/// Returns `true` iff `pmu_node` is a PMU (`Bufferize` or `Shuffle`) whose
/// *data* input directly consumes `channel`, matching hardware
/// `pmu_consumes_io` (`data_input_idx == ring_out`) in
/// `Reconfigurable_IO_3META_PMU.bsv`. Control/index inputs
/// (`Bufferize.token_requests`, `Shuffle.index`) do not qualify.
pub fn pmu_consumes_data_channel(pmu_node: &Box<dyn Node>, channel: ChannelID) -> bool {
    if let Some(b) = pmu_node.as_any().downcast_ref::<Bufferize>() {
        b.data_inputs.contains(&channel)
    } else if let Some(s) = pmu_node.as_any().downcast_ref::<nodes::Shuffle>() {
        s.input == channel
    } else {
        false
    }
}

/// Checks that every non-folded internal edge in `ids` moves forward through
/// the physical pipeline stages of `(tpl_name, tpl_types)`, mirroring the
/// forward-pipeline constraint in `annealer::valid_layouts`.
pub(crate) fn is_forward_pipeline_order(
    nodes: &[Box<dyn Node>],
    ids: &[usize],
    tpl_name: &str,
    tpl_types: &[NodeType],
    consumers: &HashMap<ChannelID, usize>,
) -> bool {
    if tpl_name == "COMM" || tpl_name == "PMU_SCAN" {
        return true;
    }
    let ordered = crate::compiler::passes::port_assignment::canonical_stage_order(nodes, ids, tpl_types);
    let tokens = crate::compiler::passes::config_gen::config::internal_pmu_token_channels(nodes, &ordered);
    ordered.iter().enumerate().all(|(stage, &n)| {
        nodes[n].get_outputs().iter().all(|ch| {
            tokens.contains(ch)
                || consumers
                    .get(ch)
                    .and_then(|c| ordered.iter().position(|x| x == c))
                    .is_none_or(|consumer| consumer >= stage)
        })
    })
}

/// Rehome any unrelated network-fed PMU nodes (along with any same-group
/// `RepeatStatic` closing a `Bufferize` token loop) out of `groups[gid]` so
/// `pmu1` is free for `io1`'s prefetch buffer.
///
/// Returns `None` if `groups[gid]` already contains a PMU directly fed by
/// `reader_output` (e.g. a model `Bufferize`/`Shuffle` or an already-inserted
/// prefetch buffer), signaling the caller to leave `groups[gid]` untouched.
fn rehome_unrelated_pmus(
    nodes: &NodeVec,
    groups: &mut PackedGroups,
    gid: usize,
    reader_output: ChannelID,
    owner: Option<nodes::ChipletPlacement>,
    context: Option<usize>,
) -> Option<Vec<serde_json::Value>> {
    use crate::compiler::passes::{
        packing::{hardware_groups, node_to_nodetype},
        port_assignment::group_fits_ports,
    };

    let pmu_nodes: Vec<usize> = groups[gid]
        .1
        .iter()
        .copied()
        .filter(|&i| node_to_nodetype(&nodes[i]) == NodeType::PMU)
        .collect();

    if pmu_nodes
        .iter()
        .any(|&p| pmu_consumes_data_channel(&nodes[p], reader_output))
    {
        return None;
    }

    let mut relocations = Vec::new();
    if pmu_nodes.is_empty() {
        return Some(relocations);
    }

    let feedback: HashSet<_> = nodes
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<nodes::Select>().map(|s| s.feedback_input))
        .collect();
    let consumers: HashMap<_, _> = nodes
        .iter()
        .enumerate()
        .flat_map(|(i, n)| n.get_inputs().into_iter().map(move |ch| (ch, i)))
        .collect();
    let forward: Vec<Vec<usize>> = nodes
        .iter()
        .map(|n| {
            n.get_outputs()
                .into_iter()
                .filter(|ch| !feedback.contains(ch))
                .filter_map(|ch| consumers.get(&ch).copied())
                .collect()
        })
        .collect();
    let convex = |ids: &[usize]| {
        for &start in ids {
            let mut seen = HashSet::new();
            let mut stack: Vec<_> = forward[start]
                .iter()
                .copied()
                .filter(|n| !ids.contains(n))
                .collect();
            while let Some(n) = stack.pop() {
                if ids.contains(&n) {
                    if n != start {
                        return false;
                    }
                    continue;
                }
                if seen.insert(n) {
                    stack.extend(forward[n].iter().copied());
                }
            }
        }
        true
    };

    for buffer in pmu_nodes {
        if !groups[gid].1.contains(&buffer) {
            continue;
        }
        // Keep any same-group RepeatStatic that closes this Bufferize's token
        // loop attached to it so relocating does not split a folded loop and
        // externalize two token ports.
        let mut moving = vec![buffer];
        if let Some(b) = nodes[buffer].as_any().downcast_ref::<Bufferize>() {
            if b.token_outputs.len() == 1 && b.token_requests.len() == 1 {
                let t_out = b.token_outputs[0];
                let t_in = b.token_requests[0];
                if let Some(&rs_idx) = groups[gid].1.iter().find(|&&i| {
                    nodes[i]
                        .as_any()
                        .downcast_ref::<nodes::RepeatStatic>()
                        .is_some_and(|rs| rs.input == t_out && rs.output == t_in)
                }) {
                    moving.push(rs_idx);
                }
            }
        }
        let mut needed: HashMap<NodeType, usize> = HashMap::new();
        for &m in &moving {
            *needed.entry(node_to_nodetype(&nodes[m])).or_default() += 1;
        }

        let moving_pg = moving
            .iter()
            .find_map(|&m| nodes[m].get_meta().placement_group);
        let mut candidates: Vec<_> = (0..groups.len())
            .filter(|&g| {
                g != gid
                    && !(groups[g].2.contains(&NodeType::IO)
                        && groups[g].1.iter().any(|&i| is_prefetched_io_reader(&nodes[i])))
                    && groups[g].1.iter().all(|&i| {
                        let meta = nodes[i].get_meta();
                        meta.context == context
                            && meta.chiplet_placement == owner
                            && meta.placement_group == moving_pg
                    })
                    && needed.iter().all(|(nt, &need)| {
                        let cap = groups[g].2.iter().filter(|&&t| t == *nt).count();
                        let used = groups[g]
                            .1
                            .iter()
                            .filter(|&&i| node_to_nodetype(&nodes[i]) == *nt)
                            .count();
                        cap >= used + need
                    })
            })
            .collect();
        candidates.sort_by_key(|&g| (groups[g].1.len(), g));
        let host = candidates.into_iter().find(|&g| {
            let mut ids = groups[g].1.clone();
            ids.extend(moving.iter().copied());
            convex(&ids)
                && is_forward_pipeline_order(nodes, &ids, &groups[g].0, &groups[g].2, &consumers)
                && group_fits_ports(nodes, &ids, &groups[g].2, 4)
        });
        groups[gid].1.retain(|i| !moving.contains(i));
        let dst_gid = if let Some(h) = host {
            groups[h].1.extend(moving.iter().copied());
            h
        } else {
            let pmu_tpl = hardware_groups()
                .into_iter()
                .find(|t| t.name == "PMU_SCAN")
                .expect("PMU_SCAN template must exist");
            let new_gid = groups.len();
            groups.push((pmu_tpl.name, moving.clone(), pmu_tpl.types));
            new_gid
        };
        for &m in &moving {
            relocations.push(serde_json::json!({
                "node": nodes[m].get_id(), "from": gid, "to": dst_gid
            }));
        }
    }
    Some(relocations)
}

/// Make `pmu1` occupancy explicit in the IR and ISA for every prefetched IO
/// reader inside an `IO_3META_PMU` group, regardless of `HWSIM_IO_PREFETCH_TILES`.
///
/// - If `pmu1` is already occupied by a PMU node directly fed by `io1`, keep it.
/// - If `pmu1` was opportunistically occupied by an unrelated network-fed PMU,
///   rehome that PMU to a compatible spare slot (or a standalone `PMU_SCAN` group).
/// - Insert an explicit `Bufferize { passthrough: true, storage_limit: Some(0) }`
///   wired `io1 -> pmu1 -> downstream`. In `Reconfigurable_IO_3META_PMU.bsv`,
///   `pmu_consumes_io && b.passthrough` sets `replay = False` and `skip_pmu_cfg = True`,
///   so hardware streams directly out of `fifo_context` at 1.0 tile/cc with zero
///   double-buffering, while `pmu1` is explicitly reserved in both IR and ISA.
pub fn reserve_prefetch_pmu_slots(nodes: &mut NodeVec, groups: &mut PackedGroups) -> Vec<serde_json::Value> {
    use crate::compiler::passes::port_assignment::group_fits_ports;

    let mut report = Vec::new();

    for gid in 0..groups.len() {
        let has_io_slot = groups[gid].2.contains(&NodeType::IO);
        let has_pmu_slot = groups[gid].2.contains(&NodeType::PMU);
        if !(has_io_slot && has_pmu_slot) {
            continue;
        }
        let readers: Vec<usize> = groups[gid].1.iter().copied()
            .filter(|&i| is_prefetched_io_reader(&nodes[i]))
            .collect();
        if readers.len() != 1 {
            continue;
        }
        let ri = readers[0];
        let outputs = nodes[ri].get_outputs();
        if outputs.len() != 1 {
            continue;
        }
        let reader_output = outputs[0];
        let owner = nodes[ri].get_meta().chiplet_placement;
        let context = nodes[ri].get_meta().context;

        let Some(relocations) = rehome_unrelated_pmus(nodes, groups, gid, reader_output, owner, context) else {
            continue;
        };

        let data = ChannelID::new();
        let token = ChannelID::new();
        let mut buffer = Bufferize::new_inlined_streamify_with_tile_size(
            vec![data], vec![token], vec![token], vec![reader_output],
            1, vec![], false, None, nodes::next_id(),
            [SymTileDim::Static(16), SymTileDim::Static(16)],
        );
        buffer.meta = nodes[ri].get_meta().clone();
        buffer.passthrough = true;
        // Sentinel `Some(0)` marks an explicit prefetch-slot reservation:
        // `config.rs` lowers it to `STOP_TOKEN_MAX_STORAGE_LIMIT` (bit 31 = 0,
        // no legacy 0x8000_xxxx cap) and exempts it from
        // `HWSIM_PASSTHROUGH_PHASE_TILES`, so hardware uses
        // `AddressStreamCfg.{prefetch_quota, ooo_prefetch_quota}` directly.
        buffer.storage_limit = Some(0);
        buffer.size_hint = Some(1);
        assert!(nodes[ri].rewrite_target(reader_output, vec![data]));
        let bi = nodes.len();
        nodes.push(Box::new(buffer));
        groups[gid].1.push(bi);
        assert!(
            group_fits_ports(nodes, &groups[gid].1, &groups[gid].2, 4),
            "explicit IO prefetch passthrough exceeded physical ports in group {gid}"
        );
        report.push(serde_json::json!({
            "group": gid,
            "reader_id": nodes[ri].get_id(),
            "buffer_id": nodes[bi].get_id(),
            "passthrough": true,
            "explicit_prefetch_slot": true,
            "relocations": relocations,
        }));
    }
    report
}

/// Insert bounded passthrough prefetch buffers (`passthrough = true`,
/// `storage_limit = Some(0x8000_0000 | tile_budget)`) for every prefetched IO
/// reader in an `IO_3META_PMU` group whose `pmu1` slot is not already fed by
/// `io1`. Unrelated PMUs are rehomed via `rehome_unrelated_pmus`.
pub fn insert_bounded_fifos(
    nodes: &mut NodeVec,
    groups: &mut PackedGroups,
    tile_budget: usize,
) -> Vec<serde_json::Value> {
    use crate::compiler::passes::port_assignment::group_fits_ports;

    let capacity = crate::compiler::elasticy::params::MAX_ENTRIES;
    assert!(
        (1..=capacity).contains(&tile_budget),
        "IO prefetch budget exceeds physical PMU capacity"
    );
    let mut report = Vec::new();
    for gid in 0..groups.len() {
        let has_io_slot = groups[gid].2.contains(&NodeType::IO);
        let has_pmu_slot = groups[gid].2.contains(&NodeType::PMU);
        if !(has_io_slot && has_pmu_slot) {
            continue;
        }
        let readers: Vec<usize> = groups[gid]
            .1
            .iter()
            .copied()
            .filter(|&i| is_prefetched_io_reader(&nodes[i]))
            .collect();
        if readers.len() != 1 {
            continue;
        }
        let ri = readers[0];
        let outputs = nodes[ri].get_outputs();
        if outputs.len() != 1 {
            continue;
        }
        let reader_output = outputs[0];
        let owner = nodes[ri].get_meta().chiplet_placement;
        let context = nodes[ri].get_meta().context;

        let Some(relocations) = rehome_unrelated_pmus(nodes, groups, gid, reader_output, owner, context) else {
            continue;
        };

        let data = ChannelID::new();
        let token = ChannelID::new();
        let encoded = 0x8000_0000u32 | tile_budget as u32;
        let mut buffer = Bufferize::new_inlined_streamify_with_tile_size(
            vec![data],
            vec![token],
            vec![token],
            vec![reader_output],
            1,
            vec![],
            false,
            None,
            nodes::next_id(),
            [SymTileDim::Static(16), SymTileDim::Static(16)],
        );
        buffer.meta = nodes[ri].get_meta().clone();
        buffer.passthrough = true;
        buffer.storage_limit = Some(encoded);
        buffer.size_hint = Some(1);
        assert!(nodes[ri].rewrite_target(reader_output, vec![data]));
        let bi = nodes.len();
        nodes.push(Box::new(buffer));
        groups[gid].1.push(bi);
        assert!(
            group_fits_ports(nodes, &groups[gid].1, &groups[gid].2, 4),
            "bounded IO prefetch passthrough exceeded physical ports in group {gid}"
        );
        report.push(serde_json::json!({
            "group": gid,
            "reader_id": nodes[ri].get_id(),
            "buffer_id": nodes[bi].get_id(),
            "context": context,
            "tile_budget": tile_budget,
            "chunk_tiles": 1,
            "storage_limit": tile_budget,
            "prefetch_tiles": tile_budget,
            "backend": "regular PMU",
            "internal_identity_replay": false,
            "bounded_fifo": true,
            "encoded_storage_limit": encoded,
            "relocations": relocations,
        }));
    }
    report
}

pub fn insert(nodes: &mut NodeVec, groups: &mut PackedGroups, tile_budget: usize) -> Vec<serde_json::Value> {
    insert_with_context_budgets(nodes, groups, tile_budget, &HashMap::new())
}

/// Per-phase budgets keep attention block read-ahead small while large weight
/// readers in other phases can still use their original prefetch allocation.
pub fn insert_with_context_budgets(nodes: &mut NodeVec, groups: &mut PackedGroups,
    tile_budget: usize, context_budgets: &HashMap<usize, usize>) -> Vec<serde_json::Value> {
    insert_with_fifo_contexts(nodes, groups, tile_budget, context_budgets, &HashSet::new())
}

/// Optional singleton FIFO prefetch uses data retirement, not reference replay.
/// Existing replay configurations remain unchanged unless explicitly selected.
pub fn insert_with_fifo_contexts(nodes: &mut NodeVec, groups: &mut PackedGroups,
    tile_budget: usize, context_budgets: &HashMap<usize, usize>,
    singleton_fifo_contexts: &HashSet<usize>) -> Vec<serde_json::Value> {
    insert_with_fifo_modes(nodes, groups, tile_budget, context_budgets, singleton_fifo_contexts, &HashSet::new())
}

/// FIFO contexts contain consume-once streams, including multi-tile chunks.
/// Unlike replay, FIFO occupancy is counted/refunded per physical data tile.
pub fn insert_with_fifo_modes(nodes: &mut NodeVec, groups: &mut PackedGroups,
    tile_budget: usize, context_budgets: &HashMap<usize, usize>,
    singleton_fifo_contexts: &HashSet<usize>, fifo_contexts: &HashSet<usize>) -> Vec<serde_json::Value> {
    let capacity = crate::compiler::elasticy::params::MAX_ENTRIES;
    assert!((1..=capacity).contains(&tile_budget), "IO prefetch budget exceeds physical PMU capacity");
    assert!(context_budgets.values().all(|v| (1..=capacity).contains(v)), "context IO prefetch budget exceeds physical PMU capacity");
    let mut report = Vec::new();
    for gid in 0..groups.len() {
        if groups[gid].0 != "IO_3META_PMU" { continue; }
        let readers: Vec<_> = groups[gid].1.iter().copied().filter(|&i|
            nodes[i].as_any().is::<AddressReader>() ||
            nodes[i].as_any().downcast_ref::<nodes::AddressReaderRef>()
                .is_some_and(|r| r.bsv_random_base_byte.is_some())).collect();
        if readers.len() != 1 { continue; }
        let reader_index = readers[0];
        let context_budget = nodes[reader_index].get_meta().context
            .and_then(|c| context_budgets.get(&c)).copied();
        let tile_budget = context_budget.unwrap_or(tile_budget);
        let (reader_id, file_id, shape) = if let Some(reader) = nodes[reader_index].as_any().downcast_ref::<AddressReader>() {
            (reader.id, reader.file_path_id, Some(&reader.out_shape_tiled))
        } else {
            let reader = nodes[reader_index].as_any().downcast_ref::<nodes::AddressReaderRef>().unwrap();
            // Dynamic expert choice, fixed output geometry. The trigger-reader
            // descriptor uses a sentinel shape; use the inferred stream shape.
            (reader.id, reader.file_path_id, reader.meta.out_shape.as_ref())
        };
        let Some(shape) = shape else { continue; };
        let triggered = nodes[reader_index].as_any().is::<nodes::AddressReaderRef>();
        let Some(shape): Option<Vec<usize>> = shape.iter().map(|d| match d {
            SymTileDim::Static(n) if *n > 0 => Some(*n),
            // Legacy random-read timing uses zero for the outer trigger axis.
            // Bound read-ahead using one fixed block, independent of how many
            // expert indices will arrive. No dynamic row extent is inferred.
            SymTileDim::Static(0) if triggered => Some(1), _ => None,
        }).collect() else { continue; };
        let Some(total) = shape.iter().try_fold(1usize, |a,b| a.checked_mul(*b)) else { continue; };
        let force_fifo = nodes[reader_index].get_meta().context.is_some_and(|c| fifo_contexts.contains(&c));
        if total < if force_fifo { 16 } else { 128 } { continue; }
        // The SRAM is physically before metadata. Buffer the original reader
        // stream once, including when downstream metadata forks that stream.
        let producer = reader_index;
        let outputs = nodes[producer].get_outputs();
        assert_eq!(outputs.len(), 1, "IO reader must have one data output");
        let output = outputs[0];
        let meta = nodes[producer].get_meta().clone();
        // FIFO admission is per physical tile, independent of logical rows.
        // Packed metadata (e.g. Promote) may have no inferred output shape;
        // that must not disable consume-once weight prefetching.
        let chunk_tiles = if force_fifo { 1 } else {
            let Some(SymTileDim::Static(last)) = meta.out_shape.as_ref().and_then(|s| s.last()) else { continue; };
            *last
        };
        if chunk_tiles == 0 || chunk_tiles > tile_budget { continue; }
        // Check for any existing PMU (Bufferize, Shuffle, etc.): skip if already
        // fed by io1, or rehome any unrelated PMU using the shared rehoming pass.
        if rehome_unrelated_pmus(nodes, groups, gid, output, meta.chiplet_placement, meta.context).is_none() {
            continue;
        }
        // Explicit phase budgets specify SRAM capacity in physical tiles,
        // not descriptor FIFO depth. The compact reference queue retains its
        // own backpressure; enlarging storage does not enlarge that queue or
        // guarantee that every reserved slot can be prefetched concurrently.
        // Preserve the legacy descriptor cap for unspecified phases.
        let slots = if context_budget.is_some() { tile_budget / chunk_tiles }
            else { (tile_budget / chunk_tiles).min(32) } as u32;
        let data = ChannelID::new();
        let token = ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let mut buffer = Bufferize::new_inlined_streamify_with_tile_size(
            vec![data], vec![token], vec![token], vec![output],
            1, vec![], false, None, nodes::next_id(), tile);
        buffer.meta = meta;
        buffer.storage_limit = Some(slots);
        buffer.size_hint = Some(chunk_tiles.try_into().expect("bounded IO row"));
        let fifo = force_fifo || (chunk_tiles == 1 && buffer.meta.context
            .is_some_and(|c| singleton_fifo_contexts.contains(&c)));
        if fifo {
            buffer.passthrough = true;
            // Retain the logical self-loop required by Bufferize IR.
            // Passthrough codegen suppresses both physical token ports.
            // Existing bounded-FIFO instruction ABI, explicit per-node budget.
            buffer.storage_limit = Some(0x8000_0000 | tile_budget as u32);
        }
        // Do not set self_loop_repeat: codegen's identity-loop encoding uses
        // repeat_count=1, promotes=False, preserving physical and logical Ends.
        assert!(nodes[producer].rewrite_target(output, vec![data]));
        let index = nodes.len();
        nodes.push(Box::new(buffer));
        groups[gid].1.push(index);
        assert!(crate::compiler::passes::port_assignment::group_fits_ports(nodes, &groups[gid].1, &groups[gid].2, 4),
            "IO prefetch changed physical port requirements for group {gid}");
        report.push(serde_json::json!({"group":gid,"reader_id":reader_id,"file_path_id":file_id,
            "buffer_id":nodes[index].get_id(),"context":nodes[index].get_meta().context,
            "tile_budget":tile_budget,"chunk_tiles":chunk_tiles,"storage_limit":slots,"prefetch_tiles":if fifo {tile_budget} else {chunk_tiles*slots as usize},
            "backend":"regular PMU","internal_identity_replay":!fifo,
            "bounded_fifo":fifo,"encoded_storage_limit":if fifo {0x8000_0000 | tile_budget as u32} else {slots}}));
    }
    report
}

/// A mandatory consume-once read-ahead contract. Unlike the legacy heuristic,
/// buffer directly after the reader; unrelated packed metadata streams do not
/// disable buffering. Never infer FIFO capacity from a logical tensor shape.
pub fn insert_required_fifos(nodes: &mut NodeVec, groups: &mut PackedGroups,
    required: &HashSet<usize>, budget: usize) -> Vec<serde_json::Value> {
    use crate::compiler::passes::port_assignment::group_fits_ports;
    assert!((1..=crate::compiler::elasticy::params::MAX_ENTRIES).contains(&budget),
        "required FIFO budget exceeds physical PMU capacity");
    let mut found = HashSet::new();
    let mut report = Vec::new();
    for gid in 0..groups.len() {
        let reader_info = |i: usize| {
            if !is_prefetched_io_reader(&nodes[i]) {
                return None;
            }
            if let Some(r) = nodes[i].as_any().downcast_ref::<AddressReader>() {
                Some((r.file_path_id, r.id, r.output))
            } else if let Some(r) = nodes[i].as_any().downcast_ref::<nodes::AddressReaderRef>() {
                Some((r.file_path_id, r.id, r.output))
            } else if let Some(r) = nodes[i].as_any().downcast_ref::<nodes::RandomAddressReader>() {
                Some((r.file_path_id, r.id, r.output))
            } else if let Some(r) = nodes[i].as_any().downcast_ref::<nodes::SelectGen>() {
                Some((r.file_path_id, r.id, r.output))
            } else if let Some(r) = nodes[i].as_any().downcast_ref::<nodes::IndexedRangeReader>() {
                Some((r.file_path_id, r.id, r.output))
            } else {
                None
            }
        };
        let readers: Vec<_> = groups[gid].1.iter().copied().filter_map(|i|
            reader_info(i).filter(|(fid,_,_)|required.contains(fid))
                .map(|info|(i,info))).collect();
        for (ri,(fid,reader_id,reader_output)) in readers {
            assert!(found.insert(fid), "duplicate required prefetch reader {fid}");
            assert_eq!(groups[gid].0,"IO_3META_PMU","required reader {fid} has no IO PMU slot");
            let owner=nodes[ri].get_meta().chiplet_placement;
            let context=nodes[ri].get_meta().context;
            // The physical PMU precedes every metadata stage, including
            // single-input Promote/Retile stages. Do not walk past them.
            let producer=ri; let output=reader_output;
            // Skip if pmu1 is already occupied by an io1-fed PMU; otherwise
            // rehome any unrelated PMU (falling back to a standalone PMU_SCAN).
            let Some(relocations) = rehome_unrelated_pmus(nodes, groups, gid, output, owner, context) else {
                continue;
            };
            let data=ChannelID::new();let token=ChannelID::new();
            let mut buffer=Bufferize::new_inlined_streamify_with_tile_size(
                vec![data],vec![token],vec![token],vec![output],1,vec![],false,None,
                nodes::next_id(),[SymTileDim::Static(16),SymTileDim::Static(16)]);
            buffer.meta=nodes[producer].get_meta().clone();
            buffer.passthrough=true;buffer.storage_limit=Some(0x8000_0000|budget as u32);
            buffer.size_hint=Some(1);
            assert!(nodes[producer].rewrite_target(output,vec![data]));
            let bi=nodes.len();nodes.push(Box::new(buffer));groups[gid].1.push(bi);
            assert!(group_fits_ports(nodes,&groups[gid].1,&groups[gid].2,4),
                "required reader {fid}: FIFO exceeds physical IO ports");
            report.push(serde_json::json!({"group":gid,"reader_id":reader_id,"file_path_id":fid,
                "buffer_id":nodes[bi].get_id(),"context":context,"tile_budget":budget,
                "chunk_tiles":1,"storage_limit":budget,"prefetch_tiles":budget,
                "backend":"regular PMU","internal_identity_replay":false,"bounded_fifo":true,
                "encoded_storage_limit":0x8000_0000u32|budget as u32,
                "required":true,"relocations":relocations}));
        }
    }
    let missing:Vec<_>=required.difference(&found).collect();
    assert!(missing.is_empty(),"required prefetch readers were not found: {missing:?}");
    report
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::passes::{packing::hardware_groups_for_chiplets, config_gen::config::{collect_pmu_cfg_for_group, PMUCfg, DISABLED_PMU_TOKEN_PORT}, port_assignment};
    fn fixture() -> (NodeVec, PackedGroups) {
        let ch=ChannelID::new();
        let mut reader=AddressReader::new_with_tile_size(ch, 0,
            [SymTileDim::Static(16),SymTileDim::Static(16)],
            vec![SymTileDim::Static(4),SymTileDim::Static(180)],
            vec![SymTileDim::Static(180),SymTileDim::Static(1)],
            vec![SymTileDim::Static(4),SymTileDim::Static(180)],false,
            crate::compiler::scalar::Scalar::FP32(0.0));
        reader.meta.out_shape=Some(reader.out_shape_tiled.clone());
        reader.meta.context=Some(20);
        let template=hardware_groups_for_chiplets(true).remove(0);
        (vec![Box::new(reader),Box::new(nodes::Printer::new(ch))],
         vec![(template.name.clone(),vec![0],template.types.clone()),(template.name,vec![1],template.types)])
    }
    #[test]
    fn required_dynamic_expert_reader_ignores_small_or_missing_shape() {
        for shape_known in [false,true] {
            let (mut nodes,mut groups)=fixture();
            let output=nodes[0].get_outputs()[0];
            let input=ChannelID::new();
            let mut reader=nodes::AddressReaderRef::new(input,output,0,1,
                crate::compiler::scalar::Scalar::FP32(0.0));
            reader.bsv_random_base_byte=Some(0);
            reader.meta.context=Some(20);
            if shape_known {reader.meta.out_shape=Some(vec![SymTileDim::Static(1)]);}
            nodes[0]=Box::new(reader);
            let report=insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),1024);
            assert_eq!(report.len(),1);assert_eq!(report[0]["bounded_fifo"],true);
            assert_eq!(nodes[0].get_inputs(),vec![input]);
            assert_eq!(nodes.last().unwrap().get_outputs().last(),Some(&output));
            assert!(port_assignment::group_fits_ports(&nodes,&groups[0].1,&groups[0].2,4));
        }
    }
    #[test]
    fn required_runtime_random_reader_gets_fifo_without_shape() {
        let (mut nodes,mut groups)=fixture();
        let output=nodes[0].get_outputs()[0];let input=ChannelID::new();
        let mut reader=nodes::RandomAddressReader::new(input,output,0,4096,
            crate::compiler::scalar::Scalar::FP32(0.0));
        reader.meta.context=Some(20);nodes[0]=Box::new(reader);
        let report=insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),1024);
        assert_eq!(report.len(),1);assert_eq!(report[0]["prefetch_tiles"],1024);
        assert_eq!(nodes[0].get_inputs(),vec![input]);
        assert_eq!(nodes.last().unwrap().get_outputs().last(),Some(&output));
        assert!(port_assignment::group_fits_ports(&nodes,&groups[0].1,&groups[0].2,4));
    }
    #[test]
    fn required_fifo_precedes_packed_weight_broadcast() {
        let (mut nodes,mut groups)=fixture();
        let output=nodes[0].get_outputs()[0];let inner=ChannelID::new();
        assert!(nodes[0].rewrite_target(output,vec![inner]));
        let mut broadcast=nodes::Broadcast::new(inner,vec![output,ChannelID::new()]);
        broadcast.meta.context=Some(20);
        let index=nodes.len();nodes.push(Box::new(broadcast));groups[0].1.push(index);
        let report=insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),1024);
        assert_eq!(report.len(),1);
        assert_eq!(nodes[index].get_inputs(),vec![inner]);
        assert_eq!(nodes.last().unwrap().get_outputs().last(),Some(&inner));
        assert!(port_assignment::group_fits_ports(&nodes,&groups[0].1,&groups[0].2,4));
    }
    #[test]
    fn required_fifo_uses_full_existing_sram() {
        let (mut nodes,mut groups)=fixture();
        let capacity=crate::compiler::elasticy::params::MAX_ENTRIES;
        let report=insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),capacity);
        assert_eq!(report[0]["prefetch_tiles"],capacity);
        let b=nodes.last().unwrap().as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.storage_limit,Some(0x8000_0000|capacity as u32));
        assert!(b.passthrough);
        let id=b.id;
        let ports=port_assignment::assign_ports(&nodes,&groups,4);
        let inputs=ports.ch_to_dst.iter().map(|(&ch,&(_,lane))|(ch,lane)).collect();
        let configs=collect_pmu_cfg_for_group(&nodes,&groups[0].1,&ports.ch_to_port,&inputs,0);
        let PMUCfg::Bufferize {storage_limit,passthrough,..}=&configs[&id] else {panic!("expected buffer")};
        assert_eq!(*storage_limit,0x8000_0000|capacity as u32);
        assert!(*passthrough);
    }
    #[test]
    #[should_panic(expected="exceeds physical PMU capacity")]
    fn required_fifo_rejects_extra_capacity() {
        let (mut nodes,mut groups)=fixture();
        insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),
            crate::compiler::elasticy::params::MAX_ENTRIES+1);
    }
    #[test]
    fn full_capacity_required_fifo_survives_followup_prefetch_pass() {
        let (mut nodes, mut groups) = fixture();
        let capacity = crate::compiler::elasticy::params::MAX_ENTRIES;
        insert_required_fifos(&mut nodes, &mut groups, &HashSet::from([0]), capacity);
        let count = nodes.len();
        assert!(insert_with_context_budgets(&mut nodes, &mut groups, capacity,
            &HashMap::from([(20, capacity)])).is_empty());
        assert_eq!(nodes.len(), count);
        let b = nodes.last().unwrap().as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.storage_limit, Some(0x8000_0000 | capacity as u32));
    }
    #[test]
    #[should_panic(expected="context IO prefetch budget exceeds physical PMU capacity")]
    fn optional_prefetch_rejects_oversized_context() {
        let (mut nodes, mut groups) = fixture();
        let capacity = crate::compiler::elasticy::params::MAX_ENTRIES;
        insert_with_context_budgets(&mut nodes, &mut groups, capacity,
            &HashMap::from([(20, capacity + 1)]));
    }
    #[test]
    #[should_panic(expected="IO prefetch budget exceeds physical PMU capacity")]
    fn optional_prefetch_rejects_oversized_default() {
        let (mut nodes, mut groups) = fixture();
        insert(&mut nodes, &mut groups, crate::compiler::elasticy::params::MAX_ENTRIES + 1);
    }
    #[test]
    fn required_fifo_survives_missing_shape_and_unrelated_packed_stream() {
        let (mut nodes,mut groups)=fixture();
        let output=nodes[0].get_outputs()[0];let inner=ChannelID::new();
        assert!(nodes[0].rewrite_target(output,vec![inner]));
        let mut promote=nodes::Promote::new(inner,output,2);
        promote.meta.context=Some(20);assert!(promote.meta.out_shape.is_none());
        let pi=nodes.len();nodes.push(Box::new(promote));groups[0].1.push(pi);
        let mut unrelated=nodes::Promote::new(ChannelID::new(),ChannelID::new(),1);
        unrelated.meta.context=Some(20);let ui=nodes.len();nodes.push(Box::new(unrelated));groups[0].1.push(ui);
        let report=insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([0]),512);
        assert_eq!(report.len(),1);assert_eq!(report[0]["bounded_fifo"],true);
        let b=nodes.last().unwrap().as_any().downcast_ref::<Bufferize>().unwrap();
        assert!(b.passthrough);assert_eq!(b.storage_limit,Some(0x8000_0200));
        assert_eq!(b.get_outputs().last(),Some(&inner));
        assert_eq!(nodes[pi].get_inputs(),vec![inner]);
        assert_eq!(nodes[pi].get_outputs(),vec![output]);
        assert!(port_assignment::group_fits_ports(&nodes,&groups[0].1,&groups[0].2,4));
    }
    #[test]
    #[should_panic(expected="required prefetch readers were not found")]
    fn required_fifo_missing_reader_is_fatal() {
        let (mut nodes,mut groups)=fixture();
        insert_required_fifos(&mut nodes,&mut groups,&HashSet::from([999]),512);
    }
    #[test]
    fn optional_fifo_precedes_metadata_and_preserves_all_fanout_branches() {
        let (mut nodes, mut groups) = fixture();
        let output = nodes[0].get_outputs()[0];
        let inner = ChannelID::new();
        let promoted = ChannelID::new();
        let other_branch = ChannelID::new();
        assert!(nodes[0].rewrite_target(output, vec![inner]));
        let mut promote = nodes::Promote::new(inner, promoted, 2);
        promote.meta.context = Some(20);
        let mut fork = nodes::Broadcast::new(promoted, vec![output, other_branch]);
        fork.meta.context = Some(20);
        nodes.push(Box::new(promote));
        nodes.push(Box::new(fork));
        groups[0].1.extend([2, 3]);
        let report = insert_with_fifo_modes(&mut nodes, &mut groups, 1024,
            &HashMap::new(), &HashSet::new(), &HashSet::from([20]));
        assert_eq!(report.len(), 1);
        let b = nodes.last().unwrap().as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.get_outputs().last(), Some(&inner));
        assert!(b.get_inputs().contains(&nodes[0].get_outputs()[0]));
        assert_eq!(nodes[2].get_inputs(), vec![inner]);
        assert_eq!(nodes[3].get_outputs(), vec![output, other_branch]);
        assert_eq!(b.storage_limit, Some(0x8000_0400));
        assert!(port_assignment::group_fits_ports(&nodes, &groups[0].1, &groups[0].2, 4));
    }
    #[test]
    fn bounds_read_ahead_and_keeps_replay_internal() {
        let (mut nodes,mut groups)=fixture();
        let old_output=nodes[0].get_outputs()[0];
        let report=insert(&mut nodes,&mut groups,512);
        assert_eq!(report.len(),1);
        assert_eq!(report[0]["storage_limit"],2);
        assert_eq!(report[0]["prefetch_tiles"],360);
        assert_eq!(nodes[1].get_inputs(),vec![old_output]);
        let b=nodes[2].as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.meta.context,Some(20));
        assert_eq!(b.token_outputs,b.token_requests);
        let ports=port_assignment::assign_ports(&nodes,&groups,4);
        let inputs=ports.ch_to_dst.iter().map(|(&ch,&(_,lane))|(ch,lane)).collect();
        let configs=collect_pmu_cfg_for_group(&nodes,&groups[0].1,&ports.ch_to_port,&inputs,0);
        let PMUCfg::Bufferize {repeat_count,repeat_promotes,storage_limit,token_input_idx,token_output_idx,..}=&configs[&b.id] else {panic!("expected buffer")};
        assert_eq!((*repeat_count,*repeat_promotes,*storage_limit),(1,false,2));
        assert_eq!((*token_input_idx,*token_output_idx),(DISABLED_PMU_TOKEN_PORT,DISABLED_PMU_TOKEN_PORT));
        assert!(insert(&mut nodes,&mut groups,512).is_empty());
    }
    #[test]
    fn attention_context_uses_a_small_budget_without_changing_other_phases() {
        let (mut nodes, mut groups) = fixture();
        let reader = nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap();
        reader.out_shape_tiled = vec![SymTileDim::Static(1024), SymTileDim::Static(4)];
        reader.meta.out_shape = Some(reader.out_shape_tiled.clone());
        let overrides = HashMap::from([(20, 8)]);
        let report = insert_with_context_budgets(&mut nodes, &mut groups, 512, &overrides);
        assert_eq!(report[0]["prefetch_tiles"], 8);
        assert_eq!(report[0]["storage_limit"], 2);
        let (mut nodes, mut groups) = fixture();
        let report = insert_with_context_budgets(&mut nodes, &mut groups, 512, &HashMap::from([(2, 8)]));
        assert_eq!(report[0]["prefetch_tiles"], 360);
    }

    #[test]
    fn explicit_attention_budget_is_physical_tiles_not_reference_count() {
        for chunk in [1, 4] {
            let (mut nodes, mut groups) = fixture();
            let reader = nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap();
            reader.out_shape_tiled = vec![SymTileDim::Static(1024), SymTileDim::Static(chunk)];
            reader.meta.out_shape = Some(reader.out_shape_tiled.clone());
            let report = insert_with_context_budgets(&mut nodes, &mut groups, 512, &HashMap::from([(20, 512)]));
            assert_eq!(report[0]["storage_limit"], 512 / chunk);
            assert_eq!(report[0]["prefetch_tiles"], 512);
        }
    }

    #[test]
    fn singleton_fifo_has_no_replay_ports_and_an_explicit_physical_bound() {
        for chunk in [1, 4] {
            let (mut nodes, mut groups) = fixture();
            let reader = nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap();
            reader.out_shape_tiled = vec![SymTileDim::Static(1024), SymTileDim::Static(chunk)];
            reader.meta.out_shape = Some(reader.out_shape_tiled.clone());
            let output = nodes[1].get_inputs()[0];
            let report = insert_with_fifo_contexts(&mut nodes, &mut groups, 512,
                &HashMap::from([(20, 512)]), &HashSet::from([20]));
            let b = nodes[2].as_any().downcast_ref::<Bufferize>().unwrap();
            assert_eq!(b.passthrough, chunk == 1);
            assert_eq!(nodes[1].get_inputs(), vec![output]);
            assert_eq!(groups.len(), 2);
            let ports = port_assignment::assign_ports(&nodes, &groups, 4);
            let inputs = ports.ch_to_dst.iter().map(|(&ch,&(_,lane))|(ch,lane)).collect();
            let configs = collect_pmu_cfg_for_group(&nodes, &groups[0].1, &ports.ch_to_port, &inputs, 0);
            let PMUCfg::Bufferize {storage_limit, passthrough, repeat_count, token_input_idx, token_output_idx, ..} = &configs[&b.id] else {panic!("expected buffer")};
            assert_eq!(*passthrough, chunk == 1);
            if chunk == 1 {
                assert_eq!((*token_input_idx, *token_output_idx), (-1, -1));
                assert_eq!(*storage_limit, 0x8000_0200);
                assert_eq!(*repeat_count, 0);
                assert_eq!(report[0]["internal_identity_replay"], false);
            } else {
                assert_eq!(*storage_limit, 128);
                assert_eq!(*repeat_count, 1);
            }
        }
    }

    #[test]
    fn triggered_expert_blocks_use_fixed_geometry() {
        let (mut nodes,mut groups)=fixture();
        let output=nodes[0].get_outputs()[0];
        let tile=[SymTileDim::Static(16),SymTileDim::Static(16)];
        let shape=vec![SymTileDim::Static(0),SymTileDim::Static(3),SymTileDim::Static(180)];
        let mut reader=nodes::AddressReaderRef::new_with_tile_size(ChannelID::new(),output,0,
            tile,false,shape.clone(),shape.clone(),shape.clone(),0,crate::compiler::scalar::Scalar::FP32(0.0));
        reader.bsv_random_base_byte=Some(0);
        reader.meta.out_shape=Some(shape);
        nodes[0]=Box::new(reader);
        let report=insert(&mut nodes,&mut groups,512);
        assert_eq!(report.len(),1);
        assert_eq!(report[0]["prefetch_tiles"],360);
    }
    #[test]
    fn too_large_rows_are_not_silently_spilled() {
        let (mut nodes,mut groups)=fixture();
        assert!(insert(&mut nodes,&mut groups,128).is_empty());
        assert_eq!(nodes.len(),2);
    }
}

#[cfg(test)]
mod fifo_weight_tests {
    use super::*;
    use crate::compiler::passes::packing::hardware_groups_for_chiplets;
    #[test]
    fn bounded_fifo_supports_short_and_multi_tile_weight_chunks() {
        for count in [45usize, 180, 720] {
            let ch = ChannelID::new();
            let mut r = AddressReader::new_with_tile_size(ch, 0,
                [SymTileDim::Static(16), SymTileDim::Static(16)],
                vec![SymTileDim::Static(1), SymTileDim::Static(count)],
                vec![SymTileDim::Static(1), SymTileDim::Static(count)],
                vec![SymTileDim::Static(1), SymTileDim::Static(count)], false,
                crate::compiler::scalar::Scalar::FP32(0.0));
            // FIFO mode must accept a logical row larger than its SRAM and
            // does not require inferred shape on the group exit.
            r.meta.out_shape = None;r.meta.context=Some(5);
            let t=hardware_groups_for_chiplets(true).remove(0);
            let mut nodes: NodeVec=vec![Box::new(r),Box::new(nodes::Printer::new(ch))];
            let mut groups=vec![(t.name.clone(),vec![0],t.types.clone()),(t.name,vec![1],t.types)];
            let report=insert_with_fifo_modes(&mut nodes,&mut groups,512,&HashMap::from([(5,512)]),&HashSet::new(),&HashSet::from([5]));
            assert_eq!(report.len(),1);assert_eq!(report[0]["bounded_fifo"],true);
            assert_eq!(report[0]["encoded_storage_limit"],0x80000200u32);
            assert_eq!(report[0]["prefetch_tiles"],512);
            let b=nodes.last().unwrap().as_any().downcast_ref::<Bufferize>().unwrap();
            assert!(b.passthrough);assert_eq!(b.storage_limit,Some(0x80000200));
        }
    }

    #[test]
    fn explicit_prefetch_pmu_slot_reservation_and_rehoming() {
        let ch_io = ChannelID::new();
        let ch_net_in = ChannelID::new();
        let ch_net_out = ChannelID::new();
        let mut r = AddressReader::new_with_tile_size(
            ch_io, 0, [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1), SymTileDim::Static(64)],
            vec![SymTileDim::Static(1), SymTileDim::Static(64)],
            vec![SymTileDim::Static(1), SymTileDim::Static(64)],
            false, crate::hwsim::scalar::Scalar::FP32(0.0),
        );
        r.meta.context = Some(1);
        let mut unrelated_buf = Bufferize::new(ch_net_in, ch_net_out, 15);
        unrelated_buf.meta.context = Some(1);

        let templates = hardware_groups_for_chiplets(true);
        let io_tpl = templates[0].clone();
        assert_eq!(io_tpl.name, "IO_3META_PMU");

        // Case 1: unrelated network-fed Bufferize packed into IO_3META_PMU with a prefetched reader.
        let mut nodes: NodeVec = vec![
            Box::new(r),
            Box::new(unrelated_buf),
            Box::new(nodes::Printer::new(ch_io)),
            Box::new(nodes::Printer::new(ch_net_out)),
        ];
        let mut groups = vec![
            (io_tpl.name.clone(), vec![0, 1], io_tpl.types.clone()),
            (io_tpl.name.clone(), vec![2], io_tpl.types.clone()),
            (io_tpl.name.clone(), vec![3], io_tpl.types.clone()),
        ];

        let report = reserve_prefetch_pmu_slots(&mut nodes, &mut groups);
        assert_eq!(report.len(), 1);
        assert_eq!(report[0]["passthrough"], true);
        assert_eq!(report[0]["relocations"].as_array().unwrap().len(), 1);
        // Group 0 must no longer hold unrelated Bufferize (1), and must hold an explicit passthrough Bufferize fed by reader (0).
        assert!(!groups[0].1.contains(&1));
        assert_eq!(groups[0].1.len(), 2);
        let pmu_idx = groups[0].1.iter().copied().find(|&i| i != 0).unwrap();
        let pmu = nodes[pmu_idx].as_any().downcast_ref::<Bufferize>().unwrap();
        assert!(pmu.passthrough);
        assert_eq!(pmu.storage_limit, Some(0));
        assert_eq!(nodes[0].get_outputs(), vec![pmu.data_inputs[0]]);
        assert_eq!(pmu.data_outputs, vec![ch_io]);

        // Case 2: idempotent — running again must not insert a second Bufferize.
        let report2 = reserve_prefetch_pmu_slots(&mut nodes, &mut groups);
        assert!(report2.is_empty());
        assert_eq!(groups[0].1.len(), 2);
    }
}
