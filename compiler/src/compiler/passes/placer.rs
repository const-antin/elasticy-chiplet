use std::collections::{HashMap, HashSet};
use std::fmt;

use dam::channel::ChannelID;
use rand::Rng;
use rand::SeedableRng;
use serde::{Deserialize, Serialize};

use crate::compiler::graph::nodes::Node;
use crate::compiler::passes::nodetype::NodeType;

#[path = "chiplet_placer.rs"]
mod chiplet_placer;
#[path = "scan_placement.rs"]
mod scan_placement;
pub use scan_placement::{extract_scan_recurrences, apply_scan_refinement, ScanRecurrence};
#[path = "scan_traffic.rs"]
pub mod scan_traffic;

// Re-export fabric types and functions for backward compatibility
pub use crate::compiler::passes::fabric::{CgraFabric, TileType, node_type_to_tile_type, default_fabric, default_fabric_hardcoded, mini_fabric, build_fabric_for_demand};

/// Opt-in exact trace data. The CLI validates the graph pin before lowering;
/// producer IDs additionally reject stale channel numbering after pass changes.
#[derive(Debug, Deserialize)]
struct TraceVolumeFile {
    graph_sha256: String,
    channels: HashMap<String, TraceChannelVolume>,
}
#[derive(Debug, Deserialize)]
struct TraceChannelVolume { tiles: u64, producer_id: usize }

fn read_trace_volumes() -> Option<TraceVolumeFile> {
    let path = std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES")?;
    Some(serde_json::from_slice(&std::fs::read(path).expect("read placer trace volumes"))
        .expect("parse placer trace volumes"))
}

pub fn validate_trace_volume_graph(pb_file: &str) {
    use sha2::{Digest, Sha256};
    if let Some(t)=scan_traffic::load() {assert_eq!(format!("{:x}",Sha256::digest(std::fs::read(pb_file).unwrap())),t.graph_sha256,"scan traffic belongs to another graph");}
    if let Some(volumes) = read_trace_volumes() {
        let actual = format!("{:x}", Sha256::digest(std::fs::read(pb_file).expect("read graph pin")));
        assert_eq!(actual, volumes.graph_sha256, "placer trace volumes belong to a different graph");
        eprintln!("Monolithic placement objective: exact trace tile volumes; graph SHA256={actual}");
    }
}

fn traced_channel_volume(
    ch: ChannelID, producers: &HashMap<ChannelID, usize>, nodes: &[Box<dyn Node>],
    trace: &TraceVolumeFile, visiting: &mut HashSet<ChannelID>,
) -> Result<u64, String> {
    let idx = *producers.get(&ch).ok_or_else(|| format!("trace edge {ch:?} has no producer"))?;
    if let Some(entry) = trace.channels.get(&format!("{ch:?}")) {
        if entry.producer_id != nodes[idx].get_id() {
            return Err(format!("trace producer mismatch on {ch:?}: {} != {}", entry.producer_id, nodes[idx].get_id()));
        }
        return Ok(entry.tiles);
    }
    // Only compiler-inserted closed whole-stream barriers preserve unknown
    // output volume exactly. Inherit from their input; never infer from shape.
    if let Some(b) = nodes[idx].as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>() {
        if b.rank == 15 && b.data_inputs.len() == 1 && b.data_outputs == vec![ch]
            && b.token_outputs.len() == 1 && b.token_requests == b.token_outputs
            && b.self_loop_repeat <= 1 && !b.passthrough && b.accum_rank.is_none()
            && b.retile.is_none() && b.parallel_reorder.is_none()
            && !b.transpose && b.permute.is_empty() && visiting.insert(ch) {
            let result = traced_channel_volume(b.data_inputs[0], producers, nodes, trace, visiting);
            visiting.remove(&ch);
            return result;
        }
    }
    Err(format!("no exact trace volume for {ch:?} (producer {})", nodes[idx].get_id()))
}

fn volume_weighted_problem(problem: &PlacementProblem) -> Result<PlacementProblem, String> {
    if problem.fabric.chiplets.is_some() || problem.groups.iter().any(|g| g.chiplet_placement.is_some()) {
        return Err("trace-volume objective currently supports monolithic placement only".into());
    }
    let mut weighted = problem.clone();
    let mut sum = 0u64;
    for edge in &mut weighted.connections {
        // A zero-data control connection still consumes routing resources.
        edge.weight = u32::try_from(edge.traffic_volume.max(1))
            .map_err(|_| "trace weight exceeds u32")?;
        sum = sum.checked_add(edge.weight as u64).ok_or("trace weight sum overflow")?;
    }
    let max_hops = (problem.fabric.rows() + problem.fabric.cols()).max(1) as u64;
    let clusters = problem.num_clusters().max(1) as u64;
    if sum.saturating_mul(max_hops).saturating_mul(clusters) > u32::MAX as u64 {
        return Err("trace routing objective exceeds u32 accumulator capacity".into());
    }
    Ok(weighted)
}

// ============================================================================
// PLACEMENT PROBLEM
// ============================================================================

#[derive(Clone, Debug)]
pub struct GroupInfo {
    pub id: usize,
    pub tile_type: TileType,
    pub chiplet_placement: Option<crate::compiler::graph::nodes::ChipletPlacement>,
}

#[derive(Clone, Debug)]
pub struct Connection {
    pub src: usize,
    pub dst: usize,
    pub weight: u32,
    /// Estimated data tiles per execution, separate from physical edge count.
    /// Unknown/dynamic output shapes use one tile per edge.
    pub traffic_volume: u64,
}

/// The placement problem: groups + connections + cluster membership on a fabric.
#[derive(Clone, Debug)]
pub struct PlacementProblem {
    pub fabric: CgraFabric,
    pub groups: Vec<GroupInfo>,
    pub connections: Vec<Connection>,
    /// group id -> list of cluster indices this group belongs to.
    /// Groups in >1 cluster are pinned to the same position across all.
    pub cluster_membership: HashMap<usize, Vec<usize>>,
    /// Co-location sets: each inner Vec contains group IDs that MUST share the
    /// same tile position (e.g. same placement_group across different contexts).
    pub co_location_sets: Vec<Vec<usize>>,
    /// Group ID -> context index.  When non-empty, the placer allows multiple
    /// groups per tile (one per context) and enforces co-location constraints.
    pub group_context: HashMap<usize, usize>,
    /// Group ID -> set of additional contexts this group blocks at its tile.
    /// A group with cross-context output edges must keep its tile reserved
    /// during the destination context so no other group from that context
    /// is placed there.
    pub blocked_contexts: HashMap<usize, HashSet<usize>>,
}

impl PlacementProblem {
    pub fn num_clusters(&self) -> usize {
        self.cluster_membership.values().flatten().max().map_or(0, |m| m + 1)
    }

    /// Per-cluster connection lists (only connections where both endpoints are in that cluster).
    pub fn connections_per_cluster(&self) -> Vec<Vec<&Connection>> {
        let nc = self.num_clusters();
        let mut per_cluster = vec![Vec::new(); nc];
        for conn in &self.connections {
            let src_clusters = self.cluster_membership.get(&conn.src);
            let dst_clusters = self.cluster_membership.get(&conn.dst);
            if let (Some(sc), Some(dc)) = (src_clusters, dst_clusters) {
                for &cluster in sc {
                    if dc.contains(&cluster) {
                        per_cluster[cluster].push(conn);
                    }
                }
            }
        }
        per_cluster
    }
}

/// Build a single-cluster membership map: every group -> vec![0].
pub fn single_cluster(groups: &[GroupInfo]) -> HashMap<usize, Vec<usize>> {
    groups.iter().map(|g| (g.id, vec![0])).collect()
}

/// Build cluster membership from node context metadata.
///
/// Each distinct `context` value becomes a cluster index.
/// Groups whose nodes share a `placement_group` across different contexts
/// appear in multiple clusters so the placer pins them to the same tile.
///
/// Falls back to `single_cluster` when no node carries context metadata.
pub fn cluster_membership_from_contexts(
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
) -> HashMap<usize, Vec<usize>> {
    // Determine the context of each packed group (first node's context).
    let group_context: Vec<Option<usize>> = packed_groups.iter().map(|(_, node_ids, _)| {
        node_ids.iter()
            .filter_map(|&nid| nodes[nid].get_meta().context)
            .next()
    }).collect();

    // Collect distinct contexts.
    let mut context_set: Vec<usize> = group_context.iter().filter_map(|c| *c).collect();
    context_set.sort_unstable();
    context_set.dedup();

    if context_set.is_empty() {
        return packed_groups.iter().enumerate().map(|(gid, _)| (gid, vec![0])).collect();
    }

    let ctx_to_cluster: HashMap<usize, usize> = context_set.iter().enumerate()
        .map(|(i, &ctx)| (ctx, i))
        .collect();

    // Build placement_group -> list of (group_id, cluster_id) so we can
    // identify groups that must share a tile across clusters.
    let mut pg_map: HashMap<usize, Vec<(usize, usize)>> = HashMap::new();
    for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
        if let Some(ctx) = group_context[gid] {
            let cluster = ctx_to_cluster[&ctx];
            if let Some(pg) = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next() {
                pg_map.entry(pg).or_default().push((gid, cluster));
            }
        }
    }

    let mut membership: HashMap<usize, Vec<usize>> = HashMap::new();

    for (gid, _) in packed_groups.iter().enumerate() {
        let cluster = group_context[gid]
            .and_then(|ctx| ctx_to_cluster.get(&ctx).copied())
            .unwrap_or(0);
        membership.entry(gid).or_default().push(cluster);
    }

    // Groups sharing a placement_group across contexts must appear in ALL
    // those clusters (the placer will force them to the same tile).
    for (_pg, entries) in &pg_map {
        if entries.len() > 1 {
            let all_clusters: Vec<usize> = entries.iter().map(|&(_, c)| c).collect();
            for &(gid, _) in entries {
                membership.insert(gid, all_clusters.clone());
            }
        }
    }

    membership
}

/// Build co-location sets and per-group context map from node metadata.
///
/// Returns `(co_location_sets, group_context)` where:
/// - `co_location_sets`: groups sharing the same `placement_group` across
///   different contexts are collected into one set and must share a tile.
/// - `group_context`: maps each group id to its context index.
pub fn build_co_location_from_contexts(
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
) -> (Vec<Vec<usize>>, HashMap<usize, usize>) {
    let group_ctx: Vec<Option<usize>> = packed_groups.iter().map(|(_, nids, _)| {
        nids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next()
    }).collect();
    let group_pg: Vec<Option<usize>> = packed_groups.iter().map(|(_, nids, _)| {
        nids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next()
    }).collect();

    let mut group_context: HashMap<usize, usize> = HashMap::new();
    for (gid, ctx) in group_ctx.iter().enumerate() {
        if let Some(c) = ctx { group_context.insert(gid, *c); }
    }

    // Group by placement_group value: pg -> [(gid, ctx)]
    let mut pg_map: HashMap<usize, Vec<(usize, usize)>> = HashMap::new();
    for (gid, (pg_opt, ctx_opt)) in group_pg.iter().zip(group_ctx.iter()).enumerate() {
        if let (Some(pg), Some(ctx)) = (pg_opt, ctx_opt) {
            pg_map.entry(*pg).or_default().push((gid, *ctx));
        }
    }

    // A co-location set consists of groups with the same pg across >=2 contexts.
    let mut co_location_sets: Vec<Vec<usize>> = Vec::new();
    for (_pg, entries) in &pg_map {
        let mut distinct_ctxs: Vec<usize> = entries.iter().map(|&(_, c)| c).collect();
        distinct_ctxs.sort_unstable();
        distinct_ctxs.dedup();
        if distinct_ctxs.len() >= 2 {
            co_location_sets.push(entries.iter().map(|&(gid, _)| gid).collect());
        }
    }

    co_location_sets.sort();
    (co_location_sets, group_context)
}

/// Detect groups that feed data into a different context and therefore must
/// keep their tile reserved during that context.  Returns a map from group id
/// to the set of *additional* contexts it blocks (beyond its own).
pub fn detect_cross_context_blocking(
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
    group_context: &HashMap<usize, usize>,
) -> HashMap<usize, HashSet<usize>> {
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }

    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        for ch in node.get_inputs() {
            ch_consumer.insert(ch, nidx);
        }
    }

    let mut blocked: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        let Some(&src_group) = node_to_group.get(&nidx) else { continue };
        let Some(&src_ctx) = group_context.get(&src_group) else { continue };
        for ch in node.get_outputs() {
            let Some(&cons_node) = ch_consumer.get(&ch) else { continue };
            let Some(&dst_group) = node_to_group.get(&cons_node) else { continue };
            if dst_group == src_group { continue; }
            let Some(&dst_ctx) = group_context.get(&dst_group) else { continue };
            if dst_ctx != src_ctx {
                blocked.entry(src_group).or_default().insert(dst_ctx);
            }
        }
    }
    blocked
}

/// Companion to [`detect_cross_context_blocking`]: for every packed-group
/// edge crossing two different contexts, classify which side (if either)
/// already contains genuine buffering hardware (`NodeType::PMU`, e.g. a
/// `Bufferize`) capable of holding the value across the boundary, and for
/// edges resolved by the **consumer** side already owning such a buffer --
/// while the producer does NOT also hold it forward -- record that the
/// consumer's own packed group must additionally be reserved starting at
/// the producer's context.
///
/// The physical write happens during the producer's phase; if nothing on
/// the producer's side buffers the value, it has to land directly in the
/// consumer's own tile right then, which means that tile has to already
/// exist on the fabric before the consumer's own home phase even starts.
/// [`detect_cross_context_blocking`] alone can't see this: it always
/// attributes a crossing's reservation to the *producer* group, which is
/// correct when the producer itself is the thing holding the value forward,
/// but wrong when the consumer is the one holding it.
///
/// Mirrors the `prod_is_pmu`/`cons_is_pmu` classification used by
/// `ensure_pmu_at_phase_boundaries` to decide whether a new synthetic
/// boundary buffer is needed for a crossing -- this function instead runs
/// on a graph where that decision has already been made (nothing new to
/// insert) and captures the reservation implication for the *existing*
/// consumer-side buffer that `ensure_pmu_at_phase_boundaries` chose to
/// rely on instead of inserting one.
///
/// Whether `prod_is_pmu` holds is decided by
/// [`group_is_forward_holding_buffer`].
///
/// ---
///
/// Whether a group can be trusted to hold every value it emits across a
/// phase boundary, i.e. whether nothing can leave it unbuffered.
///
/// This used to be approximated by "the group is a singleton containing a
/// PMU". That is sufficient but not necessary, and the difference matters:
/// folding a boundary buffer's own downstream consumers into its spare
/// stages (see `phased_pnr::merge_boundary_pmus_with_successors`) leaves the
/// buffer just as able to hold values forward, yet fails a singleton test
/// and so silently forces backward reservations onto every PMU-bearing
/// consumer group downstream.
///
/// The real requirement is that no value can reach a group output without
/// passing through a buffer. That holds when:
///
/// - the group contains at least one PMU (a buffer), and
/// - every non-PMU node draws all of its inputs from inside the group, so
///   external data can only enter via a PMU, and
/// - no non-PMU node is a source (a node with no inputs would originate
///   data inside the group, downstream of every buffer).
///
/// A singleton PMU group satisfies this trivially (the loop body never
/// runs), so this is a strict relaxation of the old test.
///
/// - every PMU in the group holds a whole stream
///   ([`pmu_holds_whole_stream`]). Topology alone is not enough: a
///   rank-3 `Bufferize(storage_limit 5, repeat 16)` -- the per-head replay a
///   multi-head decode layer puts at its RoPE->attention boundary -- keeps a
///   five-chunk window and frees a slot only after the next phase consumes
///   it. Treating it as a forward hold skipped the boundary barrier, so the
///   producer upstream of it could never finish and release its site to the
///   next phase (qwen16 deadlock, 2026-09-22).
pub fn group_is_forward_holding_buffer(
    nodes: &[Box<dyn Node>],
    group_node_ids: &[usize],
) -> bool {
    use crate::compiler::passes::packed_packing::node_to_nodetype;

    let is_pmu = |nid: usize| matches!(node_to_nodetype(&nodes[nid]), NodeType::PMU);
    group_all_data_behind_pmu(nodes, group_node_ids)
        && group_node_ids.iter().copied().filter(|&nid| is_pmu(nid))
            .all(|nid| pmu_holds_whole_stream(nodes, nid))
}

/// Topology half of [`group_is_forward_holding_buffer`]: the group has a PMU
/// and no value can reach a group output without passing through one. Says
/// nothing about whether that PMU can hold the whole stream.
pub fn group_all_data_behind_pmu(
    nodes: &[Box<dyn Node>],
    group_node_ids: &[usize],
) -> bool {
    use crate::compiler::passes::packed_packing::node_to_nodetype;

    let is_pmu = |nid: usize| matches!(node_to_nodetype(&nodes[nid]), NodeType::PMU);
    if !group_node_ids.iter().copied().any(is_pmu) {
        return false;
    }

    let in_group: HashSet<usize> = group_node_ids.iter().copied().collect();
    let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            ch_producer.insert(ch, nidx);
        }
    }

    for &nid in group_node_ids {
        if is_pmu(nid) {
            continue;
        }
        let inputs = nodes[nid].get_inputs();
        if inputs.is_empty() {
            // Originates data with no buffer upstream of it.
            return false;
        }
        for ch in inputs {
            match ch_producer.get(&ch) {
                // Fed from inside the group: transitively behind a buffer.
                Some(&p) if in_group.contains(&p) => {}
                // Anything else is external data bypassing the buffer.
                _ => return false,
            }
        }
    }
    true
}

/// Proven capacity for ordinary chunk/replay PMUs. Reader loop extents are
/// executable configuration, unlike NodeMeta::out_shape (which can omit
/// token-driven replay dimensions). Only trace operations with an exact stop
/// framing contract; unknown operations must not turn an estimate into proof.
fn proven_input_shape(nodes: &[Box<dyn Node>], channel: ChannelID,
                      seen: &mut HashSet<ChannelID>) -> Option<Vec<usize>> {
    use crate::compiler::graph::{nodes::{AddressReader, Broadcast}, tile::SymTileDim};
    if !seen.insert(channel) { return None; }
    let mut producers = nodes.iter().filter(|n| n.get_outputs().contains(&channel));
    let producer = producers.next()?;
    if producers.next().is_some() { return None; }
    if let Some(reader) = producer.as_any().downcast_ref::<AddressReader>() {
        if reader.out_shape_tiled.is_empty() || reader.ragged.iter().any(|&r| r) {
            return None;
        }
        return reader.out_shape_tiled.iter().map(|d| match d {
            SymTileDim::Static(v) if *v > 0 => Some(*v), _ => None,
        }).collect();
    }
    if let Some(broadcast) = producer.as_any().downcast_ref::<Broadcast>() {
        return proven_input_shape(nodes, broadcast.input, seen);
    }
    None
}

/// A release-on-End barrier, or an ordinary single-chunk PMU with proven
/// executable reader framing and sufficient local capacity. Metadata-only
/// shape estimates and multi-chunk windows are deliberately not certificates.
pub fn pmu_holds_whole_stream(nodes: &[Box<dyn Node>], nid: usize) -> bool {
    use crate::compiler::graph::nodes::Bufferize;
    use crate::compiler::passes::codegen_config::STOP_TOKEN_MAX;
    let Some(b) = nodes[nid].as_any().downcast_ref::<Bufferize>() else { return false; };
    if b.passthrough { return false; }
    if b.rank == STOP_TOKEN_MAX as usize { return true; }
    // The ordinary proof covers the same chunk/replay mode as the regression
    // fixture. Accumulators/retiles and externally driven reference streams
    // have additional admission dependencies and require their own proof.
    if b.rank == 0 || b.rank > STOP_TOKEN_MAX as usize || b.accum_rank.is_some()
        || b.accum_fn.is_some() || b.retile.is_some() || b.retile_tile_dims.is_some()
        || b.parallel_reorder.is_some() || b.transpose || !b.permute.is_empty()
        || b.token_outputs.len() != 1 || b.token_requests != b.token_outputs
        || b.data_inputs.len() != 1 || b.data_outputs.len() != 1 {
        return false;
    }
    if nodes.iter().enumerate().any(|(other, node)| other != nid
        && node.get_inputs().iter().any(|ch| b.token_outputs.contains(ch))) { return false; }
    let Some(shape) = proven_input_shape(nodes, b.data_inputs[0], &mut HashSet::new())
        else { return false; };
    let split = shape.len().saturating_sub(b.rank);
    let product = |dims: &[usize]| dims.iter().try_fold(1usize, |a, &d| a.checked_mul(d));
    let (Some(chunks), Some(chunk_tiles), Some(tiles)) =
        (product(&shape[..split]), product(&shape[split..]), product(&shape))
        else { return false; };
    // size_hint drives a different fixed-pool mode for small chunks. Require
    // it to agree with executable framing; never use it to invent a bound.
    if b.size_hint.is_some_and(|hint| hint != 0 && usize::from(hint) != chunk_tiles) {
        return false;
    }
    // Storage is not the only bound: multiple refs can fill the internal
    // replay queues while output is blocked. A single full-stream chunk
    // creates no earlier ref that could backpressure its own input.
    chunks == 1 && chunks <= b.storage_limit.unwrap_or(5) as usize
        && tiles < crate::phased_pnr::pmu_on_chip_entries()
}

///
/// Returns `group -> set of contexts that group must ALSO be reserved
/// for`, meant to be unioned into [`detect_cross_context_blocking`]'s
/// output before `expand_blocked_phases`.
pub fn detect_consumer_side_backward_blocking(
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
    group_context: &HashMap<usize, usize>,
) -> HashMap<usize, HashSet<usize>> {

    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }

    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        for ch in node.get_inputs() {
            ch_consumer.insert(ch, nidx);
        }
    }

    let mut backward: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        let Some(&src_group) = node_to_group.get(&nidx) else { continue };
        let Some(&src_ctx) = group_context.get(&src_group) else { continue };
        for ch in node.get_outputs() {
            let Some(&cons_node) = ch_consumer.get(&ch) else { continue };
            let Some(&dst_group) = node_to_group.get(&cons_node) else { continue };
            if dst_group == src_group {
                continue;
            }
            let Some(&dst_ctx) = group_context.get(&dst_group) else { continue };
            if dst_ctx == src_ctx {
                continue;
            }

            let prod_is_pmu =
                group_is_forward_holding_buffer(nodes, &packed_groups[src_group].1);
            if prod_is_pmu {
                continue;
            }
            // Match phase_concat's per-edge test: entering a metadata bypass
            // beside a PMU does not mean this value reaches PMU storage.
            if pmu_holds_whole_stream(nodes, cons_node) {
                backward.entry(dst_group).or_default().insert(src_ctx);
            }
        }
    }
    backward
}

// ============================================================================
// EXTRACT PROBLEM FROM PACKED GROUPS
// ============================================================================

/// Extract placement groups and connections from the existing packing output.
pub fn extract_problem(
    nodes: &Vec<Box<dyn Node>>,
    packed_groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> (Vec<GroupInfo>, Vec<Connection>) {
    // Build node_id -> group_id map
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_name, node_ids, _nts)) in packed_groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }

    let groups: Vec<GroupInfo> = packed_groups
        .iter()
        .enumerate()
        .map(|(gid, (_name, node_ids, nts))| GroupInfo {
            id: gid,
            tile_type: node_type_to_tile_type(nts),
            chiplet_placement: crate::compiler::graph::nodes::merged_chiplet_placement(
                node_ids.iter().map(|&nid| nodes[nid].get_meta()))
                .unwrap_or_else(|e| panic!("packed group {gid}: {e}")),
        })
        .collect();

    // Build channel -> producer_node and channel -> consumer_node maps
    let mut channel_producer: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            channel_producer.insert(ch, nidx);
        }
        for ch in node.get_inputs() {
            channel_consumer.insert(ch, nidx);
        }
    }

    let scan_volumes = scan_traffic::volumes(nodes,true);
    let scan_contexts = scan_traffic::contexts();
    let trace_volumes = read_trace_volumes();
    // Count inter-group edges
    let mut edge_weights: HashMap<(usize, usize), u32> = HashMap::new();
    let mut traffic_volumes: HashMap<(usize, usize), u64> = HashMap::new();
    for (ch, &prod_node) in &channel_producer {
        if let Some(&cons_node) = channel_consumer.get(ch) {
            let prod_group = node_to_group.get(&prod_node);
            let cons_group = node_to_group.get(&cons_node);
            if let (Some(&pg), Some(&cg)) = (prod_group, cons_group) {
                if pg != cg {
                    *edge_weights.entry((pg, cg)).or_insert(0) += 1;
                    let volume = if nodes[prod_node].get_meta().context.is_some_and(|c| scan_contexts.contains(&c)) && scan_volumes.is_some() {
                        *scan_volumes.as_ref().unwrap().get(ch).unwrap_or_else(||panic!("missing measured/inferred scan volume {ch:?} producer {}",nodes[prod_node].get_id())) + 1
                    } else if let Some(trace) = &trace_volumes {
                        traced_channel_volume(*ch, &channel_producer, nodes, trace, &mut HashSet::new())
                            .unwrap_or_else(|e| panic!("{e}"))
                    } else { nodes[prod_node].get_meta().out_shape.as_ref().and_then(|shape| {
                        shape.iter().try_fold(1u64, |v, dim| match dim {
                            crate::compiler::graph::tile::SymTileDim::Static(n) => v.checked_mul(*n as u64),
                            _ => None,
                        })
                    }).unwrap_or(1) };
                    let sum = traffic_volumes.entry((pg, cg)).or_default();
                    *sum = sum.saturating_add(volume);
                }
            }
        }
    }

    let mut connections: Vec<Connection> = edge_weights
        .into_iter()
        .map(|((src, dst), weight)| Connection { src, dst, weight, traffic_volume: traffic_volumes[&(src, dst)] })
        .collect();

    connections.sort_by_key(|e| (e.src, e.dst));
    (groups, connections)
}

fn html_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len().saturating_add(8));
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
    }
    out
}

fn tile_fill_hex(ty: TileType) -> &'static str {
    match ty {
        TileType::IO => "#B3D9FF",
        TileType::PMU => "#FFFFB3",
        TileType::MU => "#B3FFB3",
        TileType::CU => "#FFB380",
        TileType::Collective => "#C080FF",
        TileType::MMU => "#E0B3FF",
        TileType::Reserved => "#CCCCCC",
    }
}

/// Write a standalone HTML page: fabric grid with per-tile packed groups (by context),
/// a sortable-style table of all groups, and co-location sets.  Intended for multi-context
/// overlaps such as `kernel_over_kernel_keep_oc`.
pub fn write_placement_map_html(
    path: impl AsRef<std::path::Path>,
    fabric: &CgraFabric,
    groups: &[GroupInfo],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
    nodes: &[Box<dyn Node>],
    pos: &HashMap<usize, (usize, usize)>,
    co_location_sets: &[Vec<usize>],
    group_context: &HashMap<usize, usize>,
    title: &str,
    notes_html: Option<&str>,
) -> std::io::Result<()> {
    let rows = fabric.rows();
    let cols = fabric.cols();

    let mut by_tile: HashMap<(usize, usize), Vec<usize>> = HashMap::new();
    for (&gid, &p) in pos {
        by_tile.entry(p).or_default().push(gid);
    }
    for v in by_tile.values_mut() {
        v.sort_unstable();
    }

    let group_tile_type: HashMap<usize, TileType> = groups.iter().map(|g| (g.id, g.tile_type)).collect();

    let mut grid_html = String::new();
    grid_html.push_str(&format!(
        r#"<div class="fabric" style="grid-template-columns: repeat({}, minmax(76px, 1fr));">"#,
        cols
    ));
    for r in 0..rows {
        for c in 0..cols {
            let ty = fabric.tile_type_at(r, c);
            let bg = tile_fill_hex(ty);
            let gids = by_tile.get(&(r, c)).cloned().unwrap_or_default();
            let mut ctxs: Vec<usize> = gids
                .iter()
                .filter_map(|gid| group_context.get(gid).copied())
                .collect();
            ctxs.sort_unstable();
            ctxs.dedup();
            let multi_ctx_tile = ctxs.len() >= 2;
            let coloc_class = if multi_ctx_tile { " tile-shared" } else { "" };

            grid_html.push_str(&format!(
                r#"<div class="tile{}" style="background:{};" title="r{}, c{}">"#,
                coloc_class, bg, r, c
            ));
            grid_html.push_str(&format!(
                r#"<div class="tile-hw">{}</div>"#,
                html_escape(ty.short_name())
            ));
            if gids.is_empty() {
                grid_html.push_str(r#"<div class="tile-empty">·</div>"#);
            } else {
                for &gid in &gids {
                    let ctx = group_context.get(&gid).map(|x| x.to_string()).unwrap_or_else(|| "—".to_string());
                    let pg = packed_groups
                        .get(gid)
                        .and_then(|(_, nids, _)| nids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next())
                        .map(|p| p.to_string())
                        .unwrap_or_else(|| "—".to_string());
                    let tmpl = packed_groups
                        .get(gid)
                        .map(|(n, _, _)| n.as_str())
                        .unwrap_or("?");
                    let short = if tmpl.len() > 22 { format!("{}…", &tmpl[..20]) } else { tmpl.to_string() };
                    let cls = match ctx.as_str() {
                        "1" => "badge ctx-a",
                        "2" => "badge ctx-b",
                        _ => "badge ctx-u",
                    };
                    grid_html.push_str(&format!(
                        r#"<div class="{}"><span class="g">g{}</span> <span class="meta">c{} pg{}</span><div class="tmpl">{}</div></div>"#,
                        cls,
                        gid,
                        html_escape(&ctx),
                        html_escape(&pg),
                        html_escape(&short),
                    ));
                }
            }
            grid_html.push_str("</div>");
        }
    }
    grid_html.push_str("</div>");

    let mut rows_tbl = String::new();
    for gid in 0..packed_groups.len() {
        let (tmpl, node_ids, _) = &packed_groups[gid];
        let ctx = node_ids
            .iter()
            .filter_map(|&nid| nodes[nid].get_meta().context)
            .next();
        let pg = node_ids
            .iter()
            .filter_map(|&nid| nodes[nid].get_meta().placement_group)
            .next();
        let p = pos.get(&gid).map(|(r, c)| format!("({r}, {c})")).unwrap_or_else(|| "—".to_string());
        let tty = group_tile_type
            .get(&gid)
            .map(|t| t.short_name())
            .unwrap_or("?");
        rows_tbl.push_str("<tr>");
        rows_tbl.push_str(&format!("<td>{}</td>", gid));
        rows_tbl.push_str(&format!("<td>{}</td>", ctx.map(|c| c.to_string()).unwrap_or_else(|| "—".to_string())));
        rows_tbl.push_str(&format!("<td>{}</td>", pg.map(|p| p.to_string()).unwrap_or_else(|| "—".to_string())));
        rows_tbl.push_str(&format!("<td>{}</td>", html_escape(tty)));
        rows_tbl.push_str(&format!("<td>{}</td>", html_escape(tmpl)));
        rows_tbl.push_str(&format!("<td><code>{}</code></td>", html_escape(&p)));
        rows_tbl.push_str("</tr>\n");
    }

    let mut coloc_html = String::new();
    if co_location_sets.is_empty() {
        coloc_html.push_str("<p><em>No co-location sets (empty <code>group_context</code> or no cross-context placement groups).</em></p>");
    } else {
        coloc_html.push_str("<table class=\"data\"><thead><tr><th>Set</th><th>Groups</th><th>Contexts</th><th>Shared tile</th><th>Templates</th></tr></thead><tbody>");
        for (i, set) in co_location_sets.iter().enumerate() {
            let mut ctxs: Vec<String> = set
                .iter()
                .filter_map(|gid| group_context.get(gid).map(|c| c.to_string()))
                .collect();
            ctxs.sort_unstable();
            ctxs.dedup();
            let pos_set: Option<(usize, usize)> = set.first().and_then(|g| pos.get(g).copied());
            let same = set.iter().all(|g| pos.get(g) == pos_set.as_ref());
            let pos_str = if same {
                pos_set.map(|(r, c)| format!("({r}, {c})")).unwrap_or_else(|| "—".to_string())
            } else {
                "MISMATCH".to_string()
            };
            let gids: Vec<String> = set.iter().map(|g| g.to_string()).collect();
            let tmpls: Vec<String> = set
                .iter()
                .filter_map(|&gid| packed_groups.get(gid).map(|(n, _, _)| html_escape(n)))
                .collect();
            coloc_html.push_str(&format!(
                "<tr><td>{}</td><td><code>{}</code></td><td>{}</td><td><code>{}</code></td><td>{}</td></tr>\n",
                i,
                gids.join(", "),
                ctxs.join(", "),
                html_escape(&pos_str),
                tmpls.join("<br/>"),
            ));
        }
        coloc_html.push_str("</tbody></table>");
    }

    let notes_block = notes_html.map(|h| format!(r#"<section class="notes"><h2>Design intent</h2>{}</section>"#, h)).unwrap_or_default();

    let doc = format!(r#"<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width, initial-scale=1"/>
  <title>{title_esc}</title>
  <style>
    :root {{ font-family: system-ui, sans-serif; color: #1a1a1a; background: #f4f4f2; }}
    body {{ margin: 0 auto; max-width: 1200px; padding: 24px; }}
    h1 {{ font-size: 1.35rem; margin-bottom: 0.25em; }}
    .sub {{ color: #555; font-size: 0.9rem; margin-bottom: 1.5em; }}
    section {{ margin-bottom: 2rem; }}
    h2 {{ font-size: 1.05rem; border-bottom: 1px solid #ccc; padding-bottom: 4px; }}
    .fabric-wrap {{ overflow-x: auto; background: #222; padding: 6px; border-radius: 6px; }}
    .fabric {{ display: grid; gap: 3px; }}
    .tile {{ border-radius: 4px; padding: 4px; min-height: 72px; display: flex; flex-direction: column; gap: 3px; }}
    .tile-shared {{ box-shadow: inset 0 0 0 2px #c9a000; }}
    .tile-hw {{ font-weight: 700; font-size: 11px; opacity: 0.75; }}
    .tile-empty {{ color: #888; font-size: 18px; text-align: center; flex: 1; display: flex; align-items: center; justify-content: center; }}
    .badge {{ font-size: 9px; line-height: 1.2; padding: 3px 4px; border-radius: 3px; }}
    .ctx-a {{ background: #0d3d5c; color: #fff; }}
    .ctx-b {{ background: #4a1f5c; color: #fff; }}
    .ctx-u {{ background: #444; color: #fff; }}
    .badge .g {{ font-weight: 700; }}
    .badge .meta {{ opacity: 0.9; }}
    .badge .tmpl {{ font-size: 8px; opacity: 0.85; word-break: break-all; }}
    table.data {{ border-collapse: collapse; width: 100%; font-size: 0.85rem; }}
    table.data th, table.data td {{ border: 1px solid #ccc; padding: 6px 8px; text-align: left; }}
    table.data th {{ background: #e8e8e6; }}
    table.data tr:nth-child(even) {{ background: #fafaf8; }}
    .legend {{ display: flex; flex-wrap: wrap; gap: 12px; font-size: 0.8rem; margin: 8px 0 16px; }}
    .leg {{ display: flex; align-items: center; gap: 6px; }}
    .sw {{ width: 14px; height: 14px; border-radius: 2px; border: 1px solid #999; }}
    .notes {{ background: #fff; border: 1px solid #ddd; border-radius: 8px; padding: 16px; }}
    .notes pre.pipe {{ background: #f0f0ed; padding: 12px; overflow-x: auto; font-size: 0.8rem; line-height: 1.35; }}
    .notes code {{ background: #eee; padding: 0 4px; border-radius: 3px; }}
    .notes ul {{ padding-left: 1.2em; }}
  </style>
</head>
<body>
  <h1>{title_esc}</h1>
  <p class="sub">Fabric {rows}×{cols}: hardware tile type (label on each cell) and packed groups placed there. Gold inset = multiple contexts on the same physical tile.</p>
  {notes_block}
  <section>
    <h2>Tile legend</h2>
    <div class="legend">
      <div class="leg"><span class="sw" style="background:#B3D9FF"></span> IO</div>
      <div class="leg"><span class="sw" style="background:#FFFFB3"></span> PMU (PM)</div>
      <div class="leg"><span class="sw" style="background:#B3FFB3"></span> MU</div>
      <div class="leg"><span class="sw" style="background:#FFB380"></span> CU</div>
      <div class="leg"><span class="sw" style="background:#E0B3FF"></span> MMU (MM)</div>
      <div class="leg"><span class="sw" style="background:#CCCCCC"></span> Reserved</div>
      <div class="leg"><span class="sw" style="background:#0d3d5c"></span> Context 1 badge</div>
      <div class="leg"><span class="sw" style="background:#4a1f5c"></span> Context 2 badge</div>
    </div>
    <div class="fabric-wrap">{grid_html}</div>
  </section>
  <section>
    <h2>All packed groups</h2>
    <table class="data">
      <thead><tr><th>gid</th><th>ctx</th><th>pg</th><th>tile</th><th>template</th><th>position</th></tr></thead>
      <tbody>{rows_tbl}</tbody>
    </table>
  </section>
  <section>
    <h2>Co-location sets (same placement_group across contexts)</h2>
    {coloc_html}
  </section>
</body>
</html>
"#,
        title_esc = html_escape(title),
        rows = rows,
        cols = cols,
        notes_block = notes_block,
        grid_html = grid_html,
        rows_tbl = rows_tbl,
        coloc_html = coloc_html,
    );

    std::fs::write(path.as_ref(), doc.as_bytes())
}

// ============================================================================
// LINK MODEL & CONGESTION
// ============================================================================

/// A directional link between two adjacent tiles on the grid.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct Link {
    r1: usize,
    c1: usize,
    r2: usize,
    c2: usize,
}

/// Congestion tracker: counts usage per link.
#[derive(Clone)]
struct CongestionMap {
    usage: HashMap<Link, u32>,
    // (local height, local width, COMM row, COMM column). Upper links connect
    // adjacent COMM nodes; they never consume the intermediate local mesh.
    hierarchy: Option<(usize, usize, usize, usize, usize, usize)>,
}

impl CongestionMap {
    fn new() -> Self { Self { usage: HashMap::new(), hierarchy: None } }
    fn for_fabric(fabric: &CgraFabric) -> Self {
        Self { usage: HashMap::new(), hierarchy: fabric.chiplets.as_ref().and_then(|t|
            t.comm_offset.map(|(r,c)| (t.local_height,t.local_width,r,c,t.gateway_offset.0,t.gateway_offset.1))) }
    }
    fn path(&self, a: (usize,usize), b: (usize,usize)) -> Vec<Link> {
        fn xy(out: &mut Vec<Link>, mut a: (usize,usize), b: (usize,usize), stride: (usize,usize)) {
            while a.1 != b.1 {
                let c = if b.1 > a.1 { a.1+stride.1 } else { a.1-stride.1 };
                out.push(Link { r1:a.0,c1:a.1,r2:a.0,c2:c }); a.1=c;
            }
            while a.0 != b.0 {
                let r = if b.0 > a.0 { a.0+stride.0 } else { a.0-stride.0 };
                out.push(Link { r1:a.0,c1:a.1,r2:r,c2:a.1 }); a.0=r;
            }
        }
        let mut out=Vec::new();
        if let Some((h,w,r,c,gr,gc))=self.hierarchy {
            let ca=(a.0/h,a.1/w); let cb=(b.0/h,b.1/w);
            let ua=(ca.0*h+r,ca.1*w+c);let ub=(cb.0*h+r,cb.1*w+c);
            let ga=(ca.0*h+gr,ca.1*w+gc);let gb=(cb.0*h+gr,cb.1*w+gc);
            if a==b {return out;}
            if ca!=cb || a==ua || b==ub {
                if a!=ua {xy(&mut out,a,ga,(1,1));if ga!=ua {out.push(Link{r1:ga.0,c1:ga.1,r2:ua.0,c2:ua.1});}}
                xy(&mut out,ua,ub,(h,w));
                if b!=ub {if ub!=gb {out.push(Link{r1:ub.0,c1:ub.1,r2:gb.0,c2:gb.1});}xy(&mut out,gb,b,(1,1));}
                return out;
            }
        }
        xy(&mut out,a,b,(1,1));out
    }
    fn distance(&self,r1:usize,c1:usize,r2:usize,c2:usize)->u32 {
        if let Some((h,w,r,c,gr,gc))=self.hierarchy {
            let a=(r1/h,c1/w);let b=(r2/h,c2/w);
            let ua=(a.0*h+r,a.1*w+c);let ub=(b.0*h+r,b.1*w+c);
            if (r1,c1)==(r2,c2) {return 0;}
            if a!=b || (r1,c1)==ua || (r2,c2)==ub {
                let da=if (r1,c1)==ua {0}else{manhattan(r1,c1,a.0*h+gr,a.1*w+gc)+u32::from((gr,gc)!=(r,c))};
                let db=if (r2,c2)==ub {0}else{manhattan(b.0*h+gr,b.1*w+gc,r2,c2)+u32::from((gr,gc)!=(r,c))};
                return da+manhattan(a.0,a.1,b.0,b.1)+db;
            }
        }
        manhattan(r1,c1,r2,c2)
    }
    fn route(&mut self,r1:usize,c1:usize,r2:usize,c2:usize,weight:u32) {
        for link in self.path((r1,c1),(r2,c2)) { *self.usage.entry(link).or_default()+=weight; }
    }
    fn unroute(&mut self,r1:usize,c1:usize,r2:usize,c2:usize,weight:u32) {
        for link in self.path((r1,c1),(r2,c2)) {
            let u=self.usage.get_mut(&link).expect("unroute of absent link");
            *u=u.checked_sub(weight).expect("unroute underflow");
            if *u==0 { self.usage.remove(&link); }
        }
    }

    /// Total congestion = sum of max(0, usage - 1) across all links.
    fn total_congestion(&self) -> u32 {
        self.usage.values().map(|&u| u.saturating_sub(1)).sum()
    }

    /// Max congestion on any single link.
    fn max_congestion(&self) -> u32 {
        self.usage.values().copied().max().unwrap_or(0).saturating_sub(1)
    }

    /// Number of links with congestion > 0.
    fn congested_link_count(&self) -> usize {
        self.usage.values().filter(|&&u| u > 1).count()
    }

}

// ============================================================================
// PLACEMENT STATE
// ============================================================================

#[derive(Clone, Debug)]
pub struct PlacementState {
    /// group_id -> (row, col)
    pub pos: HashMap<usize, (usize, usize)>,
    /// (row, col) -> list of group_ids placed there.
    /// In single-context mode each position has at most one group.
    /// In multi-context mode a position can hold one group per context.
    occupied: HashMap<(usize, usize), Vec<usize>>,
}

impl PlacementState {
    pub(crate) fn new() -> Self {
        Self {
            pos: HashMap::new(),
            occupied: HashMap::new(),
        }
    }

    pub(crate) fn place(&mut self, group_id: usize, r: usize, c: usize) {
        if let Some(old_pos) = self.pos.insert(group_id, (r, c)) {
            if let Some(v) = self.occupied.get_mut(&old_pos) {
                v.retain(|&x| x != group_id);
                if v.is_empty() { self.occupied.remove(&old_pos); }
            }
        }
        self.occupied.entry((r, c)).or_default().push(group_id);
    }

    fn remove(&mut self, group_id: usize) {
        if let Some(old_pos) = self.pos.remove(&group_id) {
            if let Some(v) = self.occupied.get_mut(&old_pos) {
                v.retain(|&x| x != group_id);
                if v.is_empty() { self.occupied.remove(&old_pos); }
            }
        }
    }

    fn swap(&mut self, g1: usize, g2: usize) {
        let p1 = self.pos[&g1];
        let p2 = self.pos[&g2];
        if p1 == p2 { return; }
        self.pos.insert(g1, p2);
        self.pos.insert(g2, p1);
        if let Some(v) = self.occupied.get_mut(&p1) {
            for x in v.iter_mut() { if *x == g1 { *x = g2; break; } }
        }
        if let Some(v) = self.occupied.get_mut(&p2) {
            for x in v.iter_mut() { if *x == g2 { *x = g1; break; } }
        }
    }

    fn is_occupied(&self, r: usize, c: usize) -> bool {
        self.occupied.get(&(r, c)).map_or(false, |v| !v.is_empty())
    }

    fn group_at(&self, r: usize, c: usize) -> Option<usize> {
        self.occupied.get(&(r, c)).and_then(|v| v.first().copied())
    }

    fn groups_at(&self, r: usize, c: usize) -> &[usize] {
        self.occupied.get(&(r, c)).map_or(&[], |v| v.as_slice())
    }

    /// True if a group from the given context is already at (r, c).
    fn has_context_at(&self, r: usize, c: usize, ctx: usize, group_ctx: &HashMap<usize, usize>) -> bool {
        self.occupied.get(&(r, c)).map_or(false, |v| {
            v.iter().any(|&gid| group_ctx.get(&gid) == Some(&ctx))
        })
    }
}

/// True if context `ctx` is unavailable at `(r,c)` because a group already
/// there either **is** in that context or **blocks** it via cross-context edges.
fn ctx_blocked_at(
    groups_here: &[usize],
    ctx: usize,
    group_context: &HashMap<usize, usize>,
    blocked_contexts: &HashMap<usize, HashSet<usize>>,
) -> bool {
    groups_here.iter().any(|&gid| {
        group_context.get(&gid) == Some(&ctx)
            || blocked_contexts.get(&gid).map_or(false, |s| s.contains(&ctx))
    })
}

/// Collect all contexts that are occupied or blocked at a tile, given the
/// groups present there.
fn all_blocked_ctxs_at(
    groups_here: &[usize],
    group_context: &HashMap<usize, usize>,
    blocked_contexts: &HashMap<usize, HashSet<usize>>,
) -> HashSet<usize> {
    let mut ctxs = HashSet::new();
    for &gid in groups_here {
        if let Some(&c) = group_context.get(&gid) { ctxs.insert(c); }
        if let Some(bc) = blocked_contexts.get(&gid) { ctxs.extend(bc); }
    }
    ctxs
}

// ============================================================================
// COST COMPUTATION
// ============================================================================

/// Weighted cost: heavily penalize max congestion + total as tiebreaker.
fn compute_cost(problem: &PlacementProblem, state: &PlacementState) -> (f64, CostBreakdown) {
    let conns_per_cluster = problem.connections_per_cluster();
    let nc = conns_per_cluster.len().max(1);

    let mut total_congestion: u32 = 0;
    let mut total_wirelength: u32 = 0;
    let mut global_max_congestion: u32 = 0;
    let mut total_congested_links: usize = 0;
    let mut cluster_congestion_maps: Vec<CongestionMap> = Vec::with_capacity(nc);

    for cluster_conns in &conns_per_cluster {
        let mut cmap = CongestionMap::for_fabric(&problem.fabric);
        let mut wl: u32 = 0;
        for conn in cluster_conns {
            if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                (state.pos.get(&conn.src), state.pos.get(&conn.dst))
            {
                cmap.route(r1, c1, r2, c2, conn.weight);
                let dist = cmap.distance(r1,c1,r2,c2);
                wl += dist * conn.weight;
            }
        }
        total_congestion += cmap.total_congestion();
        let mc = cmap.max_congestion();
        if mc > global_max_congestion {
            global_max_congestion = mc;
        }
        total_congested_links += cmap.congested_link_count();
        total_wirelength += wl;
        cluster_congestion_maps.push(cmap);
    }

    // Weighted combo: max_congestion dominates, total_congestion + wirelength as tiebreakers
    let cost = 1000.0 * global_max_congestion as f64
        + 10.0 * total_congestion as f64
        + 5.0 * total_wirelength as f64
        + chiplet_placer::traffic_cost(problem, state);

    let breakdown = CostBreakdown {
        total_wirelength,
        total_congestion,
        max_congestion: global_max_congestion,
        congested_links: total_congested_links,
        cluster_maps: cluster_congestion_maps,
    };

    (cost, breakdown)
}

struct CostBreakdown {
    total_wirelength: u32,
    total_congestion: u32,
    max_congestion: u32,
    congested_links: usize,
    #[allow(dead_code)]
    cluster_maps: Vec<CongestionMap>,
}

// ============================================================================
// SIMULATED ANNEALING
// ============================================================================

#[derive(Clone, Debug)]
pub struct PlacementResult {
    pub initial_state: PlacementState,
    pub initial_cost: f64,
    pub state: PlacementState,
    pub cost: f64,
    pub total_wirelength: u32,
    pub total_congestion: u32,
    pub max_congestion: u32,
    pub congested_links: usize,
    pub cost_history: Vec<(usize, f64)>,
    pub final_fabric: Option<CgraFabric>,
}

impl PlacementResult {
    pub fn total_cost(&self) -> f64 {
        self.cost
    }
}

/// Initial greedy placement: assign groups to first available tile of matching type.
/// When co-location sets are present, all members of a set are placed on the
/// same tile.  Multi-context occupancy allows one group per context per tile.
fn initial_placement(problem: &PlacementProblem) -> PlacementState {
    let mut state = PlacementState::new();
    let multi_ctx = !problem.group_context.is_empty();

    let tiles_per_type: HashMap<TileType, Vec<(usize, usize)>> = [
        TileType::IO, TileType::PMU, TileType::MU, TileType::CU, TileType::MMU, TileType::Collective,
    ].iter().map(|&ty| (ty, problem.fabric.tiles_of_type(ty))).collect();

    if !multi_ctx {
        let mut available = tiles_per_type.clone();
        for v in available.values_mut() { v.reverse(); }
        let mut placed = HashSet::new();
        for group in &problem.groups {
            if placed.contains(&group.id) { continue; }
            let slots = available.get_mut(&group.tile_type)
                .expect(&format!("No tiles of type {:?} available", group.tile_type));
            let pos = slots.pop()
                .expect(&format!("Ran out of {:?} tiles for group {}", group.tile_type, group.id));
            state.place(group.id, pos.0, pos.1);
            placed.insert(group.id);
        }
        return state;
    }

    // Multi-context: track per-position context occupancy (primary + blocked).
    let mut ctx_at: HashMap<(usize, usize), HashSet<usize>> = HashMap::new();
    let mut placed = HashSet::new();
    let group_type: HashMap<usize, TileType> = problem.groups.iter()
        .map(|g| (g.id, g.tile_type)).collect();

    // Collect all contexts a group needs (own + blocked) for occupancy tracking.
    let group_all_ctxs = |gid: usize| -> Vec<usize> {
        let mut v = Vec::new();
        if let Some(&c) = problem.group_context.get(&gid) { v.push(c); }
        if let Some(bc) = problem.blocked_contexts.get(&gid) { v.extend(bc); }
        v
    };

    // 1) Place co-location sets first (all members share one tile).
    for set in &problem.co_location_sets {
        if set.is_empty() { continue; }
        let tile_type = group_type[&set[0]];
        let set_ctxs: HashSet<usize> = set.iter()
            .flat_map(|&gid| group_all_ctxs(gid)).collect();
        let tiles = &tiles_per_type[&tile_type];
        let pos = *tiles.iter().find(|&&pos| {
            set_ctxs.iter().all(|ctx| !ctx_at.get(&pos).map_or(false, |s| s.contains(ctx)))
        }).expect("No available tile for co-location set");
        for &gid in set {
            state.place(gid, pos.0, pos.1);
            placed.insert(gid);
            for c in group_all_ctxs(gid) {
                ctx_at.entry(pos).or_default().insert(c);
            }
        }
    }

    // 2) Place remaining groups, respecting per-context occupancy.
    for group in &problem.groups {
        if placed.contains(&group.id) { continue; }
        let need_ctxs = group_all_ctxs(group.id);
        let own_ctx = problem.group_context.get(&group.id).copied().unwrap_or(0);
        let tiles = &tiles_per_type[&group.tile_type];
        let pos = *tiles.iter().find(|&&pos| {
            let taken = ctx_at.get(&pos);
            need_ctxs.iter().all(|ctx| !taken.map_or(false, |s| s.contains(ctx)))
        }).expect(&format!("No {:?} tile available for group {} ctx {}", group.tile_type, group.id, own_ctx));
        state.place(group.id, pos.0, pos.1);
        placed.insert(group.id);
        for c in need_ctxs {
            ctx_at.entry(pos).or_default().insert(c);
        }
    }

    state
}

/// SA configuration: tunable parameters.
pub struct AnnealConfig {
    pub cooling: f64,
    pub t_min: f64,
    /// Legacy configuration field; positive values no longer govern search.
    pub max_seconds: f64,
    pub max_iterations: usize,
    pub max_outer: usize,
    /// When true, disable full-swap moves that rearrange tile types in the grid.
    /// Use for a fixed fabric layout where only placement within columns changes.
    pub fixed_fabric: bool,
    /// Carried traffic endpoints on reserved tiles; IDs are absent from movable groups.
    pub fixed_positions: HashMap<usize, (usize, usize)>,
}

impl Default for AnnealConfig {
    fn default() -> Self {
        Self {
            cooling: 0.995,
            t_min: 0.01,
            max_seconds: 30.0,
            max_iterations: 50_000,
            max_outer: 500,
            fixed_fabric: false,
            fixed_positions: HashMap::new(),
        }
    }
}

/// Legacy time-setting parser retained for callers. Positive time values do
/// not control annealing anymore; use `HWSIM_ANNEAL_ITERS` or max_iterations.
/// A zero value still requests initial placement only.
pub fn anneal_seconds(default_secs: f64) -> f64 {
    std::env::var("HWSIM_ANNEAL_SECS")
        .ok()
        .and_then(|s| s.parse::<f64>().ok())
        .unwrap_or(default_secs)
}

/// Add carried endpoints to routing state without adding movable resources.
fn place_fixed_endpoints(problem: &PlacementProblem, config: &AnnealConfig, state: &mut PlacementState) {
    if config.fixed_positions.is_empty() { return; }
    assert!(config.fixed_fabric, "fixed endpoints require fixed-fabric placement");
    for (&gid, &(row, col)) in &config.fixed_positions {
        assert!(!problem.groups.iter().any(|g| g.id == gid), "fixed endpoint must not be a movable group");
        assert!(problem.cluster_membership.get(&gid).is_some_and(|c| !c.is_empty()),
            "fixed endpoint requires cluster membership for traffic accounting");
        assert_eq!(problem.fabric.grid.get(row).and_then(|r| r.get(col)), Some(&TileType::Reserved),
            "fixed endpoint must occupy a reserved tile");
        state.place(gid, row, col);
    }
}

/// Run simulated annealing to optimize placement.
pub fn anneal(problem: &PlacementProblem) -> PlacementResult {
    anneal_with_config(problem, &AnnealConfig::default())
}

/// Compute cost from a congestion map and wirelength.
fn cost_from_cmap(cmap: &CongestionMap, total_wl: u32) -> f64 {
    1000.0 * cmap.max_congestion() as f64
        + 10.0 * cmap.total_congestion() as f64
        + 5.0 * total_wl as f64
}

/// Manhattan distance between two grid positions.
fn manhattan(r1: usize, c1: usize, r2: usize, c2: usize) -> u32 {
    (r1 as i32 - r2 as i32).unsigned_abs() + (c1 as i32 - c2 as i32).unsigned_abs()
}

/// Collect the set of connection indices affected by moving a set of groups.
fn affected_conns(moved: &[usize], conns_for_group: &HashMap<usize, Vec<usize>>) -> Vec<usize> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for &g in moved {
        if let Some(idxs) = conns_for_group.get(&g) {
            for &ci in idxs {
                if seen.insert(ci) {
                    out.push(ci);
                }
            }
        }
    }
    out
}

/// Un-route a set of connections from the congestion map, returning their wirelength contribution.
#[allow(dead_code)]
fn unroute_conns(
    cmap: &mut CongestionMap,
    conn_indices: &[usize],
    connections: &[Connection],
    state: &PlacementState,
) -> u32 {
    let mut wl = 0u32;
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            cmap.unroute(r1, c1, r2, c2, conn.weight);
            wl += cmap.distance(r1, c1, r2, c2) * conn.weight;
        }
    }
    wl
}

/// Route a set of connections into the congestion map, returning their wirelength contribution.
#[allow(dead_code)]
fn route_conns(
    cmap: &mut CongestionMap,
    conn_indices: &[usize],
    connections: &[Connection],
    state: &PlacementState,
) -> u32 {
    let mut wl = 0u32;
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            cmap.route(r1, c1, r2, c2, conn.weight);
            wl += cmap.distance(r1, c1, r2, c2) * conn.weight;
        }
    }
    wl
}

/// Cluster-aware unroute: update per-cluster congestion maps and wirelength.
fn unroute_conns_clustered(
    cmaps: &mut [CongestionMap],
    per_cluster_wl: &mut [u32],
    conn_indices: &[usize],
    conn_to_clusters: &[Vec<usize>],
    connections: &[Connection],
    state: &PlacementState,
) {
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            let wl = cmaps[0].distance(r1, c1, r2, c2) * conn.weight;
            for &cluster in &conn_to_clusters[ci] {
                cmaps[cluster].unroute(r1, c1, r2, c2, conn.weight);
                per_cluster_wl[cluster] = per_cluster_wl[cluster].saturating_sub(wl);
            }
        }
    }
}

/// Cluster-aware route: update per-cluster congestion maps and wirelength.
fn route_conns_clustered(
    cmaps: &mut [CongestionMap],
    per_cluster_wl: &mut [u32],
    conn_indices: &[usize],
    conn_to_clusters: &[Vec<usize>],
    connections: &[Connection],
    state: &PlacementState,
) {
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            let wl = cmaps[0].distance(r1, c1, r2, c2) * conn.weight;
            for &cluster in &conn_to_clusters[ci] {
                cmaps[cluster].route(r1, c1, r2, c2, conn.weight);
                per_cluster_wl[cluster] += wl;
            }
        }
    }
}

/// Pick a group biased towards high-cost groups.
/// With 50% probability pick from the top 25% by cost, otherwise uniform.
fn biased_pick_group(
    group_wl: &HashMap<usize, u32>,
    group_ids: &[usize],
    rng: &mut impl rand::Rng,
) -> usize {
    if group_ids.len() <= 1 {
        return group_ids[0];
    }
    if rng.gen::<f64>() < 0.5 {
        let top_n = (group_ids.len() / 4).max(1);
        let mut sorted: Vec<usize> = group_ids.to_vec();
        sorted.sort_by(|a, b| {
            group_wl.get(b).unwrap_or(&0).cmp(&group_wl.get(a).unwrap_or(&0))
        });
        sorted[rng.gen_range(0..top_n)]
    } else {
        group_ids[rng.gen_range(0..group_ids.len())]
    }
}

/// Stable default; an explicit seed selects a different reproducible search.
fn placer_rng() -> Box<dyn rand::RngCore> {
    let seed = std::env::var("HWSIM_PLACER_SEED").map(|s|
        s.parse::<u64>().expect("HWSIM_PLACER_SEED must be a u64")).unwrap_or(42);
    Box::new(rand::rngs::StdRng::seed_from_u64(seed))
}

pub(super) fn iteration_budget(config: &AnnealConfig) -> usize {
    std::env::var("HWSIM_ANNEAL_ITERS").map(|s|
        s.parse().expect("HWSIM_ANNEAL_ITERS must be a nonnegative integer"))
        .unwrap_or(if config.max_seconds <= 0.0 { 0 } else { config.max_iterations })
}

/// Run simulated annealing with custom configuration.
/// Uses incremental cost evaluation and biased move selection.
/// Includes cross-type "full swap" moves that co-optimize fabric layout.
pub fn anneal_with_config(problem: &PlacementProblem, config: &AnnealConfig) -> PlacementResult {
    let weighted;
    let problem = if std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some() {
        eprintln!("Trace-volume placement: congestion/cost use whole-trace tile loads (zero-data control edges have weight 1), not simultaneous rates or VC utilization; renderings retain logical channel counts.");
        weighted = volume_weighted_problem(problem).expect("invalid trace-volume objective");
        &weighted
    } else { problem };
    if problem.fabric.chiplets.is_some() || problem.groups.iter().any(|g| g.chiplet_placement.is_some()) {
        if config.fixed_positions.is_empty() || problem.fabric.chiplets.as_ref().is_some_and(|t| t.comm_offset.is_some()) {
            return chiplet_placer::anneal(problem, config);
        }
        // Coarse chiplet assignment places only native resources. Carried IO
        // and handoff sites are already Reserved in the fabric: retain their
        // exact locations and add their routed demand before scan refinement.
        // They must not become movable groups or participate in chiplet swaps.
        let mut native = problem.clone();
        native.connections.retain(|e| !config.fixed_positions.contains_key(&e.src)
            && !config.fixed_positions.contains_key(&e.dst));
        let mut result = chiplet_placer::anneal(&native, config);
        place_fixed_endpoints(problem, config, &mut result.initial_state);
        place_fixed_endpoints(problem, config, &mut result.state);
        result.initial_cost = compute_cost(problem, &result.initial_state).0
            + chiplet_placer::traffic_cost(problem, &result.initial_state);
        let (cost, metrics) = compute_cost(problem, &result.state);
        result.cost = cost + chiplet_placer::traffic_cost(problem, &result.state);
        result.total_wirelength = metrics.total_wirelength;
        result.total_congestion = metrics.total_congestion;
        result.max_congestion = metrics.max_congestion;
        result.congested_links = metrics.congested_links;
        return result;
    }
    let start_time = std::time::Instant::now();
    let mut rng = placer_rng();
    let mut fabric = problem.fabric.clone();
    let mut local_problem = problem.clone();
    let mut state = initial_placement(&local_problem);
    place_fixed_endpoints(&local_problem, config, &mut state);

    let initial_state = state.clone();

    // --- Pre-build adjacency index: group_id -> connection indices ---
    let mut conns_for_group: HashMap<usize, Vec<usize>> = HashMap::new();
    for (ci, conn) in problem.connections.iter().enumerate() {
        conns_for_group.entry(conn.src).or_default().push(ci);
        conns_for_group.entry(conn.dst).or_default().push(ci);
    }

    // --- Per-cluster congestion tracking ---
    // Precompute: for each connection, which cluster(s) it participates in.
    let nc = problem.num_clusters().max(1);
    let conn_to_clusters: Vec<Vec<usize>> = problem.connections.iter().map(|conn| {
        let src_c = problem.cluster_membership.get(&conn.src);
        let dst_c = problem.cluster_membership.get(&conn.dst);
        match (src_c, dst_c) {
            (Some(sc), Some(dc)) => sc.iter().filter(|c| dc.contains(c)).copied().collect(),
            _ => Vec::new(),
        }
    }).collect();

    let mut cmaps: Vec<CongestionMap> = vec![CongestionMap::for_fabric(&problem.fabric); nc];
    let mut per_cluster_wl: Vec<u32> = vec![0; nc];
    for (ci, conn) in problem.connections.iter().enumerate() {
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            let wl = cmaps[0].distance(r1, c1, r2, c2) * conn.weight;
            for &cluster in &conn_to_clusters[ci] {
                cmaps[cluster].route(r1, c1, r2, c2, conn.weight);
                per_cluster_wl[cluster] += wl;
            }
        }
    }
    let cost_from_clusters = |cmaps: &[CongestionMap], wls: &[u32]| -> f64 {
        let total_wl: u32 = wls.iter().sum();
        let total_cong: u32 = cmaps.iter().map(|c| c.total_congestion()).sum();
        let max_cong: u32 = cmaps.iter().map(|c| c.max_congestion()).max().unwrap_or(0);
        1000.0 * max_cong as f64 + 10.0 * total_cong as f64 + 5.0 * total_wl as f64
    };
    let mut current_cost = cost_from_clusters(&cmaps, &per_cluster_wl);
    let initial_cost = current_cost;

    let mut best_state = state.clone();
    let mut best_cost = current_cost;
    let mut best_fabric = fabric.clone();
    let mut _best_cmaps = cmaps.clone();
    let mut _best_wls = per_cluster_wl.clone();

    // --- Per-group wirelength for biased selection ---
    let mut group_wl: HashMap<usize, u32> = HashMap::new();
    for conn in &problem.connections {
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            let d = manhattan(r1, c1, r2, c2) * conn.weight;
            *group_wl.entry(conn.src).or_insert(0) += d;
            *group_wl.entry(conn.dst).or_insert(0) += d;
        }
    }

    // --- Build per-type group lists ---
    let multi_ctx = !problem.group_context.is_empty();
    let mut groups_by_type: HashMap<TileType, Vec<usize>> = HashMap::new();
    for g in &problem.groups {
        groups_by_type.entry(g.tile_type).or_default().push(g.id);
    }
    // For multi-context: per (type, context) group lists for same-context swaps
    let groups_by_type_ctx: HashMap<(TileType, usize), Vec<usize>> = if multi_ctx {
        let mut m: HashMap<(TileType, usize), Vec<usize>> = HashMap::new();
        for g in &problem.groups {
            let ctx = problem.group_context.get(&g.id).copied().unwrap_or(0);
            m.entry((g.tile_type, ctx)).or_default().push(g.id);
        }
        m
    } else {
        HashMap::new()
    };

    // --- Co-location lookup: group_id -> index into co_location_sets ---
    let coloc_set_of: HashMap<usize, usize> = problem.co_location_sets.iter().enumerate()
        .flat_map(|(si, set)| set.iter().map(move |&gid| (gid, si)))
        .collect();
    let group_type: HashMap<usize, TileType> = problem.groups.iter()
        .map(|g| (g.id, g.tile_type)).collect();

    let empty_tiles_by_type = |state: &PlacementState, fabric: &CgraFabric| -> HashMap<TileType, Vec<(usize, usize)>> {
        let mut emp: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
        for (r, row) in fabric.grid.iter().enumerate() {
            for (c, &ty) in row.iter().enumerate() {
                if !state.is_occupied(r, c) {
                    emp.entry(ty).or_default().push((r, c));
                }
            }
        }
        emp
    };

    let mut_pos = if config.fixed_fabric { vec![] } else { mutable_positions(&fabric) };
    // SA parameters
    let n_groups = problem.groups.len();
    let t_init = (current_cost * 0.1).max(10.0);
    let inner_iters = (n_groups * 4).max(50);

    let mut temperature = t_init;
    let mut cost_history: Vec<(usize, f64)> = Vec::new();
    cost_history.push((0, current_cost));

    let mut total_iters: usize = 0;
    let mut accepted: usize = 0;
    let mut rejected: usize = 0;

    println!("=== Simulated Annealing Placer (incremental + biased) ===");
    println!("Groups: {}, Connections: {}, Clusters: {}",
        n_groups, problem.connections.len(), problem.num_clusters());
    println!("Fabric: {}x{}, mutable positions: {}",
        problem.fabric.rows(), problem.fabric.cols(), mut_pos.len());
    {
        let init_wl: u32 = per_cluster_wl.iter().sum();
        let init_max_c: u32 = cmaps.iter().map(|c| c.max_congestion()).max().unwrap_or(0);
        let init_tot_c: u32 = cmaps.iter().map(|c| c.total_congestion()).sum();
        let init_clinks: usize = cmaps.iter().map(|c| c.congested_link_count()).sum();
        println!("Initial cost: {:.1} (WL={}, MaxCong={}, TotalCong={}, CongLinks={})",
            current_cost, init_wl, init_max_c, init_tot_c, init_clinks);
    }
    let iter_budget = iteration_budget(config);
    println!("T_init={:.2}, T_min={:.4}, inner_iters={}, max_proposals={}",
        t_init, config.t_min, inner_iters, iter_budget);
    let mut outer = 0;
    while total_iters < iter_budget && n_groups > 0 {
        let frac = total_iters as f64 / iter_budget as f64;
        temperature = t_init * (config.t_min / t_init).powf(frac);

        let mut outer_accepted = 0;
        for _ in 0..inner_iters.min(iter_budget - total_iters) {
            total_iters += 1;

            let move_kind = rng.gen_range(0..100);

            if move_kind < 20 && !mut_pos.is_empty() {
                // FULL SWAP: swap tile types + occupants at two non-IO positions
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];

                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                if ty_a == ty_b { continue; }

                let g_a = state.group_at(ra, ca);
                let g_b = state.group_at(rb, cb);

                if multi_ctx {
                    let after_a: Vec<usize> = state.groups_at(ra, ca).iter()
                        .filter(|&&gid| g_a.map_or(true, |ga| gid != ga))
                        .chain(g_b.iter())
                        .copied().collect();
                    let after_b: Vec<usize> = state.groups_at(rb, cb).iter()
                        .filter(|&&gid| g_b.map_or(true, |gb| gid != gb))
                        .chain(g_a.iter())
                        .copied().collect();
                    let ok = [&after_a, &after_b].iter().all(|gs| {
                        gs.iter().all(|&gid| {
                            let ctx = problem.group_context.get(&gid).copied().unwrap_or(0);
                            let others: Vec<usize> = gs.iter().filter(|&&g| g != gid).copied().collect();
                            !ctx_blocked_at(&others, ctx, &problem.group_context, &problem.blocked_contexts)
                        })
                    });
                    if !ok { continue; }
                }

                // Collect affected groups
                let mut moved: Vec<usize> = Vec::new();
                if let Some(ga) = g_a { moved.push(ga); }
                if let Some(gb) = g_b { moved.push(gb); }
                let aff = affected_conns(&moved, &conns_for_group);

                // Unroute affected connections
                unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                // Apply move
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;
                if let Some(ga) = g_a { state.remove(ga); }
                if let Some(gb) = g_b { state.remove(gb); }
                if let Some(ga) = g_a { state.place(ga, rb, cb); }
                if let Some(gb) = g_b { state.place(gb, ra, ca); }

                // Re-route affected connections
                route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                let new_cost = cost_from_clusters(&cmaps, &per_cluster_wl);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    // Update per-group wirelength for affected groups
                    for &g in &moved {
                        group_wl.insert(g, 0);
                    }
                    for &ci in &aff {
                        let conn = &problem.connections[ci];
                        if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                            let d = manhattan(r1,c1,r2,c2) * conn.weight;
                            *group_wl.entry(conn.src).or_insert(0) += d;
                            *group_wl.entry(conn.dst).or_insert(0) += d;
                        }
                    }
                    accepted += 1;
                    outer_accepted += 1;
                } else {
                    // Undo: unroute new, undo move, re-route old
                    unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    if let Some(ga) = g_a { state.remove(ga); }
                    if let Some(gb) = g_b { state.remove(gb); }
                    if let Some(ga) = g_a { state.place(ga, ra, ca); }
                    if let Some(gb) = g_b { state.place(gb, rb, cb); }

                    route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    rejected += 1;
                }
            } else if move_kind < 70 {
                // PLACEMENT SWAP: two same-type groups (same context for multi-ctx)
                let (g1, g2) = if multi_ctx {
                    let mut keys: Vec<&(TileType, usize)> = groups_by_type_ctx.keys()
                        .filter(|k| groups_by_type_ctx[k].len() >= 2)
                        .collect();
                    keys.sort_by_key(|k| (k.0 as usize, k.1));
                    if keys.is_empty() { continue; }
                    let key = keys[rng.gen_range(0..keys.len())];
                    let gs = &groups_by_type_ctx[key];
                    let a = biased_pick_group(&group_wl, gs, &mut rng);
                    let b = gs[rng.gen_range(0..gs.len())];
                    (a, b)
                } else {
                    let mut types_with_multiple: Vec<TileType> = groups_by_type.iter()
                        .filter(|(_, gs)| gs.len() >= 2)
                        .map(|(&ty, _)| ty)
                        .collect();
                    types_with_multiple.sort_by_key(|t| *t as usize);
                    if types_with_multiple.is_empty() { continue; }
                    let ty = types_with_multiple[rng.gen_range(0..types_with_multiple.len())];
                    let gs = &groups_by_type[&ty];
                    let a = biased_pick_group(&group_wl, gs, &mut rng);
                    let b = gs[rng.gen_range(0..gs.len())];
                    (a, b)
                };
                if g1 == g2 { continue; }

                // Collect full co-location sets to swap together.
                let set1: Vec<usize> = coloc_set_of.get(&g1)
                    .map_or(vec![g1], |&si| problem.co_location_sets[si].clone());
                let set2: Vec<usize> = coloc_set_of.get(&g2)
                    .map_or(vec![g2], |&si| problem.co_location_sets[si].clone());

                if multi_ctx {
                    // Check the swap won't create context conflicts
                    // (including blocked_contexts from cross-context edges).
                    let p1 = state.pos[&g1];
                    let p2 = state.pos[&g2];
                    let ok = [(&set1, &set2, p1), (&set2, &set1, p2)].iter().all(
                        |(leaving, arriving, pos)| {
                            let staying: Vec<usize> = state.groups_at(pos.0, pos.1).iter()
                                .filter(|&&gid| !leaving.contains(&gid))
                                .copied().collect();
                            let after: Vec<usize> = staying.iter().chain(arriving.iter()).copied().collect();
                            after.iter().all(|&gid| {
                                let ctx = problem.group_context.get(&gid).copied().unwrap_or(0);
                                let others: Vec<usize> = after.iter().filter(|&&g| g != gid).copied().collect();
                                !ctx_blocked_at(&others, ctx, &problem.group_context, &problem.blocked_contexts)
                            })
                        },
                    );
                    if !ok { continue; }
                }

                let mut moved: Vec<usize> = Vec::new();
                moved.extend(&set1);
                moved.extend(&set2);
                let aff = affected_conns(&moved, &conns_for_group);

                unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                // Swap the two anchor groups; move their co-location partners too.
                let p1 = state.pos[&g1];
                let p2 = state.pos[&g2];
                for &gid in &set1 { state.remove(gid); }
                for &gid in &set2 { state.remove(gid); }
                for &gid in &set1 { state.place(gid, p2.0, p2.1); }
                for &gid in &set2 { state.place(gid, p1.0, p1.1); }

                route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                let new_cost = cost_from_clusters(&cmaps, &per_cluster_wl);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    for &g in &moved {
                        group_wl.insert(g, 0);
                    }
                    for &ci in &aff {
                        let conn = &problem.connections[ci];
                        if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                            let d = manhattan(r1,c1,r2,c2) * conn.weight;
                            *group_wl.entry(conn.src).or_insert(0) += d;
                            *group_wl.entry(conn.dst).or_insert(0) += d;
                        }
                    }
                    accepted += 1;
                    outer_accepted += 1;
                } else {
                    unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                    for &gid in &set1 { state.remove(gid); }
                    for &gid in &set2 { state.remove(gid); }
                    for &gid in &set1 { state.place(gid, p1.0, p1.1); }
                    for &gid in &set2 { state.place(gid, p2.0, p2.1); }
                    route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                    rejected += 1;
                }
            } else {
                // MOVE TO AVAILABLE: move a group (+ co-location partners) to a
                // tile that has no context conflict.
                if multi_ctx {
                    let all_gs: Vec<usize> = problem.groups.iter().map(|g| g.id).collect();
                    let g = biased_pick_group(&group_wl, &all_gs, &mut rng);
                    let coloc: Vec<usize> = coloc_set_of.get(&g)
                        .map_or(vec![g], |&si| problem.co_location_sets[si].clone());
                    let coloc_all_ctxs: HashSet<usize> = coloc.iter()
                        .flat_map(|&gid| {
                            let mut v: Vec<usize> = Vec::new();
                            if let Some(&c) = problem.group_context.get(&gid) { v.push(c); }
                            if let Some(bc) = problem.blocked_contexts.get(&gid) { v.extend(bc); }
                            v
                        }).collect();
                    let ty = group_type[&g];
                    let tiles = problem.fabric.tiles_of_type(ty);
                    let avail: Vec<(usize, usize)> = tiles.into_iter().filter(|&(r, c)| {
                        let there: Vec<usize> = state.groups_at(r, c).iter()
                            .filter(|&&gid| !coloc.contains(&gid))
                            .copied().collect();
                        let occupied = all_blocked_ctxs_at(&there, &problem.group_context, &problem.blocked_contexts);
                        coloc_all_ctxs.iter().all(|ctx| !occupied.contains(ctx))
                            && coloc.iter().all(|&gid| {
                                let ctx = problem.group_context.get(&gid).copied().unwrap_or(0);
                                !ctx_blocked_at(&there, ctx, &problem.group_context, &problem.blocked_contexts)
                            })
                    }).collect();
                    if avail.is_empty() { continue; }
                    let new_pos = avail[rng.gen_range(0..avail.len())];
                    let old_pos = state.pos[&g];

                    let aff = affected_conns(&coloc, &conns_for_group);
                    unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    for &gid in &coloc { state.place(gid, new_pos.0, new_pos.1); }

                    route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    let new_cost = cost_from_clusters(&cmaps, &per_cluster_wl);
                    let delta = new_cost - current_cost;

                    if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                        current_cost = new_cost;
                        for &g in &coloc { group_wl.insert(g, 0); }
                        for &ci in &aff {
                            let conn = &problem.connections[ci];
                            if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                                let d = manhattan(r1,c1,r2,c2) * conn.weight;
                                *group_wl.entry(conn.src).or_insert(0) += d;
                                *group_wl.entry(conn.dst).or_insert(0) += d;
                            }
                        }
                        accepted += 1;
                        outer_accepted += 1;
                    } else {
                        unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                        for &gid in &coloc { state.place(gid, old_pos.0, old_pos.1); }
                        route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                        rejected += 1;
                    }
                } else {
                    // Single-context: original move-to-empty logic
                    let empties = empty_tiles_by_type(&state, &fabric);
                    let mut types_with_empties: Vec<TileType> = groups_by_type.iter()
                        .filter(|(&ty, _)| empties.get(&ty).map_or(false, |e| !e.is_empty()))
                        .map(|(&ty, _)| ty)
                        .collect();
                    types_with_empties.sort_by_key(|t| *t as usize);

                    if types_with_empties.is_empty() { continue; }

                    let ty = types_with_empties[rng.gen_range(0..types_with_empties.len())];
                    let gs = &groups_by_type[&ty];
                    let g = biased_pick_group(&group_wl, gs, &mut rng);
                    let empty_list = &empties[&ty];
                    let new_pos = empty_list[rng.gen_range(0..empty_list.len())];
                    let old_pos = state.pos[&g];

                    let moved = [g];
                    let aff = affected_conns(&moved, &conns_for_group);

                    unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    state.place(g, new_pos.0, new_pos.1);

                    route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);

                    let new_cost = cost_from_clusters(&cmaps, &per_cluster_wl);
                    let delta = new_cost - current_cost;

                    if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                        current_cost = new_cost;
                        for &g in &moved {
                            group_wl.insert(g, 0);
                        }
                        for &ci in &aff {
                            let conn = &problem.connections[ci];
                            if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                                let d = manhattan(r1,c1,r2,c2) * conn.weight;
                                *group_wl.entry(conn.src).or_insert(0) += d;
                                *group_wl.entry(conn.dst).or_insert(0) += d;
                            }
                        }
                        accepted += 1;
                        outer_accepted += 1;
                    } else {
                        unroute_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                        state.place(g, old_pos.0, old_pos.1);
                        route_conns_clustered(&mut cmaps, &mut per_cluster_wl, &aff, &conn_to_clusters, &problem.connections, &state);
                        rejected += 1;
                    }
                }
            }

            // Track best
            if current_cost < best_cost {
                best_state = state.clone();
                best_cost = current_cost;
                best_fabric = fabric.clone();
                _best_cmaps = cmaps.clone();
                _best_wls = per_cluster_wl.clone();
            }

            // Periodic verification in debug builds
            #[cfg(debug_assertions)]
            if total_iters % 5000 == 0 {
                local_problem.fabric = fabric.clone();
                let (verify_cost, _) = compute_cost(&local_problem, &state);
                assert!(
                    (verify_cost - current_cost).abs() < 1.0,
                    "Incremental cost drift: incremental={:.1}, full={:.1}, iter={}",
                    current_cost, verify_cost, total_iters
                );
            }
        }

        cost_history.push((total_iters, current_cost));

        if outer % 100 == 0 {
            let rate = if accepted + rejected > 0 {
                accepted as f64 / (accepted + rejected) as f64
            } else {
                0.0
            };
            println!("  Outer {}: T={:.4}, cost={:.1}, best={:.1}, accept_rate={:.3}",
                outer, temperature, current_cost, best_cost, rate);
        }
        outer += 1;

        if outer > 200 && outer_accepted == 0 {
            println!("  Frozen at outer iteration {} (no accepts in inner loop)", outer);
            break;
        }
    }

    // Final verification with full cost computation
    local_problem.fabric = best_fabric.clone();
    let (verify_cost, final_breakdown) = compute_cost(&local_problem, &best_state);

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Placement Result ({:.2}s, {:.0} iter/s) ===", elapsed, total_iters as f64 / elapsed);
    println!("Total iterations: {}", total_iters);
    println!("Accepted: {}, Rejected: {}", accepted, rejected);
    println!("Final cost: {:.1} (verified: {:.1})", best_cost, verify_cost);
    println!("  Wirelength:      {}", final_breakdown.total_wirelength);
    println!("  Total congestion: {}", final_breakdown.total_congestion);
    println!("  Max congestion:   {}", final_breakdown.max_congestion);
    println!("  Congested links:  {}", final_breakdown.congested_links);

    PlacementResult {
        initial_state,
        initial_cost,
        state: best_state,
        cost: best_cost,
        total_wirelength: final_breakdown.total_wirelength,
        total_congestion: final_breakdown.total_congestion,
        max_congestion: final_breakdown.max_congestion,
        congested_links: final_breakdown.congested_links,
        cost_history,
        final_fabric: Some(best_fabric),
    }
}

// ============================================================================
// CO-OPTIMIZATION: JOINTLY OPTIMIZE FABRIC LAYOUT + PLACEMENT
// ============================================================================

/// Result of co-optimization: includes the optimized fabric.
#[derive(Clone, Debug)]
pub struct CoOptResult {
    pub initial_fabric: CgraFabric,
    pub final_fabric: CgraFabric,
    pub placement: PlacementResult,
}

/// Verify every placed group sits on a tile of matching type.
fn assert_placement_legal(fabric: &CgraFabric, state: &PlacementState, groups: &[GroupInfo]) {
    for g in groups {
        if let Some(&(r, c)) = state.pos.get(&g.id) {
            let tile_ty = fabric.tile_type_at(r, c);
            assert_eq!(
                g.tile_type, tile_ty,
                "Group {} (type {:?}) placed on tile ({},{}) of type {:?}",
                g.id, g.tile_type, r, c, tile_ty
            );
        }
    }
}

/// Returns non-IO positions that participate in full swaps.
fn mutable_positions(fabric: &CgraFabric) -> Vec<(usize, usize)> {
    let rows = fabric.rows();
    let cols = fabric.cols();
    (0..rows)
        .flat_map(|r| (0..cols).map(move |c| (r, c)))
        .filter(|&(r, c)| fabric.grid[r][c] != TileType::Reserved)
        .collect()
}

/// Co-optimize fabric layout and placement jointly via two move types:
///
/// 1. **Full swap**: pick two non-IO positions, swap their tile types AND
///    occupants together. Always legal -- the group travels with its type.
///    This changes the fabric layout.
///
/// 2. **Placement swap**: pick two groups of the same tile type, swap their
///    positions. Tile types unchanged. This optimizes placement within a
///    fixed layout.
pub fn anneal_co_optimize(
    problem: &PlacementProblem,
    config: &AnnealConfig,
) -> CoOptResult {
    assert!(config.fixed_positions.is_empty(), "fixed endpoints require anneal_with_config on a fixed fabric");
    let weighted;
    let problem = if std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some() {
        eprintln!("Trace-volume placement: congestion/cost use whole-trace tile loads (zero-data control edges have weight 1), not simultaneous rates or VC utilization; renderings retain logical channel counts.");
        weighted = volume_weighted_problem(problem).expect("invalid trace-volume objective");
        &weighted
    } else { problem };
    if problem.fabric.chiplets.is_some() || problem.groups.iter().any(|g| g.chiplet_placement.is_some()) {
        return CoOptResult { initial_fabric: problem.fabric.clone(), final_fabric: problem.fabric.clone(),
            placement: chiplet_placer::anneal(problem, config) };
    }
    let start_time = std::time::Instant::now();
    let mut rng = placer_rng();

    let initial_fabric = problem.fabric.clone();
    let mut fabric = problem.fabric.clone();
    let mut problem = problem.clone();

    let mut state = initial_placement(&problem);
    let (mut current_cost, breakdown) = compute_cost(&problem, &state);

    let initial_state = state.clone();
    let initial_cost = current_cost;
    let mut best_state = state.clone();
    let mut best_fabric = fabric.clone();
    let mut best_cost = current_cost;

    let mut_pos = mutable_positions(&fabric);

    let n_groups = problem.groups.len();
    let t_init = (current_cost * 0.1).max(10.0);
    let inner_iters = (n_groups * 4).max(50);

    let mut temperature = t_init;
    let mut cost_history: Vec<(usize, f64)> = Vec::new();
    cost_history.push((0, current_cost));

    let mut total_iters: usize = 0;
    let mut accepted: usize = 0;
    let mut rejected: usize = 0;
    let mut full_swaps_accepted: usize = 0;
    let mut placement_swaps_accepted: usize = 0;

    println!("=== Co-Optimization: Fabric Layout + Placement ===");
    println!("Groups: {}, Connections: {}", n_groups, problem.connections.len());
    println!("Fabric: {}x{}, mutable positions: {}",
        fabric.rows(), fabric.cols(), mut_pos.len());
    println!("Initial cost: {:.1} (WL={}, Cong={}, MaxCong={})",
        current_cost, breakdown.total_wirelength, breakdown.total_congestion, breakdown.max_congestion);

    let groups_by_type: HashMap<TileType, Vec<usize>> = {
        let mut m: HashMap<TileType, Vec<usize>> = HashMap::new();
        for g in &problem.groups { m.entry(g.tile_type).or_default().push(g.id); }
        m
    };

    assert_placement_legal(&fabric, &state, &problem.groups);

    let iter_budget = iteration_budget(config);
    let mut outer = 0;
    while total_iters < iter_budget {
        temperature = t_init * (config.t_min / t_init).powf(total_iters as f64 / iter_budget as f64);
        outer += 1;
        let mut outer_accepted = 0;
        for _ in 0..inner_iters.min(iter_budget - total_iters) {
            total_iters += 1;
            let move_kind = rng.gen_range(0..100);

            if move_kind < 40 {
                // FULL SWAP: swap tile type + occupant at two non-IO positions
                // Always legal: group travels with its tile type.
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];

                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                let g_a = state.group_at(ra, ca);
                let g_b = state.group_at(rb, cb);

                if ty_a == ty_b && g_a == g_b { continue; }

                // Apply: clear both cells, then set swapped values
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;
                problem.fabric = fabric.clone();

                if let Some(ga) = g_a { state.remove(ga); }
                if let Some(gb) = g_b { state.remove(gb); }
                if let Some(ga) = g_a { state.place(ga, rb, cb); }
                if let Some(gb) = g_b { state.place(gb, ra, ca); }

                let (new_cost, _) = compute_cost(&problem, &state);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    accepted += 1;
                    outer_accepted += 1;
                    full_swaps_accepted += 1;
                } else {
                    // Undo: restore tile types
                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    problem.fabric = fabric.clone();

                    if let Some(ga) = g_a { state.remove(ga); }
                    if let Some(gb) = g_b { state.remove(gb); }
                    if let Some(ga) = g_a { state.place(ga, ra, ca); }
                    if let Some(gb) = g_b { state.place(gb, rb, cb); }

                    rejected += 1;
                }
            } else {
                // PLACEMENT SWAP: swap two groups of the same type (fabric unchanged)
                let mut types_with_multiple: Vec<TileType> = groups_by_type.iter()
                    .filter(|(_, gs)| gs.len() >= 2)
                    .map(|(&ty, _)| ty)
                    .collect();
                    types_with_multiple.sort_by_key(|t| *t as usize);
                if types_with_multiple.is_empty() { continue; }

                let ty = types_with_multiple[rng.gen_range(0..types_with_multiple.len())];
                let gs = &groups_by_type[&ty];
                let i = rng.gen_range(0..gs.len());
                let j = rng.gen_range(0..gs.len());
                if i == j { continue; }

                state.swap(gs[i], gs[j]);
                let (new_cost, _) = compute_cost(&problem, &state);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    accepted += 1;
                    outer_accepted += 1;
                    placement_swaps_accepted += 1;
                } else {
                    state.swap(gs[i], gs[j]);
                    rejected += 1;
                }
            }

            // Verify legality after every move (debug only)
            #[cfg(debug_assertions)]
            {
                for g in &problem.groups {
                    if let Some(&(r, c)) = state.pos.get(&g.id) {
                        let tile_ty = fabric.grid[r][c];
                        if g.tile_type != tile_ty {
                            // Check if pos and occupied are consistent
                            let occ = state.occupied.get(&(r, c));
                            panic!(
                                "ILLEGAL after iter {}, move_kind={}:\n  \
                                 group {} ({:?}) at ({},{}) on {:?} tile\n  \
                                 occupied({},{})={:?}\n  \
                                 pos entries: {:?}",
                                total_iters, move_kind, g.id, g.tile_type, r, c, tile_ty,
                                r, c, occ,
                                state.pos.iter().filter(|(_,&p)| p == (r,c)).collect::<Vec<_>>()
                            );
                        }
                    }
                }
            }

            if current_cost < best_cost {
                best_state = state.clone();
                best_fabric = fabric.clone();
                best_cost = current_cost;
            }
        }

        temperature *= config.cooling;
        cost_history.push((total_iters, current_cost));

        if outer % 100 == 0 {
            let rate = if accepted + rejected > 0 {
                accepted as f64 / (accepted + rejected) as f64
            } else { 0.0 };
            println!("  Outer {}: T={:.4}, cost={:.1}, best={:.1}, accept={:.3}, full_swaps={}, place_swaps={}",
                outer, temperature, current_cost, best_cost, rate,
                full_swaps_accepted, placement_swaps_accepted);
        }

        if outer > 200 && outer_accepted == 0 {
            println!("  Frozen at outer {}", outer);
            break;
        }
    }

    // Verify legality of best solution
    problem.fabric = best_fabric.clone();
    assert_placement_legal(&best_fabric, &best_state, &problem.groups);

    let (_, final_breakdown) = compute_cost(&problem, &best_state);

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Co-Optimization Result ({:.2}s) ===", elapsed);
    println!("Total iterations: {}", total_iters);
    println!("Full swaps accepted: {}, Placement swaps accepted: {}",
        full_swaps_accepted, placement_swaps_accepted);
    println!("Final cost: {:.1}", best_cost);
    println!("  Wirelength:      {}", final_breakdown.total_wirelength);
    println!("  Total congestion: {}", final_breakdown.total_congestion);
    println!("  Max congestion:   {}", final_breakdown.max_congestion);
    println!("  Congested links:  {}", final_breakdown.congested_links);

    println!("\nInitial fabric:");
    print!("{}", initial_fabric);
    println!("Optimized fabric:");
    print!("{}", best_fabric);

    CoOptResult {
        initial_fabric,
        final_fabric: best_fabric.clone(),
        placement: PlacementResult {
            initial_state,
            initial_cost,
            state: best_state,
            cost: best_cost,
            total_wirelength: final_breakdown.total_wirelength,
            total_congestion: final_breakdown.total_congestion,
            max_congestion: final_breakdown.max_congestion,
            congested_links: final_breakdown.congested_links,
            cost_history,
            final_fabric: Some(best_fabric),
        },
    }
}

// ============================================================================
// MULTI-PROGRAM CO-OPTIMIZATION
// ============================================================================

pub struct MultiCoOptResult {
    pub initial_fabric: CgraFabric,
    pub final_fabric: CgraFabric,
    pub per_program: Vec<(f64, f64)>,
    pub states: Vec<PlacementState>,
    pub cost_history: Vec<(usize, f64)>,
}

/// Co-optimize a shared fabric layout across multiple programs that
/// run independently on the same hardware.
///
/// Two move types:
/// - **Fabric swap**: swap tile types (and any occupant) at two positions.
///   Applied to ALL programs' placement states simultaneously.
/// - **Placement swap**: swap two groups of the same type within ONE program.
///   Only affects that program's cost.
///
/// Cost = sum of per-program placement costs.
pub fn multi_program_co_optimize(
    fabric: &CgraFabric,
    programs: &[PlacementProblem],
    config: &AnnealConfig,
) -> MultiCoOptResult {
    if fabric.chiplets.is_some() || programs.iter().any(|p| p.groups.iter().any(|g| g.chiplet_placement.is_some())) {
        let results: Vec<_> = programs.iter().map(|p| {
            let mut p = p.clone(); p.fabric = fabric.clone();
            chiplet_placer::anneal(&p, config)
        }).collect();
        return MultiCoOptResult { initial_fabric: fabric.clone(), final_fabric: fabric.clone(),
            per_program: results.iter().map(|r| (r.initial_cost, r.cost)).collect(),
            states: results.iter().map(|r| r.state.clone()).collect(),
            cost_history: vec![(0, results.iter().map(|r| r.initial_cost).sum()),
                (1, results.iter().map(|r| r.cost).sum())] };
    }
    let start_time = std::time::Instant::now();
    let mut rng = placer_rng();

    let initial_fabric = fabric.clone();
    let mut fabric = fabric.clone();
    let n_progs = programs.len();

    let mut problems: Vec<PlacementProblem> = programs.to_vec();
    for p in &mut problems { p.fabric = fabric.clone(); }

    let mut states: Vec<PlacementState> = problems.iter()
        .map(|p| initial_placement(p))
        .collect();

    let initial_costs: Vec<f64> = (0..n_progs)
        .map(|i| compute_cost(&problems[i], &states[i]).0)
        .collect();
    let mut current_costs = initial_costs.clone();
    let mut current_total: f64 = current_costs.iter().sum();
    let initial_total = current_total;

    let mut best_total = current_total;
    let mut best_fabric = fabric.clone();
    let mut best_states = states.clone();
    let mut best_costs = current_costs.clone();

    let mut_pos = mutable_positions(&fabric);

    let n_groups_total: usize = problems.iter().map(|p| p.groups.len()).sum();
    let inner_iters = (n_groups_total * 2).max(100);

    let groups_by_type: Vec<HashMap<TileType, Vec<usize>>> = problems.iter()
        .map(|p| {
            let mut m: HashMap<TileType, Vec<usize>> = HashMap::new();
            for g in &p.groups { m.entry(g.tile_type).or_default().push(g.id); }
            m
        })
        .collect();

    let mut cost_history: Vec<(usize, f64)> = vec![(0, current_total)];
    let mut total_iters: usize = 0;
    let mut fabric_swaps = 0usize;
    let mut place_swaps = 0usize;

    println!("=== Multi-Program Fabric Co-Optimization ===");
    println!("Programs: {}, Total groups: {}, Mutable positions: {}",
        n_progs, n_groups_total, mut_pos.len());
    for (i, c) in initial_costs.iter().enumerate() {
        println!("  Program {}: {} groups, {} connections, cost={:.0}",
            i, problems[i].groups.len(), problems[i].connections.len(), c);
    }
    println!("Initial combined cost: {:.0}", initial_total);

    let t_init = (current_total * 0.05).max(10.0);

    let iter_budget = iteration_budget(config);
    loop {
        if total_iters >= iter_budget { break; }
        let frac = total_iters as f64 / iter_budget as f64;
        let temperature = t_init * (0.01_f64 / t_init).powf(frac);

        for _ in 0..inner_iters.min(iter_budget - total_iters) {
            total_iters += 1;
            let move_kind = rng.gen_range(0..100);

            if move_kind < 40 && !mut_pos.is_empty() {
                // FABRIC SWAP: swap tile types + occupants at two positions
                // across ALL programs
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];
                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                if ty_a == ty_b { continue; }

                // Apply fabric swap
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;

                // For each program, move occupants with their tile types
                let mut old_occupants: Vec<(Option<usize>, Option<usize>)> = Vec::with_capacity(n_progs);
                for i in 0..n_progs {
                    let g_a = states[i].group_at(ra, ca);
                    let g_b = states[i].group_at(rb, cb);
                    old_occupants.push((g_a, g_b));

                    if let Some(ga) = g_a { states[i].remove(ga); }
                    if let Some(gb) = g_b { states[i].remove(gb); }
                    if let Some(ga) = g_a { states[i].place(ga, rb, cb); }
                    if let Some(gb) = g_b { states[i].place(gb, ra, ca); }
                    problems[i].fabric = fabric.clone();
                }

                let new_costs: Vec<f64> = (0..n_progs)
                    .map(|i| compute_cost(&problems[i], &states[i]).0)
                    .collect();
                let new_total: f64 = new_costs.iter().sum();
                let delta = new_total - current_total;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_costs = new_costs;
                    current_total = new_total;
                    fabric_swaps += 1;
                } else {
                    // Undo
                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    for i in 0..n_progs {
                        let (g_a, g_b) = old_occupants[i];
                        if let Some(ga) = g_a { states[i].remove(ga); }
                        if let Some(gb) = g_b { states[i].remove(gb); }
                        if let Some(ga) = g_a { states[i].place(ga, ra, ca); }
                        if let Some(gb) = g_b { states[i].place(gb, rb, cb); }
                        problems[i].fabric = fabric.clone();
                    }
                }
            } else {
                // PLACEMENT SWAP: pick one program, swap two same-type groups
                let prog_idx = rng.gen_range(0..n_progs);
                let gbt = &groups_by_type[prog_idx];
                let mut types_multi: Vec<TileType> = gbt.iter()
                    .filter(|(_, gs)| gs.len() >= 2)
                    .map(|(&ty, _)| ty)
                    .collect();
                    types_multi.sort_by_key(|t| *t as usize);
                if types_multi.is_empty() { continue; }

                let ty = types_multi[rng.gen_range(0..types_multi.len())];
                let gs = &gbt[&ty];
                let i = rng.gen_range(0..gs.len());
                let j = rng.gen_range(0..gs.len());
                if i == j { continue; }

                states[prog_idx].swap(gs[i], gs[j]);
                let new_cost = compute_cost(&problems[prog_idx], &states[prog_idx]).0;
                let delta = new_cost - current_costs[prog_idx];

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_total += delta;
                    current_costs[prog_idx] = new_cost;
                    place_swaps += 1;
                } else {
                    states[prog_idx].swap(gs[i], gs[j]);
                }
            }

            if current_total < best_total {
                best_total = current_total;
                best_fabric = fabric.clone();
                best_states = states.clone();
                best_costs = current_costs.clone();
            }
        }

        cost_history.push((total_iters, current_total));

        if total_iters % 500_000 < inner_iters {
            let elapsed = start_time.elapsed().as_secs_f64();
            println!("  {:.0}s | iter {:>8} | best {:.0} | cur {:.0} | fab_swaps {} | place_swaps {}",
                elapsed, total_iters, best_total, current_total, fabric_swaps, place_swaps);
        }
    }

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Multi-Program Co-Opt Result ({:.1}s, {} iters) ===", elapsed, total_iters);
    println!("Improvement: {:.0} -> {:.0} ({:.1}% reduction)",
        initial_total, best_total, (1.0 - best_total / initial_total) * 100.0);
    for (i, (&ic, &fc)) in initial_costs.iter().zip(best_costs.iter()).enumerate() {
        println!("  Program {}: {:.0} -> {:.0}", i, ic, fc);
    }
    println!("Fabric swaps accepted: {}, Placement swaps accepted: {}", fabric_swaps, place_swaps);

    println!("\nOptimized fabric:");
    print!("{}", best_fabric);

    MultiCoOptResult {
        initial_fabric,
        final_fabric: best_fabric,
        per_program: initial_costs.into_iter().zip(best_costs.into_iter()).collect(),
        states: best_states,
        cost_history,
    }
}

// ============================================================================
// VISUALIZATION
// ============================================================================

impl PlacementResult {
    /// Print an ASCII grid showing group placement on the fabric.
    pub fn print_ascii(&self, fabric: &CgraFabric, _groups: &[GroupInfo]) {
        println!("\n=== Placement Grid ===");
        // Header
        print!("     ");
        for c in 0..fabric.cols() {
            print!("{:>6}", format!("c{}", c));
        }
        println!();

        for r in 0..fabric.rows() {
            print!("r{:<3} ", r);
            for c in 0..fabric.cols() {
                let tile_ty = fabric.tile_type_at(r, c);
                let groups = self.state.groups_at(r, c);
                if groups.len() > 1 {
                    let ids: Vec<String> = groups.iter().map(|g| format!("{}", g)).collect();
                    print!("{:>2}{:<4}", tile_ty.short_name(), ids.join(","));
                } else if let Some(&gid) = groups.first() {
                    print!("{:>3}{:<3}", tile_ty.short_name(), format!("g{}", gid));
                } else {
                    print!("{:>4}  ", format!("[{}]", tile_ty.short_name()));
                }
            }
            println!();
        }
    }

    /// Print the congestion heatmap for each cluster.
    pub fn print_congestion_heatmap(&self, problem: &PlacementProblem) {
        if std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some() {
            println!("Heatmap units: logical channel counts; optimization cost uses whole-trace tile volume.");
        }
        let conns_per_cluster = problem.connections_per_cluster();
        let nc = conns_per_cluster.len().max(1);

        for cluster_idx in 0..nc {
            println!("\n=== Congestion Heatmap (Cluster {}) ===", cluster_idx);
            let mut cmap = CongestionMap::for_fabric(&problem.fabric);
            for conn in &conns_per_cluster[cluster_idx] {
                if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                    (self.state.pos.get(&conn.src), self.state.pos.get(&conn.dst))
                {
                    cmap.route(r1, c1, r2, c2, conn.weight);
                }
            }

            // Build horizontal and vertical usage grids
            let rows = problem.fabric.rows();
            let cols = problem.fabric.cols();

            // Print with inline horizontal congestion
            print!("     ");
            for c in 0..cols {
                print!("{:>4}   ", format!("c{}", c));
            }
            println!();

            for r in 0..rows {
                // Tile row
                print!("r{:<3} ", r);
                for c in 0..cols {
                    let tile_ty = problem.fabric.tile_type_at(r, c);
                    if let Some(gid) = self.state.group_at(r, c) {
                        print!("[g{:<2}]", gid);
                    } else {
                        print!("[{:>2} ]", tile_ty.short_name());
                    }
                    // Horizontal link to the right
                    if c + 1 < cols {
                        let link = Link { r1: r, c1: c, r2: r, c2: c + 1 };
                        let rev = Link { r1: r, c1: c + 1, r2: r, c2: c };
                        let u = cmap.usage.get(&link).copied().unwrap_or(0)
                            + cmap.usage.get(&rev).copied().unwrap_or(0);
                        if u > 1 {
                            print!("-{}-", u);
                        } else if u == 1 {
                            print!("---");
                        } else {
                            print!("   ");
                        }
                    }
                }
                println!();

                // Vertical links below this row
                if r + 1 < rows {
                    print!("     ");
                    for c in 0..cols {
                        let link = Link { r1: r, c1: c, r2: r + 1, c2: c };
                        let rev = Link { r1: r + 1, c1: c, r2: r, c2: c };
                        let u = cmap.usage.get(&link).copied().unwrap_or(0)
                            + cmap.usage.get(&rev).copied().unwrap_or(0);
                        if u > 1 {
                            print!("  {}    ", u);
                        } else if u == 1 {
                            print!("  |    ", );
                        } else {
                            print!("       ");
                        }
                    }
                    println!();
                }
            }
        }
    }

    /// Print the cost history for plotting convergence.
    /// Shows the best-so-far cost (monotone decreasing) at sampled points.
    pub fn print_cost_history(&self) {
        println!("\n=== SA Convergence (iteration, best_cost, current_cost) ===");
        let n = self.cost_history.len();
        let step = (n / 30).max(1);
        let initial = self.cost_history[0].1;
        let final_best = self.cost;
        let mut best_so_far = initial;
        for (i, &(iter, cost)) in self.cost_history.iter().enumerate() {
            if cost < best_so_far {
                best_so_far = cost;
            }
            if i % step == 0 || i == n - 1 {
                let bar_len = ((best_so_far - final_best) / (initial - final_best).max(1.0) * 40.0) as usize;
                let bar_len = 40usize.saturating_sub(bar_len);
                let bar: String = std::iter::repeat('#').take(bar_len).collect();
                println!("  {:>6} | best {:>8.0} | cur {:>8.0} | {}", iter, best_so_far, cost, bar);
            }
        }
        println!("  Improvement: {:.1} -> {:.1} ({:.1}% reduction)",
            initial, final_best,
            (1.0 - final_best / initial) * 100.0);
    }

    /// Write DOT files for initial and final placement.
    /// Produces two files: `{prefix}_initial.dot` and `{prefix}_final.dot`.
    pub fn write_dot_files(&self, prefix: &str, problem: &PlacementProblem) {
        // Machine-readable placement for the standalone, phase-selectable SVG.
        let tiles: Vec<_> = (0..problem.fabric.rows()).flat_map(|r|
            (0..problem.fabric.cols()).map(move |c| serde_json::json!({
                "row": r, "col": c, "type": problem.fabric.tile_type_at(r, c).short_name()
            }))).collect();
        let positions = |state: &PlacementState| {
            let mut groups: Vec<_> = problem.groups.iter().map(|g| {
                let p = state.pos.get(&g.id);
                serde_json::json!({"id": g.id, "row": p.map(|p| p.0),
                    "col": p.map(|p| p.1), "owner": g.chiplet_placement.map(|o|
                        serde_json::json!({"domain": o.domain, "shard": o.shard, "grid_rows": o.grid_rows, "grid_cols": o.grid_cols}))})
            }).collect();
            // Reserved carried endpoints are absent from the movable group list,
            // but every serialized connection needs a visible endpoint.
            for (&id, &(row, col)) in &state.pos {
                if !problem.groups.iter().any(|g| g.id == id) {
                    groups.push(serde_json::json!({"id": id, "row": row, "col": col,
                        "owner": null, "fixed": true}));
                }
            }
            groups.sort_by_key(|g| g["id"].as_u64());
            groups
        };
        let mut data = serde_json::json!({
            "rows": problem.fabric.rows(), "cols": problem.fabric.cols(), "tiles": tiles,
            "chiplets": problem.fabric.chiplets.as_ref().map(|t| serde_json::json!({
                "grid_x": t.grid_x, "grid_y": t.grid_y,
                "local_height": t.local_height, "local_width": t.local_width, "comm_offset": t.comm_offset, "gateway_offset":t.gateway_offset})),
            "initial": {"cost": self.initial_cost, "groups": positions(&self.initial_state)},
            "final": {"cost": self.cost, "groups": positions(&self.state)},
            "connections": problem.connections.iter().map(|e|
                serde_json::json!({"src": e.src, "dst": e.dst, "weight": e.weight,
                    "traffic_volume": e.traffic_volume})).collect::<Vec<_>>()
        });
        data["routing"] = serde_json::json!(if problem.fabric.chiplets.as_ref().is_some_and(|t| t.comm_offset.is_some()) {"local_XY_gateway_COMM_upper_XY_COMM_gateway_local_XY"} else {"flat_XY"});
        for (name,state) in [("initial",&self.initial_state),("final",&self.state)] {
            let (_,metrics)=compute_cost(problem,state);
            let mut links=Vec::new();
            for (cluster,map) in metrics.cluster_maps.iter().enumerate() {
                for (l,count) in &map.usage { links.push(serde_json::json!({
                    "cluster":cluster,"from":[l.r1,l.c1],"to":[l.r2,l.c2],"usage":count,
                    "network":if problem.fabric.chiplet_at((l.r1,l.c1))!=problem.fabric.chiplet_at((l.r2,l.c2)) {"upper"} else if l.r1.abs_diff(l.r2)+l.c1.abs_diff(l.c2)>1 {"gateway"} else {"local"}})); }
            }
            links.sort_by_key(|v| (v["cluster"].as_u64(),v["from"][0].as_u64(),v["from"][1].as_u64(),v["to"][0].as_u64(),v["to"][1].as_u64()));
            data[name]["links"]=serde_json::json!(links);
        }
        if std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some() {
            data["objective_units"] = serde_json::json!("whole-trace tile load, control floor 1; not rates or measured VC use");
            data["rendered_link_units"] = serde_json::json!("logical channel count");
        }
        let json_path = format!("{prefix}.json");
        if let Err(e) = std::fs::write(&json_path, serde_json::to_string_pretty(&data).unwrap()) {
            eprintln!("Failed to write {json_path}: {e}");
        }
        let initial_dot = Self::generate_dot(&self.initial_state, problem, self.initial_cost);
        let final_dot = Self::generate_dot(&self.state, problem, self.cost);

        let p1 = format!("{}_initial.dot", prefix);
        let p2 = format!("{}_final.dot", prefix);
        match std::fs::write(&p1, &initial_dot) {
            Ok(_) => println!("Initial placement DOT written to {}", p1),
            Err(e) => eprintln!("Failed to write {}: {}", p1, e),
        }
        match std::fs::write(&p2, &final_dot) {
            Ok(_) => println!("Final placement DOT written to {}", p2),
            Err(e) => eprintln!("Failed to write {}: {}", p2, e),
        }

        Self::render_dot_to_pdf(&p1);
        Self::render_dot_to_pdf(&p2);
    }

    fn render_dot_to_pdf(dot_path: &str) {
        // Large placement runs can render these optional PDFs afterward. Keep
        // DOT/JSON generation independent of spawning an external renderer.
        if std::env::var("HWSIM_RENDER_PLACEMENT_PDF").as_deref() == Ok("0") {
            return;
        }
        let pdf_path = dot_path.replace(".dot", ".pdf");
        match std::process::Command::new("neato")
            .args(["-n", "-Tpdf", dot_path, "-o", &pdf_path])
            .output()
        {
            Ok(out) if out.status.success() => {
                println!("Rendered {} -> {}", dot_path, pdf_path);
            }
            Ok(out) => {
                eprintln!("neato failed for {}: {}", dot_path,
                    String::from_utf8_lossy(&out.stderr));
            }
            Err(e) => {
                eprintln!("Could not run neato (is graphviz installed?): {}", e);
            }
        }
    }

    fn tile_type_color(ty: TileType) -> &'static str {
        match ty {
            TileType::IO  => "#B3D9FF",
            TileType::PMU => "#FFFFB3",
            TileType::MU  => "#B3FFB3",
            TileType::CU  => "#FFB380",
            TileType::Collective => "#C080FF",
            TileType::MMU => "#E0B3FF",
            TileType::Reserved => "#CCCCCC",
        }
    }

    fn congestion_color(usage: u32) -> &'static str {
        match usage {
            0 => "#CCCCCC",
            1 => "#888888",
            2 => "#FFD700",
            3 => "#FFA500",
            4..=5 => "#FF4500",
            _ => "#CC0000",
        }
    }

    fn generate_dot(state: &PlacementState, problem: &PlacementProblem, cost: f64) -> String {
        let fabric = &problem.fabric;
        let rows = fabric.rows();
        let cols = fabric.cols();

        let mut dot = String::new();
        dot.push_str("graph placement {\n");
        dot.push_str("  graph [pad=\"0.5\", nodesep=\"0.6\", ranksep=\"0.6\"];\n");
        dot.push_str("  node [shape=box, style=filled, fontname=\"Courier\", fontsize=10, width=0.8, height=0.5];\n");
        dot.push_str("  edge [fontname=\"Courier\", fontsize=8];\n");
        if std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some() {
            dot.push_str(&format!("  label=\"Whole-trace tile objective: {:.0}; links show logical channels (not rates)\";\n", cost));
        } else {
            dot.push_str(&format!("  label=\"Cost: {:.0}\";\n", cost));
        }
        dot.push_str("  labelloc=t; fontsize=14;\n\n");

        // Tile nodes with fixed positions (neato layout)
        for r in 0..rows {
            for c in 0..cols {
                let ty = fabric.tile_type_at(r, c);
                let node_id = format!("t_{}_{}", r, c);
                let color = Self::tile_type_color(ty);
                let groups = state.groups_at(r, c);
                let (label, penwidth) = if groups.len() > 1 {
                    let ids: Vec<String> = groups.iter().map(|g| format!("g{}", g)).collect();
                    (format!("{}\\n{}", ids.join(","), ty.short_name()), "2.0")
                } else if let Some(&gid) = groups.first() {
                    (format!("g{}\\n{}", gid, ty.short_name()), "2.0")
                } else {
                    (format!("[{}]", ty.short_name()), "0.5")
                };
                let x = c as f64 * 100.0;
                let y = r as f64 * -85.0;
                dot.push_str(&format!(
                    "  {} [label=\"{}\", fillcolor=\"{}\", penwidth={}, pos=\"{:.1},{:.1}!\"];\n",
                    node_id, label, color, penwidth, x, y
                ));
            }
        }

        // Grid edges (faint structural links)
        dot.push_str("\n  // Grid structure\n");
        for r in 0..rows {
            for c in 0..cols {
                if c + 1 < cols {
                    dot.push_str(&format!(
                        "  t_{0}_{1} -- t_{0}_{2} [color=\"#EEEEEE\", style=dotted];\n",
                        r, c, c + 1
                    ));
                }
                if r + 1 < rows {
                    dot.push_str(&format!(
                        "  t_{0}_{2} -- t_{1}_{2} [color=\"#EEEEEE\", style=dotted];\n",
                        r, r + 1, c
                    ));
                }
            }
        }

        // Route connections and track link usage for coloring
        let conns_per_cluster = problem.connections_per_cluster();
        let mut link_usage: HashMap<Link, u32> = HashMap::new();
        for cluster_conns in &conns_per_cluster {
            for conn in cluster_conns {
                if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                    (state.pos.get(&conn.src), state.pos.get(&conn.dst))
                {
                    for link in CongestionMap::for_fabric(&problem.fabric).path((r1,c1),(r2,c2)) {
                        *link_usage.entry(link).or_insert(0)+=conn.weight;
                    }
                }
            }
        }

        // Draw connection edges (group-to-group)
        dot.push_str("\n  // Connections\n");
        let mut drawn: std::collections::HashSet<(usize, usize)> = std::collections::HashSet::new();
        for conn in &problem.connections {
            let key = (conn.src.min(conn.dst), conn.src.max(conn.dst));
            if !drawn.insert(key) { continue; }
            if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                (state.pos.get(&conn.src), state.pos.get(&conn.dst))
            {
                if r1 == r2 && c1 == c2 { continue; }
                let dist = CongestionMap::for_fabric(&problem.fabric).distance(r1,c1,r2,c2);
                let color = if dist <= 1 { "#4488CC" } else if dist <= 3 { "#CC8844" } else { "#CC4444" };
                let penwidth = 0.5 + conn.weight as f64 * 0.5;
                dot.push_str(&format!(
                    "  t_{0}_{1} -- t_{2}_{3} [color=\"{4}\", penwidth={5:.1}, label=\"w{6}\"];\n",
                    r1, c1, r2, c2, color, penwidth, conn.weight
                ));
            }
        }

        // Overlay congested links as thick red edges
        dot.push_str("\n  // Congested links\n");
        for (link, &usage) in &link_usage {
            if usage > 1 {
                let color = Self::congestion_color(usage);
                let pw = 1.0 + usage as f64 * 0.8;
                dot.push_str(&format!(
                    "  t_{0}_{1} -- t_{2}_{3} [color=\"{4}\", penwidth={5:.1}, style=bold, label=\"{6}\", constraint=false];\n",
                    link.r1, link.c1, link.r2, link.c2, color, pw, usage
                ));
            }
        }

        dot.push_str("}\n");
        dot
    }

    /// Write cost history to a CSV file for external plotting.
    pub fn write_cost_csv(&self, path: &str) {
        let mut csv = String::from("iteration,cost\n");
        for &(iter, cost) in &self.cost_history {
            csv.push_str(&format!("{},{:.2}\n", iter, cost));
        }
        match std::fs::write(path, csv) {
            Ok(_) => println!("Cost history written to {}", path),
            Err(e) => eprintln!("Failed to write cost CSV: {}", e),
        }
    }
}

/// Write a compact DOT visualization of the post-port-safe-split packed
/// groups and their inter-group connections, colored by phase. Called once
/// per `run_phased_placement` run, before per-phase placement begins, so it
/// captures the auto-split fallback's output as well as declared phases.
pub fn write_group_phase_dot(
    out_path: &str,
    groups: &[GroupInfo],
    connections: &[Connection],
    group_phase: &[usize],
    phase_names: &[String],
    group_contents: &[Vec<String>],
    blocked_in_phase: &std::collections::HashMap<usize, std::collections::HashSet<usize>>,
) {
    const PALETTE: [&str; 8] = [
        "#2a78d6", "#eb6834", "#1baf7a", "#eda100",
        "#e87ba4", "#008300", "#4a3aa7", "#e34948",
    ];
    const NO_PHASE_COLOR: &str = "#CCCCCC";
    const SAME_PHASE_EDGE: &str = "#c3c2b7";
    const CROSS_PHASE_EDGE: &str = "#0b0b0b";

    fn phase_color(phase: usize) -> &'static str {
        if phase == usize::MAX {
            NO_PHASE_COLOR
        } else {
            PALETTE[phase % PALETTE.len()]
        }
    }

    fn group_phase_of(group_phase: &[usize], id: usize) -> usize {
        group_phase.get(id).copied().unwrap_or(usize::MAX)
    }

    // Every group gets its contents (e.g. "Bufferize Flatten") appended to
    // the tile-type label so a reader can tell what's actually sitting at
    // each node without hovering it.
    fn node_label(id: usize, tile_short: &str, contents: Option<&Vec<String>>) -> String {
        match contents {
            Some(kinds) if !kinds.is_empty() => {
                format!("g{id}\\n{tile_short} [{}]", kinds.join(" "))
            }
            _ => format!("g{id}\\n{tile_short}"),
        }
    }

    // Dedup connections by (src, dst), summing weights.
    let mut merged: std::collections::BTreeMap<(usize, usize), u32> =
        std::collections::BTreeMap::new();
    for c in connections {
        *merged.entry((c.src, c.dst)).or_insert(0) += c.weight;
    }

    let mut dot = String::new();
    dot.push_str("digraph groups_by_phase {\n");
    dot.push_str("  rankdir=LR;\n");
    dot.push_str("  graph [nodesep=\"0.25\", ranksep=\"0.4\", fontname=\"Courier\"];\n");
    dot.push_str("  node [shape=box, style=filled, fontname=\"Courier\", fontsize=8, width=0.35, height=0.3];\n");
    dot.push_str("  edge [fontname=\"Courier\", fontsize=8];\n\n");

    for (phase_idx, phase_name) in phase_names.iter().enumerate() {
        let color = phase_color(phase_idx);
        dot.push_str(&format!("  subgraph cluster_{phase_idx} {{\n"));
        dot.push_str(&format!("    label=\"{phase_name}\";\n"));
        dot.push_str("    style=dashed;\n");
        dot.push_str(&format!("    color=\"{color}\";\n"));
        for g in groups {
            if group_phase_of(group_phase, g.id) == phase_idx {
                let contents = group_contents.get(g.id);
                let label = node_label(g.id, g.tile_type.short_name(), contents);
                dot.push_str(&format!(
                    "    g{0} [label=\"{1}\", fillcolor=\"{2}\"];\n",
                    g.id, label, color
                ));
            }
        }
        dot.push_str("  }\n\n");
    }

    for g in groups {
        if group_phase_of(group_phase, g.id) == usize::MAX {
            let contents = group_contents.get(g.id);
            let label = node_label(g.id, g.tile_type.short_name(), contents);
            dot.push_str(&format!(
                "  g{0} [label=\"{1}\", fillcolor=\"{2}\"];\n",
                g.id, label, NO_PHASE_COLOR
            ));
        }
    }

    dot.push_str("\n  // Connections\n");
    for (&(src, dst), _weight) in &merged {
        let (color, penwidth) =
            if group_phase_of(group_phase, src) != group_phase_of(group_phase, dst) {
                (CROSS_PHASE_EDGE, 2.0)
            } else {
                (SAME_PHASE_EDGE, 0.6)
            };
        dot.push_str(&format!(
            "  g{src} -> g{dst} [color=\"{color}\", penwidth={penwidth}];\n"
        ));
    }

    dot.push_str("\n  subgraph cluster_legend {\n");
    dot.push_str("    label=\"Phases\";\n");
    dot.push_str("    style=solid;\n");
    dot.push_str("    color=\"#c3c2b7\";\n");
    let mut prev_legend_node: Option<String> = None;
    for (phase_idx, phase_name) in phase_names.iter().enumerate() {
        let node_id = format!("legend_{phase_idx}");
        let color = phase_color(phase_idx);
        dot.push_str(&format!(
            "    {node_id} [label=\"{phase_name}\", fillcolor=\"{color}\", shape=box];\n"
        ));
        if let Some(prev) = &prev_legend_node {
            dot.push_str(&format!("    {prev} -> {node_id} [style=invis];\n"));
        }
        prev_legend_node = Some(node_id);
    }
    dot.push_str("  }\n");

    dot.push_str("\n  // Phase status table\n");
    dot.push_str("  status_table [shape=plaintext, fontname=\"Courier\", fontsize=8, label=<\n");
    dot.push_str("    <TABLE BORDER=\"1\" CELLBORDER=\"1\" CELLSPACING=\"0\" CELLPADDING=\"4\">\n");
    dot.push_str("      <TR><TD PORT=\"hdr\"><B>Group</B></TD>");
    for phase_name in phase_names {
        dot.push_str(&format!("<TD><B>{}</B></TD>", phase_name));
    }
    dot.push_str("</TR>\n");

    for g in groups {
        dot.push_str(&format!("      <TR><TD><B>g{}</B></TD>", g.id));
        for (phase_idx, _) in phase_names.iter().enumerate() {
            let is_native = group_phase_of(group_phase, g.id) == phase_idx;
            let is_reserved = blocked_in_phase.get(&g.id).map_or(false, |phs| phs.contains(&phase_idx));
            let status = if is_native {
                "ACTIVE"
            } else if is_reserved {
                "RESERVED"
            } else {
                "—"
            };
            let bgcolor = if is_native {
                " BGCOLOR=\"#e8f4f8\""
            } else if is_reserved {
                " BGCOLOR=\"#fff8e8\""
            } else {
                ""
            };
            dot.push_str(&format!("<TD{bgcolor}>{status}</TD>"));
        }
        dot.push_str("</TR>\n");
    }
    dot.push_str("    </TABLE>\n");
    dot.push_str("  >];\n");

    dot.push_str("}\n");

    match std::fs::write(out_path, &dot) {
        Ok(_) => println!("Group connectivity DOT (colored by phase) written to {out_path}"),
        Err(e) => eprintln!("Failed to write {out_path}: {e}"),
    }
}

// ============================================================================
// TESTS
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chiplet_initial_placement_retains_carried_kv_endpoints_and_traffic() {
        let mut fabric = crate::compiler::passes::fabric::chiplet_fabric(2, 2, 2, 5.0);
        let anchor = fabric.tiles_of_type(TileType::IO)[0];
        fabric.grid[anchor.0][anchor.1] = TileType::Reserved;
        let groups = vec![GroupInfo { id: 0, tile_type: TileType::CU, chiplet_placement: None }];
        let problem = PlacementProblem {
            fabric, groups, connections: vec![Connection { src: 10, dst: 0, weight: 1, traffic_volume: 4097 }],
            cluster_membership: HashMap::from([(0, vec![0]), (10, vec![0])]),
            co_location_sets: vec![], group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let config = AnnealConfig { fixed_fabric: true, fixed_positions: HashMap::from([(10, anchor)]),
            max_seconds: 0.0, max_iterations: 0, ..Default::default() };
        let result = anneal_with_config(&problem, &config);
        assert_eq!(result.state.pos[&10], anchor);
        assert_eq!(result.initial_state.pos[&10], anchor);
        assert_ne!(result.state.pos[&0], anchor);
        assert_eq!(result.state.pos.len(), 2);
        assert!(result.total_wirelength > 0);
        assert!(chiplet_placer::legal(&problem, &result.state, true));
    }

    #[test]
    fn fixed_anchor_traffic_guides_movable_group_without_moving_reservations() {
        // Removing anchor traffic would report zero cost and ignore carried load.
        let groups = vec![GroupInfo { id: 0, tile_type: TileType::CU, chiplet_placement: None }];
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::Reserved, TileType::CU, TileType::CU, TileType::Reserved]]),
            groups,
            connections: vec![
                Connection { src: 10, dst: 11, weight: 100, traffic_volume: 100 },
                Connection { src: 10, dst: 0, weight: 10, traffic_volume: 10 },
            ],
            cluster_membership: HashMap::from([(0, vec![0]), (10, vec![0]), (11, vec![0])]),
            co_location_sets: vec![], group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let config = AnnealConfig {
            fixed_fabric: true, max_iterations: 1000,
            fixed_positions: HashMap::from([(10, (0, 0)), (11, (0, 3))]),
            ..Default::default()
        };
        let result = anneal_with_config(&problem, &config);
        assert_eq!(result.state.pos[&10], (0, 0));
        assert_eq!(result.state.pos[&11], (0, 3));
        assert_eq!(result.state.pos[&0], (0, 1));
        assert_eq!(result.total_wirelength, 310);
        assert_eq!(result.max_congestion, 109);
    }

    #[test]
    fn trace_volume_objective_prefers_verified_mamba_swap() {
        let f: serde_json::Value = serde_json::from_str(include_str!("fixtures/mamba_recurrence_volumes.json")).unwrap();
        let positions: Vec<Vec<usize>> = serde_json::from_value(f["positions"].clone()).unwrap();
        let edges: Vec<Vec<u64>> = serde_json::from_value(f["edges"].clone()).unwrap();
        let groups: Vec<_> = positions.iter().map(|p| GroupInfo { id:p[0], tile_type:TileType::PMU, chiplet_placement:None }).collect();
        let problem = PlacementProblem {
            fabric:CgraFabric::new(vec![vec![TileType::PMU;9];10]),
            connections:edges.iter().map(|e| Connection { src:e[0] as usize,dst:e[1] as usize,weight:e[2] as u32,traffic_volume:e[3] }).collect(),
            cluster_membership:single_cluster(&groups),groups,
            co_location_sets:vec![],group_context:HashMap::new(),blocked_contexts:HashMap::new(),
        };
        let mut before = PlacementState::new();
        for p in positions { before.place(p[0],p[1],p[2]); }
        let mut after=before.clone();
        after.pos.insert(44,before.pos[&231]);after.pos.insert(231,before.pos[&44]);
        assert!(compute_cost(&problem,&after).0 > compute_cost(&problem,&before).0,
            "default logical-channel objective rejects the measured faster swap");
        let weighted=volume_weighted_problem(&problem).unwrap();
        assert!(compute_cost(&weighted,&after).0 < compute_cost(&weighted,&before).0);
        assert_eq!(compute_cost(&weighted,&before).1.max_congestion+1,3088);
        assert_eq!(compute_cost(&weighted,&after).1.max_congestion+1,1936);
        assert!(problem.connections.iter().any(|e| e.weight as u64 != e.traffic_volume),
            "opt-in weighting must not mutate the original problem");
    }

    #[test]
    fn trace_volume_inherits_only_closed_rank15_barrier_and_rejects_stale_ids() {
        use crate::compiler::graph::{nodes, tile::SymTileDim};
        let input=ChannelID::new();let source=ChannelID::new();let output=ChannelID::new();let token=ChannelID::new();
        let producer=nodes::Flatten::new(input,source,vec![1]);let producer_id=producer.get_id();
        let buffer=nodes::Bufferize::new_inlined_streamify_with_tile_size(vec![source],vec![token],vec![token],vec![output],15,vec![],false,None,nodes::next_id(),[SymTileDim::Static(16),SymTileDim::Static(16)]);
        let graph:Vec<Box<dyn Node>>=vec![Box::new(producer),Box::new(buffer)];
        let producers=HashMap::from([(source,0),(output,1),(token,1)]);
        let mut trace=TraceVolumeFile { graph_sha256:String::new(), channels:HashMap::from([(format!("{source:?}"),TraceChannelVolume { tiles:96,producer_id })]) };
        assert_eq!(traced_channel_volume(output,&producers,&graph,&trace,&mut HashSet::new()).unwrap(),96);
        assert!(traced_channel_volume(token,&producers,&graph,&trace,&mut HashSet::new()).is_err());
        trace.channels.get_mut(&format!("{source:?}")).unwrap().producer_id+=1;
        assert!(traced_channel_volume(output,&producers,&graph,&trace,&mut HashSet::new()).unwrap_err().contains("producer mismatch"));
        trace.channels.clear();
        assert!(traced_channel_volume(output,&producers,&graph,&trace,&mut HashSet::new()).is_err());
    }

    fn make_default_fabric() -> CgraFabric {
        default_fabric()
    }

    #[test]
    fn repeated_placement_has_identical_output_and_exact_proposal_budget() {
        let groups: Vec<_> = (0..4).map(|id| GroupInfo {
            id, tile_type: TileType::CU, chiplet_placement: None,
        }).collect();
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::CU; 3]; 2]),
            connections: (0..3).map(|id| Connection {
                src: id, dst: id + 1, weight: 1, traffic_volume: 1,
            }).collect(),
            cluster_membership: single_cluster(&groups), groups,
            co_location_sets: Vec::new(), group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let config = AnnealConfig { max_iterations: 257, fixed_fabric: true, ..Default::default() };
        let first = anneal_with_config(&problem, &config);
        assert_eq!(first.cost_history.last().unwrap().0, 257);
        for _ in 0..3 {
            let again = anneal_with_config(&problem, &config);
            assert_eq!(first.state.pos, again.state.pos);
            assert_eq!(first.cost_history, again.cost_history);
            assert_eq!(first.cost, again.cost);
        }
    }

    #[test]
    fn test_synthetic_placement() {
        let fabric = make_default_fabric();
        println!("Fabric:\n{}", fabric);

        // 4 IO groups, 4 PMU groups, 4 MU groups, 4 CU groups, 2 MMU groups
        let groups: Vec<GroupInfo> = vec![
            GroupInfo { id: 0, tile_type: TileType::IO, chiplet_placement: None },
            GroupInfo { id: 1, tile_type: TileType::IO, chiplet_placement: None },
            GroupInfo { id: 2, tile_type: TileType::IO, chiplet_placement: None },
            GroupInfo { id: 3, tile_type: TileType::IO, chiplet_placement: None },
            GroupInfo { id: 4, tile_type: TileType::PMU, chiplet_placement: None },
            GroupInfo { id: 5, tile_type: TileType::PMU, chiplet_placement: None },
            GroupInfo { id: 6, tile_type: TileType::PMU, chiplet_placement: None },
            GroupInfo { id: 7, tile_type: TileType::PMU, chiplet_placement: None },
            GroupInfo { id: 8, tile_type: TileType::MU, chiplet_placement: None },
            GroupInfo { id: 9, tile_type: TileType::MU, chiplet_placement: None },
            GroupInfo { id: 10, tile_type: TileType::MU, chiplet_placement: None },
            GroupInfo { id: 11, tile_type: TileType::MU, chiplet_placement: None },
            GroupInfo { id: 12, tile_type: TileType::CU, chiplet_placement: None },
            GroupInfo { id: 13, tile_type: TileType::CU, chiplet_placement: None },
            GroupInfo { id: 14, tile_type: TileType::CU, chiplet_placement: None },
            GroupInfo { id: 15, tile_type: TileType::CU, chiplet_placement: None },
            GroupInfo { id: 16, tile_type: TileType::MMU, chiplet_placement: None },
            GroupInfo { id: 17, tile_type: TileType::MMU, chiplet_placement: None },
        ];

        // A chain: IO0->PMU4->MU8->CU12->MMU16->CU13->MU9->PMU5->IO1
        // plus some cross-connections
        let connections = vec![
            Connection { src: 0, dst: 4, weight: 2, traffic_volume: 2 },
            Connection { src: 4, dst: 8, weight: 2, traffic_volume: 2 },
            Connection { src: 8, dst: 12, weight: 2, traffic_volume: 2 },
            Connection { src: 12, dst: 16, weight: 2, traffic_volume: 2 },
            Connection { src: 16, dst: 13, weight: 2, traffic_volume: 2 },
            Connection { src: 13, dst: 9, weight: 2, traffic_volume: 2 },
            Connection { src: 9, dst: 5, weight: 2, traffic_volume: 2 },
            Connection { src: 5, dst: 1, weight: 2, traffic_volume: 2 },
            // Second chain
            Connection { src: 2, dst: 6, weight: 1, traffic_volume: 1 },
            Connection { src: 6, dst: 10, weight: 1, traffic_volume: 1 },
            Connection { src: 10, dst: 14, weight: 1, traffic_volume: 1 },
            Connection { src: 14, dst: 17, weight: 1, traffic_volume: 1 },
            Connection { src: 17, dst: 15, weight: 1, traffic_volume: 1 },
            Connection { src: 15, dst: 11, weight: 1, traffic_volume: 1 },
            Connection { src: 11, dst: 7, weight: 1, traffic_volume: 1 },
            Connection { src: 7, dst: 3, weight: 1, traffic_volume: 1 },
            // Cross connections
            Connection { src: 12, dst: 14, weight: 1, traffic_volume: 1 },
            Connection { src: 8, dst: 10, weight: 1, traffic_volume: 1 },
        ];

        let cluster_membership = single_cluster(&groups);

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_dot_files("test_synthetic_placement", &problem);

        assert!(result.cost < f64::INFINITY);
        println!("\nSynthetic test passed! Final cost: {:.1}", result.cost);
    }

    #[test]
    fn test_multi_cluster_shared_groups() {
        use TileType::*;
        let fabric = CgraFabric::uniform(4, &[IO, PMU,PMU, CU, MMU, IO]);

        // 2 clusters, PMU group 2 is shared
        let groups = vec![
            GroupInfo { id: 0, tile_type: IO, chiplet_placement: None },
            GroupInfo { id: 1, tile_type: CU, chiplet_placement: None },
            GroupInfo { id: 2, tile_type: PMU, chiplet_placement: None },  // shared across both clusters
            GroupInfo { id: 3, tile_type: MU, chiplet_placement: None },
            GroupInfo { id: 4, tile_type: IO, chiplet_placement: None },    // cluster 1 only
            GroupInfo { id: 5, tile_type: CU, chiplet_placement: None },    // cluster 1 only
        ];

        let connections = vec![
            // Cluster 0: IO0 -> PMU2 -> CU1
            Connection { src: 0, dst: 2, weight: 1, traffic_volume: 1 },
            Connection { src: 2, dst: 1, weight: 1, traffic_volume: 1 },
            // Cluster 1: IO4 -> PMU2 -> CU5
            Connection { src: 4, dst: 2, weight: 1, traffic_volume: 1 },
            Connection { src: 2, dst: 5, weight: 1, traffic_volume: 1 },
        ];

        let mut cluster_membership = HashMap::new();
        cluster_membership.insert(0, vec![0]);    // IO0 in cluster 0
        cluster_membership.insert(1, vec![0]);    // CU1 in cluster 0
        cluster_membership.insert(2, vec![0, 1]); // PMU2 shared
        cluster_membership.insert(3, vec![0]);    // MU3 in cluster 0
        cluster_membership.insert(4, vec![1]);    // IO4 in cluster 1
        cluster_membership.insert(5, vec![1]);    // CU5 in cluster 1

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();

        // Shared group 2 should have a single position
        let pos2 = result.state.pos[&2];
        println!("Shared PMU group 2 placed at ({}, {})", pos2.0, pos2.1);
        assert!(result.cost < f64::INFINITY);
    }

    /// Realistic test mimicking a Mixtral MoE layer:
    /// 16 IO, 16 PMU, 10PMU, 12 CU, 8 MMU = 62 groups.
    #[test]
    fn test_realistic_mixtral_placement() {
        use TileType::*;
        let fabric = default_fabric();
        println!("Fabric (9x10):\n{}", fabric);
        println!("Type counts: {:?}", fabric.type_counts());

        let mut groups = Vec::new();
        let mut id = 0usize;

        // 16 IO groups (readers + writers for 8 expert branches)
        let io_start = id;
        for _ in 0..16 { groups.push(GroupInfo { id, tile_type: IO, chiplet_placement: None }); id += 1; }
        let io_end = id;

        // 16 PMU groups (weight buffers for experts)
        let pmu_start = id;
        for _ in 0..16 { groups.push(GroupInfo { id, tile_type: PMU, chiplet_placement: None }); id += 1; }
        let pmu_end = id;

        // 10 MU groups (routing/meta)
        let mu_start = id;
        for _ in 0..10 { groups.push(GroupInfo { id, tile_type: MU, chiplet_placement: None }); id += 1; }
        let mu_end = id;

        // 12 CU groups (compute)
        let cu_start = id;
        for _ in 0..12 { groups.push(GroupInfo { id, tile_type: CU, chiplet_placement: None }); id += 1; }
        let cu_end = id;

        // 8 MMU groups (matmul engines)
        let mmu_start = id;
        for _ in 0..8 { groups.push(GroupInfo { id, tile_type: MMU, chiplet_placement: None }); id += 1; }
        let mmu_end = id;

        let total = id;
        println!("Total groups: {} (IO={}, PMU={}, MU={}, CU={}, MMU={})",
            total, io_end - io_start, pmu_end - pmu_start,
            mu_end - mu_start, cu_end - cu_start, mmu_end - mmu_start);

        // Build realistic connectivity: 8 expert pipelines
        // Each expert: IO_read -> PMU -> MU -> MMU -> CU -> CU -> MU -> PMU -> IO_write
        let mut connections = Vec::new();
        for expert in 0..8 {
            let io_r = io_start + expert * 2;
            let io_w = io_start + expert * 2 + 1;
            let pmu0 = pmu_start + expert * 2;
            let pmu1 = pmu_start + expert * 2 + 1;
            let mu0 = mu_start + expert.min(9);
            let mu1 = mu_start + (expert + 1).min(9);
            let cu0 = cu_start + expert.min(11);
            let cu1 = cu_start + (expert + 4).min(11);
            let mmu = mmu_start + expert;

            connections.push(Connection { src: io_r, dst: pmu0, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: pmu0, dst: mu0, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: mu0, dst: mmu, weight: 3, traffic_volume: 3 });
            connections.push(Connection { src: mmu, dst: cu0, weight: 3, traffic_volume: 3 });
            connections.push(Connection { src: cu0, dst: cu1, weight: 1, traffic_volume: 1 });
            connections.push(Connection { src: cu1, dst: mu1, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: mu1, dst: pmu1, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: pmu1, dst: io_w, weight: 2, traffic_volume: 2 });
        }
        // Router/gating connections between experts
        connections.push(Connection { src: mu_start, dst: mu_start + 2, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 2, dst: mu_start + 4, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 4, dst: mu_start + 6, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 1, dst: mu_start + 3, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 3, dst: mu_start + 5, weight: 1, traffic_volume: 1 });
        // Cross-expert accumulation
        connections.push(Connection { src: cu_start, dst: cu_start + 4, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 1, dst: cu_start + 5, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 2, dst: cu_start + 6, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 3, dst: cu_start + 7, weight: 1, traffic_volume: 1 });

        println!("Total connections: {}", connections.len());

        let cluster_membership = single_cluster(&groups);
        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_cost_csv("test_mixtral_placement_cost.csv");
        result.write_dot_files("test_mixtral_placement", &problem);

        println!("\n=== SUMMARY ===");
        println!("Groups: {}", total);
        println!("Final cost:        {:.1}", result.cost);
        println!("Total wirelength:  {}", result.total_wirelength);
        println!("Total congestion:  {}", result.total_congestion);
        println!("Max congestion:    {}", result.max_congestion);
        println!("Congested links:   {}", result.congested_links);
        println!("SA iterations:     {}", result.cost_history.last().map(|h| h.0).unwrap_or(0));

        assert!(result.cost < f64::INFINITY);
        assert!(result.max_congestion < 20, "Max congestion should be bounded");
    }

    /// Co-optimize fabric layout + placement for the mixtral workload.
    #[test]
    fn test_co_optimize_mixtral() {
        use TileType::*;

        let fabric = default_fabric();

        let mut groups = Vec::new();
        let mut id = 0usize;
        let io_start = id; for _ in 0..16 { groups.push(GroupInfo { id, tile_type: IO, chiplet_placement: None }); id += 1; }
        let pmu_start = id; for _ in 0..16 { groups.push(GroupInfo { id, tile_type: PMU, chiplet_placement: None }); id += 1; }
        let mu_start = id; for _ in 0..10 { groups.push(GroupInfo { id, tile_type: MU, chiplet_placement: None }); id += 1; }
        let cu_start = id; for _ in 0..12 { groups.push(GroupInfo { id, tile_type: CU, chiplet_placement: None }); id += 1; }
        let mmu_start = id; for _ in 0..8 { groups.push(GroupInfo { id, tile_type: MMU, chiplet_placement: None }); id += 1; }

        let mut connections = Vec::new();
        for expert in 0..8 {
            let io_r = io_start + expert * 2;
            let io_w = io_start + expert * 2 + 1;
            let pmu0 = pmu_start + expert * 2;
            let pmu1 = pmu_start + expert * 2 + 1;
            let mu0 = mu_start + expert.min(9);
            let mu1 = mu_start + (expert + 1).min(9);
            let cu0 = cu_start + expert.min(11);
            let cu1 = cu_start + (expert + 4).min(11);
            let mmu = mmu_start + expert;
            connections.push(Connection { src: io_r, dst: pmu0, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: pmu0, dst: mu0, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: mu0, dst: mmu, weight: 3, traffic_volume: 3 });
            connections.push(Connection { src: mmu, dst: cu0, weight: 3, traffic_volume: 3 });
            connections.push(Connection { src: cu0, dst: cu1, weight: 1, traffic_volume: 1 });
            connections.push(Connection { src: cu1, dst: mu1, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: mu1, dst: pmu1, weight: 2, traffic_volume: 2 });
            connections.push(Connection { src: pmu1, dst: io_w, weight: 2, traffic_volume: 2 });
        }
        connections.push(Connection { src: mu_start, dst: mu_start + 2, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 2, dst: mu_start + 4, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 4, dst: mu_start + 6, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 1, dst: mu_start + 3, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: mu_start + 3, dst: mu_start + 5, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start, dst: cu_start + 4, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 1, dst: cu_start + 5, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 2, dst: cu_start + 6, weight: 1, traffic_volume: 1 });
        connections.push(Connection { src: cu_start + 3, dst: cu_start + 7, weight: 1, traffic_volume: 1 });

        let cluster_membership = single_cluster(&groups);
        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let config = AnnealConfig {
            max_seconds: 30.0,
            max_outer: 500,
            ..Default::default()
        };

        let co_result = anneal_co_optimize(&problem, &config);

        // Write DOTs: final placement on final fabric
        let mut final_problem = problem.clone();
        final_problem.fabric = co_result.final_fabric.clone();
        co_result.placement.write_dot_files("test_coopt_mixtral", &final_problem);

        // Overwrite the initial DOT with the actual initial fabric
        let initial_dot = PlacementResult::generate_dot(
            &co_result.placement.initial_state, &problem, co_result.placement.initial_cost);
        std::fs::write("test_coopt_mixtral_initial.dot", &initial_dot).unwrap();
        PlacementResult::render_dot_to_pdf("test_coopt_mixtral_initial.dot");

        co_result.placement.print_cost_history();

        // Verify Reserved (switch) tiles are untouched by co-optimization
        let initial = default_fabric();
        for r in 0..co_result.final_fabric.rows() {
            for c in 0..co_result.final_fabric.cols() {
                if initial.grid[r][c] == TileType::Reserved {
                    assert_eq!(co_result.final_fabric.grid[r][c], TileType::Reserved,
                        "Reserved tile at ({},{}) was modified", r, c);
                }
            }
        }

        // Print tile type distribution
        let mut type_counts: HashMap<TileType, usize> = HashMap::new();
        for row in &co_result.final_fabric.grid {
            for &ty in row { *type_counts.entry(ty).or_default() += 1; }
        }
        println!("\nFinal tile distribution: {:?}", type_counts);

        println!("\n=== CO-OPT SUMMARY ===");
        println!("Initial cost: {:.0}", co_result.placement.initial_cost);
        println!("Final cost:   {:.0}", co_result.placement.cost);
        println!("Improvement:  {:.1}%",
            (1.0 - co_result.placement.cost / co_result.placement.initial_cost) * 100.0);

        assert!(co_result.placement.cost <= co_result.placement.initial_cost,
            "Co-optimization should not make things worse");
    }

    #[test]
    fn test_4x4_linear_chain() {
        use TileType::*;

        let fabric = CgraFabric::uniform(4, &[CU, CU, CU, CU]);

        let groups: Vec<GroupInfo> = (0..16)
            .map(|i| GroupInfo { id: i, tile_type: CU, chiplet_placement: None })
            .collect();

        let connections: Vec<Connection> = (0..15)
            .map(|i| Connection { src: i, dst: i + 1, weight: 1, traffic_volume: 1 })
            .collect();

        let cluster_membership = single_cluster(&groups);

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };

        let config = AnnealConfig {
            max_seconds: 10.0,
            ..Default::default()
        };
        let result = anneal_with_config(&problem, &config);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_dot_files("test_4x4_linear", &problem);

        let (_, breakdown) = compute_cost(&problem, &result.state);
        println!("\nFinal: WL={}, Cong={}, MaxCong={}",
            breakdown.total_wirelength, breakdown.total_congestion, breakdown.max_congestion);

        assert!(breakdown.max_congestion == 0,
            "Trivial snake solution should have zero congestion, got max_cong={}",
            breakdown.max_congestion);
    }

    #[test]
    fn test_write_group_phase_dot_colors_by_phase() {
        use TileType::*;

        // 3 groups in phase 0, 3 in phase 1, 1 with no phase (defensive case).
        let groups: Vec<GroupInfo> = vec![
            GroupInfo { id: 0, tile_type: IO, chiplet_placement: None },
            GroupInfo { id: 1, tile_type: CU, chiplet_placement: None },
            GroupInfo { id: 2, tile_type: PMU, chiplet_placement: None },
            GroupInfo { id: 3, tile_type: IO, chiplet_placement: None },
            GroupInfo { id: 4, tile_type: CU, chiplet_placement: None },
            GroupInfo { id: 5, tile_type: PMU, chiplet_placement: None },
            GroupInfo { id: 6, tile_type: MU, chiplet_placement: None },
        ];
        let group_phase: Vec<usize> = vec![0, 0, 0, 1, 1, 1, usize::MAX];
        let phase_names: Vec<String> = vec!["phase_a".to_string(), "phase_b".to_string()];

        let connections = vec![
            Connection { src: 0, dst: 1, weight: 2, traffic_volume: 2 }, // same-phase (phase 0)
            Connection { src: 0, dst: 1, weight: 3, traffic_volume: 3 }, // duplicate pair, must merge into one edge
            Connection { src: 2, dst: 3, weight: 1, traffic_volume: 1 }, // cross-phase (0 -> 1)
        ];

        // Every group gets its contents appended to the label, regardless of
        // whether it touches a cross-phase edge. g4-g6 are left empty to
        // exercise the plain-label fallback.
        let group_contents: Vec<Vec<String>> = vec![
            vec!["Reader".to_string()],
            vec!["UnaryMap".to_string()],
            vec!["Bufferize".to_string(), "Flatten".to_string()],
            vec!["Writer".to_string()],
            vec![],
            vec![],
            vec![],
        ];

        // g2 also carries a carry-over reservation into phase_b (on top of
        // being native/ACTIVE in phase_a), exercising the RESERVED column.
        let blocked_in_phase: HashMap<usize, HashSet<usize>> =
            [(2usize, [1usize].into_iter().collect())].into_iter().collect();

        let out_path = "test_write_group_phase_dot_colors_by_phase.dot";
        write_group_phase_dot(
            out_path,
            &groups,
            &connections,
            &group_phase,
            &phase_names,
            &group_contents,
            &blocked_in_phase,
        );

        let dot = std::fs::read_to_string(out_path).expect("dot file should have been written");

        // One cluster per phase, labeled with the phase name.
        assert!(dot.contains("subgraph cluster_0"));
        assert!(dot.contains("label=\"phase_a\""));
        assert!(dot.contains("subgraph cluster_1"));
        assert!(dot.contains("label=\"phase_b\""));

        // Groups with contents get them appended to the label, whether or not
        // they touch a cross-phase edge (filled with their phase's palette
        // color: slot 1 = blue, slot 2 = orange).
        assert!(dot.contains("g0 [label=\"g0\\nIO [Reader]\", fillcolor=\"#2a78d6\"]"));
        assert!(dot.contains("g1 [label=\"g1\\nCU [UnaryMap]\", fillcolor=\"#2a78d6\"]"));
        assert!(dot.contains("g2 [label=\"g2\\nPM [Bufferize Flatten]\", fillcolor=\"#2a78d6\"]"));
        assert!(dot.contains("g3 [label=\"g3\\nIO [Writer]\", fillcolor=\"#eb6834\"]"));

        // Groups with no contents keep the plain tile-type label.
        assert!(dot.contains("g4 [label=\"g4\\nCU\", fillcolor=\"#eb6834\"]"));

        // The group with no assigned phase falls back to gray, plain label.
        assert!(dot.contains("g6 [label=\"g6\\nMU\", fillcolor=\"#CCCCCC\"]"));

        // Duplicate same-pair connections merge into a single edge.
        assert_eq!(dot.matches("g0 -> g1").count(), 1);
        assert!(dot.contains("g0 -> g1 [color=\"#c3c2b7\", penwidth=0.6]"));

        // The cross-phase connection is drawn bold and dark.
        assert!(dot.contains("g2 -> g3 [color=\"#0b0b0b\", penwidth=2]"));

        // A legend maps each color back to its phase name.
        assert!(dot.contains("subgraph cluster_legend"));
        assert!(dot.contains("legend_0 [label=\"phase_a\", fillcolor=\"#2a78d6\""));
        assert!(dot.contains("legend_1 [label=\"phase_b\", fillcolor=\"#eb6834\""));

        // Status table: g2 is ACTIVE in its home phase and RESERVED in the
        // phase its carry-over blocks into; g0 (no carry-over) shows a dash.
        assert!(dot.contains("<TD BGCOLOR=\"#e8f4f8\">ACTIVE</TD><TD BGCOLOR=\"#fff8e8\">RESERVED</TD>"));
        assert!(dot.contains("<TD BGCOLOR=\"#e8f4f8\">ACTIVE</TD><TD>\u{2014}</TD>"));

        let _ = std::fs::remove_file(out_path);
    }
}
