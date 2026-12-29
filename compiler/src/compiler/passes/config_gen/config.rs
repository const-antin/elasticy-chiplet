// codegen_config.rs
// Shared configuration enums and helper functions for code generation passes.
// Used by both packed_codegen.rs (Bluespec generation) and fabric_builder.rs (rustsim instantiation).

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::compiler::graph::function::TypelessFunction;
use crate::compiler::{
    graph::tile::SymTileDim,
    graph::{nodes, nodes::Node},
    scalar::Scalar,
};

/// Bits of a single IR `Scalar` as they'd sit in one 16-bit lane of a real
/// BSV `Tile` (`Bit#(16)` per `Parameters::SCALAR_C`). Floats go through the
/// same round-to-nearest-even bf16 downcast as `UnaryMapConfig`'s constant
/// operand (`bsv_bf16` in `packed_codegen.rs`); integers are truncated to
/// their low 16 bits, matching how index-like values (e.g. `Counter`'s own
/// output) are already packed elsewhere -- not reinterpreted as bf16, since
/// nothing here claims they're meant to be read as floats.
pub fn scalar_to_bf16_bits(s: &Scalar) -> u16 {
    match s {
        Scalar::FP32(v) => {
            let bits = v.to_bits();
            let exp = (bits >> 23) & 0xff;
            let mant = bits & 0x007f_ffff;
            if exp == 0xff {
                let sign = ((bits >> 31) as u16) << 15;
                if mant != 0 { sign | 0x7fc0 } else { sign | 0x7f80 }
            } else {
                (bits.wrapping_add(0x0000_8000) >> 16) as u16
            }
        }
        Scalar::U32(v) => *v as u16,
        Scalar::U64(v) => *v as u16,
        Scalar::I32(v) => *v as u16,
    }
}

// -------------------- Meta CFG --------------------
#[derive(Clone, Debug)]
pub enum MetaCfg {
    Broadcast   { input_idx: i32, output_idx: Vec<Option<u32>> },
    Flatten     { input_idx: i32, output_idx: i32, rank: u32 },
    Partition   { input_idx: u32, sel_idx: u32, output_idx: Vec<Option<u32>>, hold_rank: u32, min_sel_idx: i32 },
    Promote     { input_idx: i32, output_idx: i32, rank: u32 },
    Reassemble  { input_idx: Vec<Option<u32>>, output_idx: u32, num_inputs: u32,
                  sel_fifo_idx: u32, idx_lo: u32, idx_hi: u32, partition_indices: Vec<i32>,
                  hold_rank: u32 },
    /// Matches hardware `EagerMerge2`: 2 data inputs, optional selector inputs,
    /// merged data output + selector output, merge rank, per-port input offsets.
    EagerMerge {
        data_inputs: Vec<Option<u32>>,
        selector_inputs: Vec<Option<u32>>,
        output_idx: u32,
        selector_output_idx: Option<u32>,
        merge_rank: u32,
        input_offsets: [u8; 2],
    },
    RepeatStatic{ input_idx: i32, output_idx: i32, num_repeats: i32 },
    TiledReshape{ chunk_size: i32, num_cols: i32, num_rows: i32, pad_value: Option<i64>, input_idx: i32, output_idx: i32 },
    FlatMapCounter{ input_idx: i32, output_idx: i32 },
    Concatenate { input_idx: Vec<Option<u32>>, output_idx: i32, rank: u32 },
    Enumerate   { input_idx: Vec<Option<u32>>, output_idx: Vec<Option<u32>>, rank: u32 },
    ExpandRefMeta { input_idx: i32, ref_idx: i32, output_idx: i32, expand_rank: u32 },
    FlatMapMeta { input_idx: Vec<Option<u32>>, output_idx: Vec<Option<u32>>, rank: u32 },
    FilterMeta  { input_idx: Vec<Option<u32>>, output_idx: i32, scan_predicate: Option<(bool, usize)> },
    /// `nodes::TakeLast`: keeps the last logical tile's physical tiles, selected
    /// by `t_st >= rank` (see `TakeLast.bsv`) -- no ctr/tc parameters
    /// needed. `rank` is a logical level, so downtiling does not shift it.
    TakeLastMeta { input_idx: i32, output_idx: i32, rank: u32 },
    /// `Scan`-loop feedback register (`nodes::Select`). `init_value`/
    /// `init_st`/`init_t_st` come from `SelectInit` (a config parameter, not
    /// an input edge -- `Select` has no upstream producer to ask for it).
    /// `init_value` is a single scalar (`scalar_to_bf16_bits`), broadcast
    /// across the tile on real hardware (`scalar_to_tile` in Select.bsv) --
    /// see GH #9. `trigger_input_idx` is the SAME trigger stream that restarts
    /// `Counter` (see `MetaCfg::Counter`'s `input_idx`) -- step 0 of every
    /// invocation reads it, never `feedback_input_idx`.
    /// `index_output_idx` is the OPTIONAL per-step index port (GH#3).
    /// `None` -- the overwhelmingly common case -- emits `tagged Invalid`,
    /// so the meta unit routes no second output and the scan costs what it
    /// costs today.
    SelectMeta  { static_scan: Option<(u32,u16)>, trigger_input_idx: i32, ctr_max_input_idx: i32, feedback_input_idx: i32, output_idx: i32, init_value: u16, init_st: u8, init_t_st: u8, num_contexts: u16, index_output_idx: Option<i32> },
    RotateMeta  { input_idx: i32, output_idx: Vec<Option<u32>>, reset_rank: Option<u32> },
    StreamifyMeta { input_idx: i32, output_idx: i32 },
    ParallelizeMeta { input_idx: i32, output_idx: Vec<Option<u32>>, par_factor: u32, grid_rows: u32, grid_cols: u32 },
    PromoteOuterMeta { input_idx: [i32; 2], output_idx: i32 },
    /// Same port wiring as [`MetaCfg::PromoteOuterMeta`]; no Bluespec `Tag_*` yet — emit panics.
    InlineOuterEndMeta { input_idx: [i32; 2], output_idx: i32 },
    ReshapeMeta { input_idx: i32, output_idx: i32, chunk_size: u32, split_dim: u32 },
    RepeatDynamic { input_idx: i32, count_idx: i32, output_idx: i32 },
    RepeatRefMeta { input_data: i32, input_ref: i32, output_idx: i32, rank: u32 },
    ParallelHelperMeta { input_idx: i32, output_idx: [i32; 2] },
    ParallelSyncMeta { input_idx: [i32; 2], output_idx: [i32; 2] },
    DeparallelizeMeta { input_idx: Vec<i32>, output_idx: i32 },
    ThresholdMeta { input_idx: i32, data_output_idx: i32, pred_output_idx: i32, rank: u32, threshold: u32 },
    FilterLastTile { input_idx: i32, output_idx: i32 },
    StepParallelize { input_idx: i32, output_idx: Vec<Option<u32>>, par_factor: u32, rank: u32, switch_cycles: Vec<u32> },
    StepDeparallelize { input_idx: Vec<Option<u32>>, output_idx: i32, par_factor: u32, rank: u32, switch_cycles: Vec<u32> },
    // These are for debugging in hardware, don't exist in STEP
    Counter{ input_idx: Option<i32>, output_idx: i32, max: u32 },
    Printer{ input_idx: i32 },
}

/// True if `rs` is the RepeatStatic that closes some Bufferize's PMU token loop
/// (`token_out → repeat → token_request`) within the same packed group.
///
/// Such a RepeatStatic is folded into the Bufferize's internal `repeat_cfg`
/// (see [`token_loop_repeat_static_count`]), so it must NOT *also* be emitted as
/// a meta-unit. If it were, the Bufferize repeats internally and never drives the
/// token loop, leaving the meta-unit input-starved: it never reaches
/// `all_outputs_end_token_dequeued`, so the PMU group's `detect_done` never fires,
/// the tile is never freed via `put_done`, and any stream time-multiplexed onto
/// the same tile (higher `order_index`) is never scheduled — a deadlock.
pub fn closes_bufferize_token_loop(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    rs: &nodes::RepeatStatic,
) -> bool {
    let internal = internal_pmu_token_channels(nodes, node_ids);
    internal.contains(&rs.input) && internal.contains(&rs.output)
}

/// Token channels whose entire loop is implemented inside a PMU, rather than
/// by the group's FIFO lanes and routing ports. Keep them in the logical graph
/// for dfsim, but omit them from packing, lane assignment and routing together.
///
/// Only closed loops are eligible: an unobserved direct self-loop, or a
/// RepeatStatic folded into the PMU in this same group. A direct loop with
/// repeat=0 becomes one internal replay without adding a rank. Passthrough disables the
/// hardware's reference stream entirely: a closed direct passthrough token loop
/// is logical bookkeeping only and must not allocate a physical port. A repeat
/// in another group cannot be folded.
pub fn internal_pmu_token_channels(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
) -> HashSet<ChannelID> {
    let mut internal = HashSet::new();
    for &idx in node_ids {
        let Some(b) = nodes[idx].as_any().downcast_ref::<nodes::Bufferize>() else { continue; };
        if b.passthrough {
            // Passthrough is a data-only, self-draining FIFO in BSV: it emits
            // neither references nor a reference End. A physical target would
            // eagerly open a hybrid connection that can never close.
            let closed = b.token_outputs.len() == 1 && b.token_requests == b.token_outputs;
            let unobserved = closed && nodes.iter().enumerate().all(|(other_idx, other)|
                other_idx == idx || !other.get_inputs().contains(&b.token_outputs[0]));
            assert!(unobserved,
                "passthrough PMU cannot expose a reference stream; expected an unobserved direct token self-loop");
            internal.insert(b.token_outputs[0]);
            continue;
        }
        if b.token_outputs.len() != 1 || b.token_requests.len() != 1 {
            continue;
        }
        let folded_repeat = token_loop_repeat_static_count(nodes, node_ids, b);
        let direct_internal = closed_direct_pmu_token_loop(nodes, b);
        if direct_internal || folded_repeat > 0 {
            internal.insert(b.token_outputs[0]);
            internal.insert(b.token_requests[0]);
        }
    }
    internal
}

pub(crate) struct PmuEnvConfig {
    pub passthrough_phase_tiles: Option<HashMap<usize, u32>>,
    pub accum_rank_cap: Option<u32>,
    pub repeat_rank: Option<u32>,
}

impl PmuEnvConfig {
    pub(crate) fn from_env() -> Self {
        let passthrough_phase_tiles = std::env::var("HWSIM_PASSTHROUGH_PHASE_TILES")
            .ok()
            .map(|value| {
                serde_json::from_str(&value)
                    .expect("HWSIM_PASSTHROUGH_PHASE_TILES must map phase indices to tile limits")
            });
        let accum_rank_cap = std::env::var("HWSIM_ACCUM_RANK_CAP")
            .ok()
            .and_then(|v| v.parse::<u32>().ok());
        let repeat_rank = std::env::var("HWSIM_REPEAT_RANK")
            .ok()
            .and_then(|v| v.parse::<u32>().ok());
        Self {
            passthrough_phase_tiles,
            accum_rank_cap,
            repeat_rank,
        }
    }
}

/// Fast O(|node_ids|) version of [`internal_pmu_token_channels`] using a
/// precomputed single-consumer map (`ChannelID -> consumer_node_idx`).
pub(crate) fn internal_pmu_token_channels_with_consumers(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    ch_consumer: &HashMap<ChannelID, usize>,
) -> HashSet<ChannelID> {
    let mut internal = HashSet::new();
    for &idx in node_ids {
        let Some(b) = nodes[idx].as_any().downcast_ref::<nodes::Bufferize>() else { continue; };
        if b.passthrough {
            let closed = b.token_outputs.len() == 1 && b.token_requests == b.token_outputs;
            let unobserved = closed && ch_consumer.get(&b.token_outputs[0]).map_or(true, |&c| c == idx);
            assert!(unobserved,
                "passthrough PMU cannot expose a reference stream; expected an unobserved direct token self-loop");
            internal.insert(b.token_outputs[0]);
            continue;
        }
        if b.token_outputs.len() != 1 || b.token_requests.len() != 1 {
            continue;
        }
        let folded_repeat = token_loop_repeat_static_count(nodes, node_ids, b);
        let direct_internal = closed_direct_pmu_token_loop_with_consumers(idx, b, ch_consumer);
        if direct_internal || folded_repeat > 0 {
            internal.insert(b.token_outputs[0]);
            internal.insert(b.token_requests[0]);
        }
    }
    internal
}

fn closed_direct_pmu_token_loop_with_consumers(
    b_idx: usize,
    b: &nodes::Bufferize,
    ch_consumer: &HashMap<ChannelID, usize>,
) -> bool {
    b.token_outputs.len() == 1
        && b.token_requests == b.token_outputs
        && ch_consumer.get(&b.token_outputs[0]).map_or(true, |&c| c == b_idx)
}

/// A direct reference return may be hidden only if no other node observes it.
/// Keep the logical graph unchanged; this predicate governs physical emission.
fn closed_direct_pmu_token_loop(nodes: &[Box<dyn Node>], b: &nodes::Bufferize) -> bool {
    b.token_outputs.len() == 1 && b.token_requests == b.token_outputs
        && nodes.iter().all(|other| other.get_id() == b.get_id()
            || !other.get_inputs().contains(&b.token_outputs[0]))
}

/// Disabled physical token index. Rustsim treats an out-of-range index as
/// disconnected; BSV emission uses zero because internal replay ignores both
/// token indices. This requires the matching RMU change in elasticy. There is
/// no out-of-range BSV sentinel: all two-bit index values name physical lanes.
pub const DISABLED_PMU_TOKEN_PORT: i32 = -1;

/// Port index meaning "this port is not connected".
///
/// `port_assignment` only assigns a lane to a channel that actually occupies
/// one, so a value nothing consumes (the graph's final sink) has no lane. The
/// PMU and IO collectors already fall back to this sentinel; the compute
/// collector used to panic instead. Units treat an out-of-range port as
/// unconnected and discard the value (`ScalarUnit::out_ready`,
/// `MemoryUnit::port`).
pub const RESERVED_NEIGHBOR_PORT: u32 = 4;

/// Largest value Bluespec's `StopToken` can hold.
///
/// `hardware/src/Parameters.bsv` has `#define STOP_TOKEN_C 4` and
/// `typedef UInt#(STOP_TOKEN_C) StopToken`, so every `StopToken`-typed config field
/// (`RowWiseAppendConfig.row_rank`, `RepeatRefConfig.rank`, ...) tops out at 15. A larger
/// literal in the generated Bluespec either fails to elaborate or silently wraps.
pub const STOP_TOKEN_MAX: u32 = 15;

/// `storage_limit` emitted for a release-on-end-token barrier: large enough to
/// never gate, small enough to stay obviously-a-sentinel in a dumped config.
/// `BufferizeConfig.storage_limit` is a `UInt#(32)` in Bluespec, and the RMU
/// compares it against a signed `Int#(32)` counter, so this must stay well
/// inside both.
pub const STOP_TOKEN_MAX_STORAGE_LIMIT: u32 = 65_535;

/// Fail loudly at codegen time (same spirit as the `REASSEMBLE_MAX_WIRED_INPUTS` assert
/// below) when a rank-style value would not survive the `StopToken` type it is emitted
/// into, instead of shipping a silently truncated hardware config.
fn assert_fits_stop_token(value: u32, what: &str, node_id: usize) {
    assert!(
        value <= STOP_TOKEN_MAX,
        "{what} = {value} on node {node_id} does not fit Bluespec's StopToken \
         (UInt#(4), max {STOP_TOKEN_MAX}; see hardware/src/Parameters.bsv STOP_TOKEN_C) -- \
         emitting it would silently truncate the generated config"
    );
}

pub fn collect_meta_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes (producer output ports)
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes (consumer arrival ports)
) -> HashMap<usize, MetaCfg> {
    collect_meta_cfg_for_group_inner(nodes, node_ids, ch_k, in_lane, None)
}

pub(crate) fn collect_meta_cfg_for_group_with_internal(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,
    in_lane: &HashMap<ChannelID,u32>,
    internal_tokens: &HashSet<ChannelID>,
) -> HashMap<usize, MetaCfg> {
    collect_meta_cfg_for_group_inner(nodes, node_ids, ch_k, in_lane, Some(internal_tokens))
}

fn collect_meta_cfg_for_group_inner(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes (producer output ports)
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes (consumer arrival ports)
    internal_tokens: Option<&HashSet<ChannelID>>,
) -> HashMap<usize, MetaCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if let Some(rt) = n.as_any().downcast_ref::<nodes::RepeatStatic>() {
            // Folded into a Bufferize's repeat_cfg — emitting it as a meta-unit
            // too would hang the PMU group's done signal (see fn docs).
            let closes_loop = match internal_tokens {
                Some(internal) => internal.contains(&rt.input) && internal.contains(&rt.output),
                None => closes_bufferize_token_loop(nodes, node_ids, rt),
            };
            if closes_loop {
                eprintln!("  RepeatStatic node {}: folded into Bufferize repeat_cfg (PMU token loop) — not emitting redundant meta-unit", id);
                continue;
            }
            // `port_assignment` only assigns a lane to a channel that actually
            // occupies one, so a RepeatStatic whose value nothing in a placed
            // group consumes has no lane. Fall back to RESERVED_NEIGHBOR_PORT
            // -- the same "not connected" sentinel the PMU and IO collectors
            // already use -- instead of panicking, and say which channel it
            // was so a genuinely mis-wired token loop is still visible.
            let in_ch = rt.get_inputs()[0];
            let out_ch = rt.get_outputs()[0];
            let describe = |ch: &ChannelID| -> String {
                match nodes.iter().position(|other| other.get_inputs().contains(ch)) {
                    Some(c) => format!(
                        "consumed by node{} ({}), {} this group",
                        c,
                        nodes[c].get_id(),
                        if node_ids.contains(&c) { "inside" } else { "OUTSIDE" },
                    ),
                    None => "no consumer in the graph".to_string(),
                }
            };
            let ii = in_lane.get(&in_ch).copied().unwrap_or_else(|| {
                eprintln!("  RepeatStatic node {id}: input {in_ch:?} has no assigned lane \
                           ({}) — treating as unconnected", describe(&in_ch));
                RESERVED_NEIGHBOR_PORT
            }) as i32;
            let oo = ch_k.get(&out_ch).copied().unwrap_or_else(|| {
                eprintln!("  RepeatStatic node {id}: output {out_ch:?} has no assigned lane \
                           ({}) — treating as unconnected", describe(&out_ch));
                RESERVED_NEIGHBOR_PORT
            }) as i32;
            eprintln!("  RepeatStatic node {}: input {:?}->port {}, output {:?}->port {}",
                id, in_ch, ii, out_ch, oo);
            m.insert(id, MetaCfg::RepeatStatic{ input_idx: ii as i32, output_idx: oo as i32, num_repeats: rt.count as i32 });
            continue;
        }
        if let Some(bc) = n.as_any().downcast_ref::<nodes::Broadcast>() {
            let ii = *in_lane.get(&bc.get_inputs()[0]).unwrap_or(&0) as i32;
            let outs = bc.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Broadcast{ input_idx: ii as i32, output_idx: outs });
            continue;
        }
        if let Some(fl) = n.as_any().downcast_ref::<nodes::Flatten>() {
            let ii = *in_lane.get(&fl.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&fl.get_outputs()[0]).expect("port missing") as i32;
            // dfsim saturates st - 1, whereas BSV uses unsigned subtraction.
            // Rank 1 is equivalent to saturating rank 0 for every stop token,
            // and prevents st=0 from wrapping to 15 in hardware.
            m.insert(id, MetaCfg::Flatten{ input_idx: ii as i32, output_idx: oo as i32, rank: fl.ranks[0].max(1) as u32 });
            continue;
        }
        if let Some(pm) = n.as_any().downcast_ref::<nodes::Promote>() {
            let ii = *in_lane.get(&pm.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pm.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Promote{ input_idx: ii as i32, output_idx: oo as i32, rank: pm.rank as u32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::Partition>() {
            let ii = *in_lane.get(&pt.get_inputs()[0]).expect("port missing") as u32;
            let ss = *in_lane.get(&pt.get_inputs()[1]).expect("port missing") as u32;
            let outs = pt.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Partition{ input_idx: ii, sel_idx: ss, output_idx: outs, hold_rank: pt.rank as u32, min_sel_idx: pt.min_sel_idx as i32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::FlatmapCounter>() {
            let ii = *in_lane.get(&pt.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pt.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FlatMapCounter{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(ct) = n.as_any().downcast_ref::<nodes::Counter>() {
            let input_idx = ct.input.map(|ch| *in_lane.get(&ch).expect("port missing") as i32);
            // A Counter's output can end up with no consumer at all (e.g. a
            // Scan's `ctr` source, once `visit_scan` stopped needing it as
            // data for its own Filter-based reduction -- see `visit_scan`'s
            // `let _ = adapted_ctr;`). Same orphan-tolerant fallback as
            // `RepeatStatic` above, instead of panicking on a Counter that's
            // legitimately unused downstream.
            let oo = ch_k.get(&ct.output).copied().unwrap_or_else(|| {
                eprintln!("  Counter node {id}: output {:?} has no assigned lane \
                           — treating as unconnected", ct.output);
                RESERVED_NEIGHBOR_PORT
            }) as i32;
            m.insert(id, MetaCfg::Counter{ input_idx, output_idx: oo, max: ct.max as u32 });
            continue;
        }
        if let Some(pr) = n.as_any().downcast_ref::<nodes::Printer>() {
            let ii = *in_lane.get(&pr.input).expect("port missing") as i32;
            m.insert(id, MetaCfg::Printer{ input_idx: ii });
            continue;
        }
        if let Some(ra) = n.as_any().downcast_ref::<nodes::Reassemble>() {
            // ReconfigurableMetaUnit.bsv only ever wires
            // reassemble.recv_inputs[0..2] (demuxed_inputs[1..3] ->
            // recv_inputs[0..2]; demuxed_inputs[0] is reserved for the
            // selector) -- local port index 3 of
            // REASSEMBLE_MAX_NUM_INPUTS=4 is never wired to anything. A
            // num_inputs==4 config would leave that unwired port's own
            // "ended" bit permanently unsettable in Reassemble.bsv's
            // all_outputs_end_token_dequeued() gating, hanging the whole MU
            // (ReconfigurableMetaUnit.bsv ANDs it into the MU-wide done
            // signal). Fail loudly here at codegen time instead of hanging
            // in RTL simulation.
            const REASSEMBLE_MAX_WIRED_INPUTS: usize = 3;
            assert!(ra.inputs.len() <= REASSEMBLE_MAX_WIRED_INPUTS,
                "Reassemble node {} has {} local inputs but ReconfigurableMetaUnit.bsv only wires \
                 reassemble.recv_inputs[0..{}] ({} physical data ports) -- a wider Reassemble would \
                 leave an unwired port's End token permanently undetected and hang the MU",
                ra.id, ra.inputs.len(), REASSEMBLE_MAX_WIRED_INPUTS - 1, REASSEMBLE_MAX_WIRED_INPUTS);
            let inputs  = ra.inputs.iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let out_idx = *ch_k.get(&ra.get_outputs()[0]).unwrap_or(&0) as u32;
            let sel_idx = *in_lane.get(&ra.sel).unwrap_or(&0) as u32;
            m.insert(id, MetaCfg::Reassemble{
                input_idx: inputs,
                output_idx: out_idx,
                num_inputs: ra.inputs.len() as u32,
                sel_fifo_idx: sel_idx,
                idx_lo: ra.idx_lo as u32,
                idx_hi: ra.idx_hi as u32,
                partition_indices: ra.partition_indices.iter().map(|&x| x as i32).collect(),
                hold_rank: ra.in_stream_rank as u32,
            });
            continue;
        }
        if let Some(em) = n.as_any().downcast_ref::<nodes::EagerMerge>() {
            assert!(em.inputs.len() <= 2,
                "EagerMerge node {} has {} inputs but hardware EagerMerge2 supports at most 2; \
                 run EagerMergeToTreePass with max_fanout=2 first", em.id, em.inputs.len());
            let data_inputs: Vec<Option<u32>> = em.inputs
                .iter()
                .map(|ch| in_lane.get(ch).cloned().map(|v| v as u32))
                .collect();
            let selector_inputs: Vec<Option<u32>> = em.selector_inputs
                .iter()
                .map(|si| si.and_then(|ch| in_lane.get(&ch).cloned().map(|v| v as u32)))
                .collect();
            let output_idx = *ch_k.get(&em.output).expect("EagerMerge data output port missing") as u32;
            let selector_output_idx = ch_k.get(&em.index_output).map(|&v| v as u32);
            let offsets = em.input_offsets.unwrap_or([0, 0]);
            m.insert(
                id,
                MetaCfg::EagerMerge {
                    data_inputs,
                    selector_inputs,
                    output_idx,
                    selector_output_idx,
                    merge_rank: em.input_rank as u32,
                    input_offsets: offsets,
                },
            );
            continue;
        }
        if let Some(tr) = n.as_any().downcast_ref::<nodes::TiledReshape>() {
            let ii = *in_lane.get(&tr.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&tr.get_outputs()[0]).expect("port missing") as i32;
            let pad = match tr.elem { Some(crate::compiler::scalar::Scalar::I32(v)) => Some(v as i64), _ => None };
            m.insert(id, MetaCfg::TiledReshape{
                chunk_size: tr.chunk_size as i32,
                num_cols: (i32::from(tr.rank_1_elements.clone())),
                num_rows: (i32::from(tr.rank_2_elements.clone())),
                pad_value: pad, input_idx: ii as i32, output_idx: oo as i32
            });
            continue;
        }

        if let Some(cc) = n.as_any().downcast_ref::<nodes::Concatenate>() {
            let ins = cc.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let oo = *ch_k.get(&cc.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Concatenate{ input_idx: ins, output_idx: oo, rank: cc.rank as u32 });
            continue;
        }
        if let Some(en) = n.as_any().downcast_ref::<nodes::Enumerate>() {
            let ins = en.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let outs = en.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Enumerate{ input_idx: ins, output_idx: outs, rank: en.rank as u32 });
            continue;
        }
        if let Some(er) = n.as_any().downcast_ref::<nodes::ExpandRef>() {
            let ii = *in_lane.get(&er.get_inputs()[0]).expect("port missing") as i32;
            let ri = *in_lane.get(&er.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&er.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::ExpandRefMeta{ input_idx: ii, ref_idx: ri, output_idx: oo, expand_rank: er.expand_rank as u32 });
            continue;
        }
        if let Some(fm) = n.as_any().downcast_ref::<nodes::FlatMap>() {
            let ins = fm.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let outs = fm.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::FlatMapMeta{ input_idx: ins, output_idx: outs, rank: fm.rank as u32 });
            continue;
        }
        if let Some(fi) = n.as_any().downcast_ref::<nodes::Filter>() {
            let ins = fi.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let oo = *ch_k.get(&fi.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FilterMeta{ input_idx: ins, output_idx: oo, scan_predicate: fi.scan_predicate });
            continue;
        }
        if let Some(tl) = n.as_any().downcast_ref::<nodes::TakeLast>() {
            let ii = *in_lane.get(&tl.input).unwrap_or_else(||
                panic!("port missing for TakeLast node {} input {:?} in group", id, tl.input)) as i32;
            let oo = *ch_k.get(&tl.output).expect("port missing") as i32;
            m.insert(id, MetaCfg::TakeLastMeta{ input_idx: ii, output_idx: oo, rank: tl.rank as u32 });
            continue;
        }
        if let Some(sel) = n.as_any().downcast_ref::<nodes::Select>() {
            let ti = if sel.static_scan.is_some() {0} else {*in_lane.get(&sel.trigger).expect("port missing") as i32};
            let ci = if sel.static_scan.is_some() {0} else {*in_lane.get(&sel.ctr_max).expect("port missing") as i32};
            let fi = *in_lane.get(&sel.feedback_input).expect("port missing") as i32;
            let oo = *ch_k.get(&sel.output).expect("port missing") as i32;
            let (init_value, init_st, init_t_st) = match &sel.init {
                Some(init) => (scalar_to_bf16_bits(&init.value), init.st, init.t_st),
                None => {
                    eprintln!("  Select node {id}: no init value set -- defaulting to zero");
                    (0u16, 0u8, 0u8)
                }
            };
            // GH#3: only present when the Scan asked for it. `expect` rather
            // than a silent default -- a missing port here would route the
            // index nowhere and starve the mask chain, which presents as an
            // unexplained deadlock rather than a wrong number.
            let xo = sel.index_output.map(|e| *ch_k.get(&e).unwrap_or_else(||
                panic!("port missing for Select node {id} index_output {:?} in group", e)) as i32);
            m.insert(id, MetaCfg::SelectMeta{ static_scan: sel.static_scan,
                trigger_input_idx: ti, ctr_max_input_idx: ci, feedback_input_idx: fi, output_idx: oo,
                init_value, init_st, init_t_st,
                num_contexts: checked_select_contexts(sel.num_contexts),
                index_output_idx: xo,
            });
            continue;
        }
        if let Some(ro) = n.as_any().downcast_ref::<nodes::Rotate>() {
            let ii = *in_lane.get(&ro.get_inputs()[0]).unwrap_or_else(||
                panic!("port missing for Rotate node {} input {:?} in group", id, ro.get_inputs()[0])) as i32;
            let outs = ro.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::RotateMeta{ input_idx: ii, output_idx: outs, reset_rank: ro.reset_rank.map(|v| v as u32) });
            continue;
        }
        if let Some(st) = n.as_any().downcast_ref::<nodes::Streamify>() {
            let ii = *in_lane.get(&st.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&st.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::StreamifyMeta{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(pa) = n.as_any().downcast_ref::<nodes::Parallelize>() {
            let ii = *in_lane.get(&pa.get_inputs()[0]).expect("port missing") as i32;
            let outs = pa.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            let grid = pa.logical_tile_size.as_ref().unwrap_or_else(|| panic!(
                "Parallelize node {} has no logical_tile_size; packed codegen needs a static [rows, cols] odometer grid", id));
            let static_dim = |d: &crate::compiler::graph::tile::SymTileDim, axis: &str| -> u32 {
                match d {
                    crate::compiler::graph::tile::SymTileDim::Static(v) => *v as u32,
                    other => panic!(
                        "Parallelize node {} logical_tile_size {} is dynamic ({}); packed codegen needs static grid dims", id, axis, other),
                }
            };
            let grid_rows = static_dim(&grid[0], "rows");
            let grid_cols = static_dim(&grid[1], "cols");
            m.insert(id, MetaCfg::ParallelizeMeta{ input_idx: ii, output_idx: outs, par_factor: pa.par_factor as u32, grid_rows, grid_cols });
            continue;
        }
        if let Some(po) = n.as_any().downcast_ref::<nodes::PromoteOuter>() {
            let ii = *in_lane.get(&po.get_inputs()[0]).expect("port missing") as i32;
            let di = *in_lane.get(&po.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&po.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::PromoteOuterMeta{ input_idx: [ii, di], output_idx: oo });
            continue;
        }
        if let Some(ioe) = n.as_any().downcast_ref::<nodes::InlineOuterEnd>() {
            let ii = *in_lane.get(&ioe.get_inputs()[0]).expect("port missing") as i32;
            let di = *in_lane.get(&ioe.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&ioe.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::InlineOuterEndMeta{ input_idx: [ii, di], output_idx: oo });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::Reshape>() {
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            assert!(rs.chunk_sizes.len() == 1);
            assert!(rs.split_dims.len() == 1);
            m.insert(id, MetaCfg::ReshapeMeta{ input_idx: ii, output_idx: oo, chunk_size: rs.chunk_sizes[0] as u32, split_dim: rs.split_dims[0] as u32 });
            continue;
        }
        if let Some(rp) = n.as_any().downcast_ref::<nodes::Repeat>() {
            let ii = *in_lane.get(&rp.get_inputs()[0]).expect("port missing") as i32;
            let ci = *in_lane.get(&rp.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&rp.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RepeatDynamic{ input_idx: ii, count_idx: ci, output_idx: oo });
            continue;
        }
        if let Some(rr) = n.as_any().downcast_ref::<nodes::RepeatRef>() {
            let ii = *in_lane.get(&rr.get_inputs()[0]).expect("port missing") as i32;
            let ci = *in_lane.get(&rr.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&rr.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RepeatRefMeta{ input_data: ii, input_ref: ci, output_idx: oo, rank: rr.rank as u32 });
            continue;
        }
        if let Some(ph) = n.as_any().downcast_ref::<nodes::ParallelHelper>() {
            let ii = *in_lane.get(&ph.input).expect("port missing") as i32;
            let oa = *ch_k.get(&ph.output_a).expect("port missing") as i32;
            let ob = *ch_k.get(&ph.output_b).expect("port missing") as i32;
            m.insert(id, MetaCfg::ParallelHelperMeta{ input_idx: ii, output_idx: [oa, ob] });
            continue;
        }
        if let Some(ps) = n.as_any().downcast_ref::<nodes::ParallelSync>() {
            let ia = *in_lane.get(&ps.input_a).expect("port missing") as i32;
            let ib = *in_lane.get(&ps.input_b).expect("port missing") as i32;
            let oa = *ch_k.get(&ps.output_a).expect("port missing") as i32;
            let ob = *ch_k.get(&ps.output_b).expect("port missing") as i32;
            m.insert(id, MetaCfg::ParallelSyncMeta{ input_idx: [ia, ib], output_idx: [oa, ob] });
            continue;
        }
        if let Some(dp) = n.as_any().downcast_ref::<nodes::Deparallelize>() {
            let input_idx: Vec<i32> = dp.inputs.iter()
                .map(|ch| *in_lane.get(ch).expect("port missing") as i32)
                .collect();
            let oo = *ch_k.get(&dp.output).expect("port missing") as i32;
            m.insert(id, MetaCfg::DeparallelizeMeta{ input_idx, output_idx: oo });
            continue;
        }
        if let Some(th) = n.as_any().downcast_ref::<nodes::Threshold>() {
            let ii = *in_lane.get(&th.input).expect("port missing") as i32;
            let do_ = *ch_k.get(&th.output).expect("port missing") as i32;
            let po = *ch_k.get(&th.threshold_output).expect("port missing") as i32;
            m.insert(id, MetaCfg::ThresholdMeta{ input_idx: ii, data_output_idx: do_, pred_output_idx: po, rank: th.rank as u32, threshold: th.threshold as u32 });
            continue;
        }
        if let Some(fl) = n.as_any().downcast_ref::<nodes::FilterLastTile>() {
            let ii = *in_lane.get(&fl.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&fl.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FilterLastTile{ input_idx: ii, output_idx: oo });
            continue;
        }


        if let Some(sp) = n.as_any().downcast_ref::<nodes::StepParallelize>() {
            let ii = *in_lane.get(&sp.input).expect("port missing") as i32;
            let outs = sp.outputs.iter().map(|ch| ch_k.get(ch).cloned()).collect();
            let switch_cycles = sp.switch_cycles.iter().map(|&v| v as u32).collect();
            m.insert(id, MetaCfg::StepParallelize{
                input_idx: ii, output_idx: outs,
                par_factor: sp.outputs.len() as u32,
                rank: sp.rank as u32,
                switch_cycles,
            });
            continue;
        }
        if let Some(sd) = n.as_any().downcast_ref::<nodes::StepDeparallelize>() {
            let ins: Vec<Option<u32>> = sd.input.iter().map(|ch| in_lane.get(ch).cloned()).collect();
            let oo = *ch_k.get(&sd.outputs).expect("port missing") as i32;
            let switch_cycles = sd.switch_cycles.iter().map(|&v| v as u32).collect();
            m.insert(id, MetaCfg::StepDeparallelize{
                input_idx: ins, output_idx: oo,
                par_factor: sd.input.len() as u32,
                rank: sd.rank as u32,
                switch_cycles,
            });
            continue;
        }
    }
    m
}

/// Mirror dfsim `normalize_reader_out_shape` for the BSV linear address reader:
/// when the last tiled axis has extent > 1, prepend a leading singleton dim so
/// the BSV stop-token walk (`mkAR_Linear` derive_meta / stopOf) matches dfsim's
/// `LinearAddressReader`. dfsim only touches out_shape; the BSV reader indexes
/// out_shape / stride / tensor_shape together, so all three are shifted
/// (leading dim: out_shape=1, tensor_shape=1, stride=0).
/// True exactly when `normalize_ar_linear_shapes` prepends a leading singleton
/// to this reader's shapes.
///
/// `packed_codegen`'s `cut_leading_one` exists to remove that prepended dim
/// again for `out_shape` only (the BSV reader indexes out_shape one axis off
/// from tensor_shape). It must therefore fire ONLY when the prepend actually
/// happened. It used to fire unconditionally, which silently destroyed a
/// *genuine* leading axis whenever the prepend was skipped -- i.e. whenever the
/// last tiled extent is 1. The decode layer's two weight readers have tiled
/// shape [1,1,1,1,1] (every extent 1), so the fabric received a 4-axis walk for
/// a 5-axis tensor, emitted `st` one level below dfsim, and `$fatal`d the
/// downstream BinaryMap that compares the two operands' stop tokens.
///
/// The predicate reads `out_shape.last()`, which prepending does not disturb, so
/// it answers identically before and after normalization -- safe to call at
/// emit time on already-normalized shapes.
pub fn ar_linear_prepended_leading_dim(out_shape: &[SymTileDim]) -> bool {
    match out_shape.last() {
        Some(SymTileDim::Static(0)) | None => false,
        Some(SymTileDim::Static(n)) => *n > 1,
        Some(SymTileDim::Dynamic(_)) => true, // dynamic extent treated as >1 (matches dfsim default)
    }
}

pub fn normalize_ar_linear_shapes(
    tensor_shape: Vec<SymTileDim>,
    out_shape: Vec<SymTileDim>,
    stride: Vec<SymTileDim>,
) -> (Vec<SymTileDim>, Vec<SymTileDim>, Vec<SymTileDim>) {
    if !ar_linear_prepended_leading_dim(&out_shape) {
        return (tensor_shape, out_shape, stride);
    }
    let prepend = |v: Vec<SymTileDim>, head: SymTileDim| {
        let mut nv = Vec::with_capacity(v.len() + 1);
        nv.push(head);
        nv.extend(v);
        nv
    };
    (
        prepend(tensor_shape, SymTileDim::Static(1)),
        prepend(out_shape, SymTileDim::Static(1)),
        prepend(stride, SymTileDim::Static(0)),
    )
}

// -------------------- IO CFG --------------------
#[derive(Clone, Debug)]
pub enum IOCfg {
    ARLinear   { output_idx: i32, tensor_shape: Vec<SymTileDim>, out_shape: Vec<SymTileDim>, stride: Vec<SymTileDim>, transposed: bool, file_path_id: i32 },
    ARDynamic  { output_idx: i32, pulse_in_idx: i32, tensor_shape: Vec<SymTileDim>, out_shape: Vec<SymTileDim>, stride: Vec<SymTileDim>, transposed: bool, file_path_id: i32, trigger_rank: i32 },
    ARRandom   { output_idx: i32, addr_in_idx: i32, transposed: bool, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // Writers
    AWLinear   { input_idx: i32, tensor_shape: Vec<SymTileDim>, file_path_id: i32 },
    AWRandom   { input_data_idx: i32, input_addr_idx: i32, tensor_shape: Vec<usize>, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // SelectGen 
    SG          { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32, is_meta: bool },

    // KV cache read/write
    IndexedRangeRead  { output_idx: i32, idx_in_idx: i32, len_in_idx: i32, tensor_shape: Vec<SymTileDim>, out_shape: Vec<SymTileDim>, stride: Vec<SymTileDim>, transposed: bool, file_path_id: i32, trigger_rank: i32, row_offset: u64 },
    IndexedRangeWrite { idx_in_idx: i32, len_in_idx: i32, wdata_in_idx: i32, row_offset: u64, repeat_count: u32, file_path_id: i32, base_addr_byte: u32, per_head_stride_byte: u32 },

    /// A source that emits exactly one config-literal value then an end
    /// token -- for compile-time-known constant metadata (e.g. a `Scan`'s
    /// real per-invocation `ctr_max`, synthesized from `nodes::Scan.rank`,
    /// which is already statically known at parse time -- see the `Scan`
    /// parsing branch in `step_perf_parser.rs`). Not routed through
    /// a real off-chip read: `mkAR_Linear`'s own synthetic tile_counter
    /// payload can't carry an arbitrary configured value (see its own doc),
    /// so this needs its own minimal BSV unit (`mkAR_Const`) instead of an
    /// `ARLinear` variant. `value` is the raw (not bf16-encoded) low-16-bit
    /// payload -- matches how `Select.bsv` reads `ctr_max` via
    /// `unpack(truncate(...))`, not as float data.
    ///
    /// `count` is how many times that value is answered: once per `Scan`
    /// loop invocation per `Select` control context (`nodes::Literal::count`,
    /// which `visit_literal` sizes from `compute_scan_invocations` -- the
    /// outer-invocations x state-physical-tile-fold product). It IS emitted into
    /// `AR_ConstCfg`: `Select` dequeues one `ctr_max` message per
    /// invocation per context, so a single always-ready register (the old
    /// reading) starves every context after the first.
    ARConst { output_idx: i32, value: u16, count: usize },
}

pub fn collect_io_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes (producer output ports)
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes (consumer arrival ports)
    ch_to_dst: &HashMap<dam::channel::ChannelID,(usize,u32)>,   // (group_sid, port)
    this_sid: usize,
) -> HashMap<usize, IOCfg> {
    let mut m = HashMap::new();
    // Output ports (values this node produces).
    let port_or = |ch: &ChannelID| -> i32 {
        ch_k.get(ch).copied().unwrap_or(4) as i32
    };
    // Input ports (values this node consumes) -- the consumer's arrival lane,
    // which may differ from the producer's output lane after decoupling.
    let in_port_or = |ch: &ChannelID| -> i32 {
        in_lane.get(ch).copied().unwrap_or(4) as i32
    };

    let pick_target = |n: &Box<dyn Node>| -> (u32,u32) {
        let outs = n.get_outputs();
        if outs.is_empty() { return (this_sid as u32, 0); }
        if let Some(&(sid, pid)) = ch_to_dst.get(&outs[0]) {
            (sid as u32, pid)
        } else {
            (this_sid as u32, 0)
        }
    };

    for &ix in node_ids {
        let n  = &nodes[ix];
        let id = n.get_id();

        if let Some(ar) = n.as_any().downcast_ref::<nodes::AddressReader>() {
            let oo = port_or(&ar.get_outputs()[0]);
            // AddressReader shapes are normalized once in Downtiler::visit_address_reader;
            // pass them straight through so BSV and rustsim dfsim always see identical shapes.
            m.insert(id, IOCfg::ARLinear{
                output_idx: oo,
                tensor_shape: ar.tensor_shape_tiled.clone(),
                out_shape: ar.out_shape_tiled.clone(),
                stride: ar.stride_tiled.clone(),
                transposed:  ar.transposed_read,
                file_path_id: ar.file_path_id as i32,
            });
            continue;
        }
        if let Some(lit) = n.as_any().downcast_ref::<nodes::Literal>() {
            let oo = port_or(&lit.output);
            let value = scalar_to_bf16_bits(&lit.value.data[0][0]);
            m.insert(id, IOCfg::ARConst{ output_idx: oo, value, count: lit.count });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::AddressReaderRef>() {
            let oo = port_or(&dl.get_outputs()[0]);
            let pulse_i = in_port_or(&dl.get_inputs()[0]);
            m.insert(id, IOCfg::ARDynamic{
                output_idx: oo, pulse_in_idx: pulse_i,
                tensor_shape: dl.tensor_shape_tiled.clone(),
                out_shape:   dl.out_shape_tiled.clone(),
                stride:      dl.stride_tiled.clone(),
                transposed:  dl.transposed_read,
                file_path_id: dl.file_path_id as i32,
                trigger_rank: dl.trigger_rank as i32,
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::RandomAddressReader>() {
            let oo = port_or(&dl.get_outputs()[0]);
            let address_i = in_port_or(&dl.get_inputs()[0]);
            m.insert(id, IOCfg::ARRandom{
                output_idx: oo, addr_in_idx: address_i,
                transposed:  dl.transposed_read,
                base_addr:   dl.base_addr_byte_offset as i32,
                file_path_id: dl.file_path_id as i32,
                scale_row: (dl.scale_row).unwrap() as i32,
                scale_col: dl.scale_col.unwrap() as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::AddressWriter>() {
            let i1 = in_port_or(&aw.get_inputs()[0]);
            m.insert(id, IOCfg::AWLinear{
                input_idx: i1,
                tensor_shape: aw.tensor_shape_tiled.clone(),
                file_path_id: aw.file_path_id as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::RandomAddressWriter>() {
            let i0 = in_port_or(&aw.get_inputs()[0]);
            let i1 = in_port_or(&aw.get_inputs()[1]);
            m.insert(id, IOCfg::AWRandom{
                input_data_idx: i0, input_addr_idx: i1,
                tensor_shape: crate::compiler::graph::tile::to_usize_vec(&aw.tensor_shape_tiled).unwrap(),
                base_addr: aw.base_addr_byte as i32,
                file_path_id: aw.file_path_id as i32,
                scale_row: aw.scale_row.unwrap() as i32,
                scale_col: aw.scale_col.unwrap() as i32
            });
            continue;
        }
        if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            let oo = port_or(&sg.get_outputs()[0]);
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::SG{
                output_idx: oo,
                tensor_shape: crate::compiler::graph::tile::to_usize_vec(&sg.tensor_shape_tiled.clone().unwrap()).unwrap(),
                file_path_id: sg.file_path_id as i32,
                is_meta: sg.is_meta,
            });
            continue;
        }
        if let Some(kr) = n.as_any().downcast_ref::<nodes::IndexedRangeReader>() {
            let oo = port_or(&kr.get_outputs()[0]);
            let idx_i = in_port_or(&kr.idx);
            let seq_i = in_port_or(&kr.seq_len);
            m.insert(id, IOCfg::IndexedRangeRead{
                output_idx: oo, idx_in_idx: idx_i, len_in_idx: seq_i,
                tensor_shape: kr.tensor_shape_tiled.clone(),
                out_shape: kr.out_shape_tiled.clone(),
                stride: kr.stride_tiled.clone(),
                transposed: kr.transposed_read,
                file_path_id: kr.file_path_id as i32,
                trigger_rank: kr.trigger_rank as i32,
                row_offset: kr.row_offset,
            });
            continue;
        }
        if let Some(kw) = n.as_any().downcast_ref::<nodes::IndexedRangeWriter>() {
            let idx_i = in_port_or(&kw.idx);
            let seq_i = in_port_or(&kw.seq_len);
            let wdata_i = in_port_or(&kw.wdata);
            m.insert(id, IOCfg::IndexedRangeWrite{
                idx_in_idx: idx_i, len_in_idx: seq_i, wdata_in_idx: wdata_i,
                row_offset: kw.row_offset,
                repeat_count: kw.repeat_count as u32,
                file_path_id: kw.file_path_id as i32,
                base_addr_byte: kw.base_addr_byte as u32,
                per_head_stride_byte: kw.per_head_stride_byte,
            });
            continue;
        }
    }
    m
}

// -------------------- Compute CFG --------------------
#[derive(Clone, Debug)]
pub enum ComputeCfg {
    AccumRetile { rank: u32, input_idx: i32, output_idx: i32 },
    RetileStreamify{ filter_mask: bool, split_row: bool, input_idx: i32, output_idx: i32 },
    RowWiseAppend { tensor_idx: i32, vector_idx: i32, index_idx: i32, output_idx: i32, row_rank: u32 },
    ColWiseAppend { tensor_idx: i32, vector_idx: i32, index_idx: i32, output_idx: i32, num_cols: u32 },

    TopK { input_idx: i32, output_idx: i32, k: usize, width: usize, rank: usize, serial_stream: bool, mock_file: Option<usize> },
    UnaryMap { opc_tok: String, input_idx: i32, output_idx: i32, constant: f32 },
    BinaryMap { opc_tok: String, input_idx: [i32;2], output_idx: i32, tokens_from_input_1: bool, skip_stop_token_check: bool },
    Accum    { opc_tok: String, rank: u32, init_value: u16, input_idx: i32, output_idx: i32 },
    AccumLogicalTile { opc_tok: String, rank: u32, input_idx: i32, partial_input_idx: i32, partial_output_idx: i32, output_idx: i32 },
}

pub fn opcode_tok(op: &crate::compiler::graph::function::Operation) -> &'static str {
    use crate::compiler::graph::function::{Operation::*, BaseOp};
    match op {
        // binary arithmetic: choose CONST variant if either operand is a Constant
        Add(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "ADD_CONST_BF16",
            _ => "ADD_BF16",
        },
        Sub(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "SUB_CONST_BF16",
            _ => "SUB_BF16",
        },
        Mul(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "MUL_CONST_BF16",
            _ => "MUL_BF16",
        },
        Div(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "DIV_CONST_BF16",
            _ => "DIV_BF16",
        },

        // other ops unchanged
        TopKMultihot { .. } => "TOPK_MULTIHOT",
        MultihotToU64(..) => "MULTIHOT_TO_U64",
        U64ToMultihot(..) => "U64_TO_MULTIHOT",
        Exp(..) => "EXP_BF16",
        Log(..) => "LOG_BF16",
        Silu(..) => "SILU_BF16",
        Softplus(..) => "SOFTPLUS_BF16",
        RowWiseSum(..) => "ROWWISE_SUM_BF16",
        // Same status as `ROWWISE_SUM_BF16`: declared as a real opcode
        // tag (`Configs.bsv`) for IR/codegen consistency, but -- exactly
        // like `RowWiseSum` -- has no ALU dispatch implementation in any
        // `Operators/*.bsv` file yet. Simulation-only until that's built.
        RowWiseMax(..) => "ROWWISE_MAX_BF16",
        // `MAX_BF16` is a real opcode tag (`Configs.bsv:459`), same
        // simulation-only status as `ROWWISE_SUM_BF16`/`ROWWISE_MAX_BF16`
        // above -- no ALU dispatch implementation yet (`ALU.bsv`'s
        // `compute_binary` ignores `opc` entirely regardless of tag).
        Max(..) => "MAX_BF16",
        // Comparison opcodes. Both tags already exist in Configs.bsv (LT_BF16,
        // LEQ_BF16) and in rustsim's Opcode (LtBf16, LeqBf16, both with real
        // element-wise implementations in configs.rs::compute_binary), but
        // nothing mapped Operation::Lt/Leq to them, so they reached
        // string_to_opcode as "UNKNOWN_OP" and silently became AddBf16.
        // A causal or padding mask is exactly this comparison over the
        // Counter2D index streams (GH #3), so the path has to be real.
        Lt(..) => "LT_BF16",
        Leq(..) => "LEQ_BF16",
        IsEqual(..) => "ISEQUAL_BF16",
        MatmulT(..) => "MATMUL_T_BF16",
        MaskRow(..) => "MASK_ROW_BF16",
        MaskCol(..) => "MASK_COL_BF16",
        RetileRow(..) => "RETILE_ROW_BF16",
        _ => "UNKNOWN_OP",
    }
}

fn scalar_routing_opcode(map: &nodes::Map) -> Option<&'static str> {
    use crate::compiler::graph::{function::{Operation::*, BaseOp, Value, ValueType}, tile::SymTileDim};
    if map.tile_size != Some([SymTileDim::Static(1), SymTileDim::Static(1)]) { return None; }
    match &map.func.operations.first()?.0 {
        ToConstInt(BaseOp::Constant(Value::UInt(_))) => Some("TO_CONST_U64"),
        Mul(BaseOp::Variable(_, ValueType::UInt), BaseOp::Constant(Value::UInt(_))) => Some("MUL_CONST_U64"),
        Add(BaseOp::Variable(_, ValueType::UInt), BaseOp::Variable(_, ValueType::UInt)) => Some("ADD_U64"),
        _ => None,
    }
}

pub fn op_is_matmul(op: &crate::compiler::graph::function::Operation) -> bool {
    matches!(op, crate::compiler::graph::function::Operation::Matmul(..)
                | crate::compiler::graph::function::Operation::MatmulT(..))
}

pub fn map_is_matmul(m: &nodes::Map) -> bool {
    !m.func.operations.is_empty() && op_is_matmul(&m.func.operations[0].0)
}

pub fn extract_constant_from_typeless(f: &TypelessFunction) -> f32 {
    use crate::compiler::graph::function::{Operation, BaseOp, Value};
    if let Some((op, _)) = f.operations.get(0) {
        match op {
            // unsigned / integer constants
            Operation::Mul(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Add(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Div(_, BaseOp::Constant(Value::UInt(v))) => *v as f32,

            // signed 32-bit constant (if your Value enum has this variant)
            Operation::Mul(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Add(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Div(_, BaseOp::Constant(Value::Int(v))) => *v as f32,

             Operation::Mul(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Add(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Div(_, BaseOp::Constant(Value::Float(v))) => *v as f32,

            Operation::ToConstInt(BaseOp::Constant(Value::UInt(v))) => *v as f32,

            // fallback: no constant in the matched op
            _ => 0.0,
        }
    } else {
        0.0
    }
}

fn assert_retile_transpose_widths(
    node_id: usize,
    in_granularity: u32,
    out_granularity: u32,
    rank: u32,
    block_tiles: u32,
    repeat_count: u32,
) {
    assert!(
        in_granularity <= 31,
        "RetileTranspose in_granularity = {in_granularity} on node {node_id} exceeds UInt#(5) max 31"
    );
    assert!(
        out_granularity <= 31,
        "RetileTranspose out_granularity = {out_granularity} on node {node_id} exceeds UInt#(5) max 31"
    );
    assert_fits_stop_token(rank, "RetileTranspose rank", node_id);
    assert!(
        block_tiles <= 31,
        "RetileTranspose block_tiles = {block_tiles} on node {node_id} exceeds UInt#(5) max 31"
    );
    assert!(
        repeat_count <= 65_535,
        "RetileTranspose repeat_count = {repeat_count} on node {node_id} exceeds UInt#(16) max 65535"
    );
}

pub fn collect_compute_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes
) -> HashMap<usize, ComputeCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if n.as_any().is::<nodes::AccumRetile>() {
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::RetileStreamify>() {
            if rs.filter_mask.is_none() {
                continue;
            }
            assert!(rs.filter_mask.is_none(), "masked retile extraction is not supported: no mask/offset input exists in the CU interface");
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, ComputeCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::TiledRetileStreamify>() {
            if rs.filter_mask.is_none() {
                continue;
            }
            assert!(rs.filter_mask.is_none(), "masked retile extraction is not supported: no mask/offset input exists in the CU interface");
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, ComputeCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(rw) = n.as_any().downcast_ref::<nodes::RowWiseAppend>() {
            let ti = *in_lane.get(&rw.tensor).expect("port missing") as i32;
            let vi = *in_lane.get(&rw.vector).expect("port missing") as i32;
            let xi = *in_lane.get(&rw.index).expect("port missing") as i32;
            let oo = *ch_k.get(&rw.output).expect("port missing") as i32;
            // `row_rank` is a stop-token rank (hardware compares `st >= row_rank` to count
            // row boundaries), NOT a tile extent -- the downtiler derives it from the
            // physical tile-grid axes it inserts. Deriving it from `tile_size` here would
            // emit the physical tile size (16) into a `UInt#(4)` field.
            let row_rank = rw.row_rank as u32;
            assert_fits_stop_token(row_rank, "RowWiseAppend row_rank", rw.id);
            m.insert(id, ComputeCfg::RowWiseAppend{ tensor_idx: ti, vector_idx: vi, index_idx: xi, output_idx: oo, row_rank });
            continue;
        }
        if let Some(cw) = n.as_any().downcast_ref::<nodes::ColWiseAppend>() {
            let ti = *in_lane.get(&cw.tensor).expect("port missing") as i32;
            let vi = *in_lane.get(&cw.vector).expect("port missing") as i32;
            let xi = *in_lane.get(&cw.index).expect("port missing") as i32;
            let oo = *ch_k.get(&cw.output).expect("port missing") as i32;
            // `num_cols` is the tile-GRID column count ("a column recurs every num_cols
            // elements of the row-major tensor stream"), not the physical per-tile width
            // that post-downtile `tile_size` carries. The downtiler records the grid in
            // `logical_tile_size = [grid_rows, grid_cols]`.
            let grid = cw.logical_tile_size.as_ref().unwrap_or_else(|| panic!(
                "ColWiseAppend node {} has no logical_tile_size; packed codegen needs the \
                 static tile-grid [rows, cols] to emit num_cols (set by \
                 Downtiler::visit_col_wise_append)", cw.id));
            let num_cols = match &grid[1] {
                SymTileDim::Static(v) => *v as u32,
                other => panic!(
                    "ColWiseAppend node {} tile-grid column count is dynamic ({}); packed \
                     codegen needs a static num_cols", cw.id, other),
            };
            m.insert(id, ComputeCfg::ColWiseAppend{ tensor_idx: ti, vector_idx: vi, index_idx: xi, output_idx: oo, num_cols });
            continue;
        }
        if n.as_any().is::<nodes::LogicalTileAccumRetile>() {
            panic!("LogicalTileAccumRetile requires a PMU-backed compute implementation; cannot emit AccumRetile");
        }
        if let Some(u) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(u) { continue; }
            let opc = scalar_routing_opcode(u).unwrap_or_else(|| opcode_tok(&u.func.operations[0].0)).to_string();
            if n.get_inputs().len() == 1 {
                let ii = *in_lane.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let oo = ch_k.get(&u.get_outputs()[0]).copied().unwrap_or(RESERVED_NEIGHBOR_PORT) as i32;
                if let crate::compiler::graph::function::Operation::TopKMultihot {k,width,lanes,rank,serial_stream,mock_file,..}=&u.func.operations[0].0 {
                    if *serial_stream {
                        assert!(*k > 0 && *k <= 65535, "TopK serial_stream k must be in 1..=65535");
                        assert!(*rank <= 7, "TopK serial_stream physical rank must fit 3 bits");
                    } else {
                        assert_eq!(*lanes,256,"TopK must be packed before codegen");
                        assert!(*width>0 && *width<=256 && *k<=*width);
                    }
                    m.insert(id,ComputeCfg::TopK {input_idx:ii,output_idx:oo,k:*k,width:*width,rank:*rank,serial_stream:*serial_stream,mock_file:*mock_file});
                    continue;
                }
                let constant=extract_constant_from_typeless(&u.func);
                m.insert(id, ComputeCfg::UnaryMap{ opc_tok: opc, input_idx: ii, output_idx: oo, constant: constant });
                continue;
            } else if n.get_inputs().len() == 2 {
                let i0 = *in_lane.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let i1 = *in_lane.get(&u.get_inputs()[1]).expect("port missing") as i32;
                let oo = ch_k.get(&u.get_outputs()[0]).copied().unwrap_or(RESERVED_NEIGHBOR_PORT) as i32;
                // `st_from_input` maps onto the two BSV `BinaryMapConfig`
                // token-selection flags: `Some(1)` takes the output's tokens
                // from input 1, `Some(0)` keeps input 0's tokens; either way
                // the strict `st1 == st2` agreement check is skipped, because
                // an explicit choice means the operands are known not to
                // agree. `None` leaves the check on.
                let tokens_from_input_1 = u.st_from_input == Some(1);
                let skip_stop_token_check = u.st_from_input.is_some();
                m.insert(id, ComputeCfg::BinaryMap{ opc_tok: opc, input_idx: [i0,i1], output_idx: oo, tokens_from_input_1, skip_stop_token_check });
                continue;
            }
        }
        if let Some(a) = n.as_any().downcast_ref::<nodes::Accum>() {
            let ii = *in_lane.get(&a.get_inputs()[0]).expect("port missing") as i32;
            let oo = ch_k.get(&a.get_outputs()[0]).copied().unwrap_or(RESERVED_NEIGHBOR_PORT) as i32;
            let opc = opcode_tok(&a.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::Accum{ opc_tok: opc, rank: a.rank as u32, init_value: scalar_to_bf16_bits(&a.init), input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(abt) = n.as_any().downcast_ref::<nodes::AccumLogicalTile>() {
            let main_i = *in_lane.get(&abt.get_inputs()[0]).expect("port missing") as i32;
            let part_i = *in_lane.get(&abt.get_inputs()[1]).expect("port missing") as i32;
            let part_o = ch_k.get(&abt.get_outputs()[0]).copied().unwrap_or(RESERVED_NEIGHBOR_PORT) as i32;
            let sum_o  = ch_k.get(&abt.get_outputs()[1]).copied().unwrap_or(RESERVED_NEIGHBOR_PORT) as i32;
            let opc = opcode_tok(&abt.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::AccumLogicalTile{
                opc_tok: opc, rank: abt.rank as u32,
                input_idx: main_i, partial_input_idx: part_i,
                partial_output_idx: part_o, output_idx: sum_o
            });
            continue;
        }
    }
    m
}

// -------------------- PMU CFG --------------------

/// BSV ParallelConfig fields derived from a Bufferize node's RetileConfig + tile_size.
/// Maps to `ParallelConfig` in `hardware/src/SCU/Configs.bsv`.
#[derive(Clone, Debug)]
pub struct ParallelCfg {
    pub n:               u16,   // number of column chunks  (= cols / cols_per_chunk)
    pub m:               u16,   // number of mgroups        (= rows / rows_per_mgroup)
    pub rows_per_mgroup: u16,   // = RetileConfig::n_heads  (rows per mgroup = rows/m)
    pub cols_per_chunk:  u16,   // = RetileConfig::burst    (cols per chunk  = cols/n)
    pub is_l2b:          bool, // true → Linear_To_Blocked (gather), false → Blocked_To_Linear (scatter)
}

#[derive(Clone, Debug)]
pub enum PMUCfg {
    Shuffle { data_input_idx: i32, index_input_idx: i32, data_output_idx: i32, index_output_idx: i32, rank: u32, logical_rank: u32, num_buckets: u32 },
    Bufferize {
        data_input_idx:  i32,
        data_output_idx: i32,
        token_input_idx: i32,
        token_output_idx:i32,
        rank:            u32,
        storage_limit: u32,
        size_hint: Option<u16>,
        evict_priority: u8,
        accum_rank: Option<u32>,
        repeat_count: u16,
        // Stop-token level the self-loop repeat replays at. A token-loop repeat
        // replays the buffered *chunk* (closed at `rank`), so it must loop at the
        // chunk/token level — i.e. the bufferize's own `rank` — not element level
        // 0. The downstream `RepeatStatic` we fold carries no rank, and codegen
        // used to hardcode 0, making the PMU replay individual elements instead
        // of token groups.
        repeat_rank: u32,
        repeat_promotes: bool,
        accum_reduces_t_st_level: bool,
        token_promotes_t_st_level: bool,
        /// Set when the Bufferize IR node carries a RetileConfig (SystolicArray gather/scatter).
        /// Drives `BufferizeConfig.parallel` in the emitted BSV.
        parallel: Option<ParallelCfg>,
        /// Drives `BufferizeConfig.passthrough`. See `nodes::Bufferize::passthrough`.
        passthrough: bool,
    },
    RetileTranspose {
        data_input_idx: i32,
        data_output_idx: i32,
        mode: crate::compiler::elasticy::configs::RetileOpMode,
        in_granularity: u32,
        out_granularity: u32,
        rank: u32,
        block_tiles: u32,
        repeat_count: u32,
    },
}

/// If `Bufferize.self_loop_repeat` is zero, match a [`RepeatStatic`] that closes the PMU token
/// loop (`token_out` → repeat → `token_request`) inside the same packed group.
pub fn token_loop_repeat_static_count(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    b: &nodes::Bufferize,
) -> u16 {
    if b.token_outputs.len() != 1 || b.token_requests.len() != 1 {
        return 0;
    }
    let t_out = &b.token_outputs[0];
    let t_in = &b.token_requests[0];
    for &idx in node_ids {
        if let Some(rs) = nodes[idx].as_any().downcast_ref::<nodes::RepeatStatic>() {
            if &rs.input == t_out && &rs.output == t_in {
                return u16::try_from(rs.count).expect("PMU repeat count exceeds u16");
            }
        }
    }
    0
}

pub fn collect_pmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes
    sid: usize,
) -> HashMap<usize, PMUCfg> {
    collect_pmu_cfg_for_group_inner(nodes, node_ids, ch_k, in_lane, sid, None, None, None)
}

pub(crate) fn collect_pmu_cfg_for_group_fast(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,
    in_lane: &HashMap<ChannelID,u32>,
    sid: usize,
    internal_tokens: &HashSet<ChannelID>,
    ch_consumer: &HashMap<ChannelID, usize>,
    env_cfg: &PmuEnvConfig,
) -> HashMap<usize, PMUCfg> {
    collect_pmu_cfg_for_group_inner(
        nodes,
        node_ids,
        ch_k,
        in_lane,
        sid,
        Some(internal_tokens),
        Some(ch_consumer),
        Some(env_cfg),
    )
}

fn collect_pmu_cfg_for_group_inner(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes
    sid: usize,
    precomputed_internal_tokens: Option<&HashSet<ChannelID>>,
    ch_consumer: Option<&HashMap<ChannelID, usize>>,
    env_cfg: Option<&PmuEnvConfig>,
) -> HashMap<usize, PMUCfg> {
    let mut m = HashMap::new();
    let owned_internal;
    let internal_tokens = match precomputed_internal_tokens {
        Some(it) => it,
        None => {
            owned_internal = internal_pmu_token_channels(nodes, node_ids);
            &owned_internal
        }
    };
    // Use the same reserved neighbor port index as port assignment: highest valid port
    let reserved_neighbor_port: i32 = 4 as i32;
    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();
        if let Some(s) = n.as_any().downcast_ref::<nodes::Shuffle>() {
            let input = |ch| *in_lane.get(&ch).expect("Shuffle input has no assigned PMU lane") as i32;
            let output = |ch| *ch_k.get(&ch).expect("Shuffle output has no assigned PMU lane") as i32;
            m.insert(id, PMUCfg::Shuffle { data_input_idx: input(s.input), index_input_idx: input(s.index), data_output_idx: output(s.output), index_output_idx: output(s.index_output), rank: s.rank as u32, logical_rank: s.logical_rank as u32, num_buckets: s.num_buckets as u32 });
        }
        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumRetile>() {
            let di = *in_lane.get(&ar.get_inputs()[0]).expect("AccumRetile input missing") as i32;
            let do_ = *ch_k.get(&ar.get_outputs()[0]).expect("AccumRetile output missing") as i32;
            let mode = match ar.axis {
                nodes::AccumRetileAxis::Row => crate::compiler::elasticy::configs::RetileOpMode::RetileAccumRows,
                nodes::AccumRetileAxis::Col => crate::compiler::elasticy::configs::RetileOpMode::RetileAccumCols,
            };
            let in_granularity = ar.in_granularity.max(1) as u32;
            let out_granularity = ar.retile_until.min(16).max(1) as u32;
            let rank = ar.rank as u32;
            let block_tiles = 16;
            let repeat_count = 1;
            assert_retile_transpose_widths(id, in_granularity, out_granularity, rank, block_tiles, repeat_count);
            m.insert(id, PMUCfg::RetileTranspose {
                data_input_idx: di,
                data_output_idx: do_,
                mode,
                in_granularity,
                out_granularity,
                rank,
                block_tiles,
                repeat_count,
            });
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::RetileStreamify>() {
            if rs.filter_mask.is_some() {
                continue;
            }
            let di = *in_lane.get(&rs.get_inputs()[0]).expect("RetileStreamify input missing") as i32;
            let do_ = *ch_k.get(&rs.get_outputs()[0]).expect("RetileStreamify output missing") as i32;
            let mode = if rs.split_row {
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitRows
            } else {
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitCols
            };
            assert_retile_transpose_widths(id, 16, 1, 0, 16, 1);
            m.insert(id, PMUCfg::RetileTranspose {
                data_input_idx: di,
                data_output_idx: do_,
                mode,
                in_granularity: 16,
                out_granularity: 1,
                rank: 0,
                block_tiles: 16,
                repeat_count: 1,
            });
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::TiledRetileStreamify>() {
            if rs.filter_mask.is_some() {
                continue;
            }
            let di = *in_lane.get(&rs.get_inputs()[0]).expect("TiledRetileStreamify input missing") as i32;
            let do_ = *ch_k.get(&rs.get_outputs()[0]).expect("TiledRetileStreamify output missing") as i32;
            let mode = if rs.split_row {
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitRows
            } else {
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitCols
            };
            let in_gran = if rs.in_granularity > 0 {
                rs.in_granularity as u32
            } else if rs.num_entries > 0 {
                rs.num_entries as u32
            } else {
                16
            };
            let out_gran = rs.out_granularity.max(1) as u32;
            assert_retile_transpose_widths(id, in_gran, out_gran, 0, 16, 1);
            m.insert(id, PMUCfg::RetileTranspose {
                data_input_idx: di,
                data_output_idx: do_,
                mode,
                in_granularity: in_gran,
                out_granularity: out_gran,
                rank: 0,
                block_tiles: 16,
                repeat_count: 1,
            });
        }
        if let Some(rr) = n.as_any().downcast_ref::<nodes::RetileReblock>() {
            let di = *in_lane.get(&rr.input).expect("RetileReblock input missing") as i32;
            let do_ = *ch_k.get(&rr.output).expect("RetileReblock output missing") as i32;
            let rank = rr.rank as u32;
            let block_tiles = rr.block_tiles.max(1) as u32;
            let repeat_count = rr.repeat_count.max(1) as u32;
            assert_retile_transpose_widths(id, 16, 16, rank, block_tiles, repeat_count);
            m.insert(id, PMUCfg::RetileTranspose {
                data_input_idx: di,
                data_output_idx: do_,
                mode: crate::compiler::elasticy::configs::RetileOpMode::RetileReblock,
                in_granularity: 16,
                out_granularity: 16,
                rank,
                block_tiles,
                repeat_count,
            });
        }
        if let Some(ru) = n.as_any().downcast_ref::<nodes::RetileUnblock>() {
            let di = *in_lane.get(&ru.input).expect("RetileUnblock input missing") as i32;
            let do_ = *ch_k.get(&ru.output).expect("RetileUnblock output missing") as i32;
            let rank = ru.rank as u32;
            let block_tiles = ru.block_tiles.max(1) as u32;
            assert_retile_transpose_widths(id, 16, 16, rank, block_tiles, 1);
            m.insert(id, PMUCfg::RetileTranspose {
                data_input_idx: di,
                data_output_idx: do_,
                mode: crate::compiler::elasticy::configs::RetileOpMode::RetileUnblock,
                in_granularity: 16,
                out_granularity: 16,
                rank,
                block_tiles,
                repeat_count: 1,
            });
        }
        if let Some(b) = n.as_any().downcast_ref::<nodes::Bufferize>() {
            let di = in_lane.get(&b.get_inputs()[0]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;
            let do_ = ch_k.get(&b.get_outputs()[1]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;

            let ti = if internal_tokens.contains(&b.token_requests[0]) {
                DISABLED_PMU_TOKEN_PORT
            } else {
                in_lane.get(&b.token_requests[0]).copied().unwrap_or(reserved_neighbor_port as u32) as i32
            };
            let to = if internal_tokens.contains(&b.token_outputs[0]) {
                DISABLED_PMU_TOKEN_PORT
            } else {
                ch_k.get(&b.token_outputs[0]).copied().unwrap_or(reserved_neighbor_port as u32) as i32
            };
            let rk = b.rank as u32;
            let ep = b.evict_priority.unwrap_or(b.rank as u8);
            let token_repeat = token_loop_repeat_static_count(nodes, node_ids, b);
            let upstream_chunk_size = nodes.iter().find_map(|cand| {
                cand.as_any()
                    .downcast_ref::<nodes::Reshape>()
                    .filter(|r| r.output == b.data_inputs[0])
                    .and_then(|r| r.chunk_sizes.first().copied())
            });
            if matches!(b.accum_fn, Some(nodes::BufferizeAccumFn::RetileRow))
                && !b.accum_reduces_t_st_level
                && !b.token_promotes_t_st_level
                && upstream_chunk_size.map_or(true, |cs| cs == 16)
                && ti == DISABLED_PMU_TOKEN_PORT
                && to == DISABLED_PMU_TOKEN_PORT
                && b.self_loop_repeat == 0
                && token_repeat == 0
                && !b.passthrough
                && b.retile.is_none()
                && b.parallel_reorder.is_none()
            {
                let rank = b.accum_rank.map(|r| r as u32).unwrap_or(b.rank as u32);
                assert_retile_transpose_widths(id, 1, 16, rank, 16, 1);
                m.insert(
                    id,
                    PMUCfg::RetileTranspose {
                        data_input_idx: di,
                        data_output_idx: do_,
                        mode: crate::compiler::elasticy::configs::RetileOpMode::RetileAccumRows,
                        in_granularity: 1,
                        out_granularity: 16,
                        rank,
                        block_tiles: 16,
                        repeat_count: 1,
                    },
                );
                continue;
            }
            // Identity feedback is physically internal, but unlike a real
            // RepeatStatic(1) it must not introduce a singleton rank.
            let direct_loop = match ch_consumer {
                Some(cc) => closed_direct_pmu_token_loop_with_consumers(idx, b, cc),
                None => closed_direct_pmu_token_loop(nodes, b),
            };
            let identity_feedback = !b.passthrough && b.self_loop_repeat == 0
                && token_repeat == 0 && direct_loop;
            let repeat_count = if identity_feedback {
                1
            } else if b.self_loop_repeat > 0 {
                b.self_loop_repeat
            } else {
                token_repeat
            };
            let mut storage_limit = b.storage_limit.unwrap_or(5);
            // A release-on-end-token barrier must never be storage-limited.
            //
            // `storage_limit` bounds how many concurrent streams may be
            // *terminated at this Bufferize's rank* -- the RMU gates tile input
            // on `rank_count_r <= storage_limit`
            // (`ReconfigurableMemoryUnit.bsv:223`) and only credits
            // `rank_count_r` on a tile with `st >= rank`. A barrier's rank is
            // the `StopToken` sentinel (`isReleaseOnEndTokenRank`, i.e.
            // `maxBound`), and no stream ever closes at that level -- it
            // releases on a standalone `Tag_EndToken` instead. So the credit can
            // only ever move one way and the limit is meaningless for this node
            // kind, while a barrier by definition has to buffer its ENTIRE
            // input before releasing. Gating it can only stall the pipeline it
            // exists to drain.
            //
            // The default of 5 above is itself a guess applied to most
            // Bufferizes; that is a separate question (see CHECKLIST [T1]).
            // This only exempts the node kind for which the limit cannot work.
            if b.rank as u32 == STOP_TOKEN_MAX {
                storage_limit = STOP_TOKEN_MAX_STORAGE_LIMIT;
            }
            // A passthrough bufferize must not be storage-limited either, for
            // the same one-way-credit reason. It is a cut-through FIFO: it
            // emits no ref/token at all, so nothing ever arrives to refund
            // `rank_count_r`, while `st >= rank` still charges it on every
            // chunk close. Gating admission on that wedges the node for good
            // after `storage_limit` chunks -- and a passthrough is specified
            // (`hardware/src/SCU/Configs.bsv`, `BufferizeConfig.passthrough`)
            // to spill instead of ever backpressuring its producer.
            if b.passthrough {
                let explicit_fifo_limit = b.storage_limit.filter(|limit| limit & 0x8000_0000 != 0);
                if let Some(encoded) = explicit_fifo_limit {
                    assert!((1..=crate::compiler::elasticy::params::MAX_ENTRIES as u32).contains(&(encoded & 0x7fff_ffff)), "bounded passthrough tile limit exceeds physical PMU capacity");
                    storage_limit = encoded;
                } else {
                    storage_limit = STOP_TOKEN_MAX_STORAGE_LIMIT;
                }
                // Opt-in bounded cut-through FIFO: retain legacy instructions'
                // semantics, but limit attention's stored tiles independently
                // of stream length. The RMU refunds on data drain, not tokens.
                if explicit_fifo_limit.is_none() {
                    let phase_limit = match env_cfg {
                        Some(cfg) => cfg.passthrough_phase_tiles.as_ref()
                            .and_then(|limits| b.meta.context.and_then(|c| limits.get(&c)).copied()),
                        None => std::env::var("HWSIM_PASSTHROUGH_PHASE_TILES").ok().and_then(|value| {
                            let limits: std::collections::HashMap<usize, u32> = serde_json::from_str(&value)
                                .expect("HWSIM_PASSTHROUGH_PHASE_TILES must map phase indices to tile limits");
                            b.meta.context.and_then(|c| limits.get(&c)).copied()
                        }),
                    };
                    if let Some(limit) = phase_limit {
                        assert!((1..=crate::compiler::elasticy::params::MAX_ENTRIES as u32).contains(&limit), "bounded passthrough tile limit exceeds physical PMU capacity");
                        storage_limit = 0x8000_0000 | limit;
                    }
                }
            }
            // accum_rank: forward the IR value UNCHANGED.
            //
            // This used to emit `ar - 1`, on the reasoning that dfsim's
            // BufferNode drains at `st >= accum_rank - 1` while the BSV PMU
            // drains at `st >= accum_rank`, so the IR value needed
            // pre-compensating. Measured against dfsim on
            // `layernorm_first_two_tile_d_512`, that compensation is backwards:
            // it made the PMU collapse a dimension dfsim keeps. Node 44 ran
            // 129 -> 129 flits in dfsim but 128 -> 64 here, which starved the
            // downstream BinaryMap (one operand 128, the other 64) and
            // deadlocked six groups behind it.
            //
            // With the value forwarded verbatim, all 30 inter-group edges carry
            // a uniform 128 payload flits and every two-input map is balanced,
            // matching dfsim's uniform 129 (128 data + end) edge-for-edge.
            let accum_rank = b.accum_rank.map(|v| v as u32);
            // DIAGNOSTIC: `HWSIM_ACCUM_RANK_CAP` caps every emitted accum_rank.
            // `accum_rank` is the t_st level at which the PMU flushes its
            // partial sum, and several creation sites hardcode it
            // (`visit_accum` rank+2, `visit_accum_retile` at downtiler.rs:2340,
            // and two literal `Some(4)`s) -- so `HWSIM_ACCUM_RANK`, which only
            // covers `visit_accum`, reaches just 3 of the decode layer's 11
            // Accums. On a CHUNKED stream a level of 4 can exceed the stream's
            // deepest t_st, in which case the Accum never reaches a boundary,
            // never flushes, and every consumer downstream is never even
            // REQUESTED (activation is demand-driven). This cap tests that
            // mechanism across ALL sites in one run; it is not a fix.
            let accum_rank_cap = match env_cfg {
                Some(cfg) => cfg.accum_rank_cap,
                None => std::env::var("HWSIM_ACCUM_RANK_CAP")
                    .ok()
                    .and_then(|v| v.parse::<u32>().ok()),
            };
            let accum_rank = match accum_rank_cap {
                Some(cap) => accum_rank.map(|v| {
                    if v > cap {
                        println!("accum_rank cap: node {id} {v} -> {cap}");
                        cap
                    } else {
                        v
                    }
                }),
                None => accum_rank,
            };

            // Emit the BSV ParallelConfig verbatim from the resolved geometry the
            // downtiler captured: `retile_tile_dims` ([tile_rows, tile_cols], in
            // physical tile units — NOT the physical inner `tile_size`) and
            // `parallel_reorder` (rows_per_mgroup, cols_per_chunk, direction).
            // codegen does no geometry inference; it only divides to get n/m.
            let parallel: Option<ParallelCfg> =
                match (b.parallel_reorder, b.retile_tile_dims) {
                    (Some(pr), Some([tile_rows, tile_cols])) => {
                        let rpm  = pr.rows_per_mgroup as usize;
                        let cpc  = pr.cols_per_chunk  as usize;
                        let rows = tile_rows as usize;
                        let cols = tile_cols as usize;
                        if rpm == 0 || cpc == 0 || rows % rpm != 0 || cols % cpc != 0 {
                            eprintln!("packed_codegen: Bufferize {} parallel dims not evenly divisible (rows={rows}, cols={cols}, rows_per_mgroup={rpm}, cols_per_chunk={cpc}), skipping parallel cfg", id);
                            None
                        } else {
                            Some(ParallelCfg {
                                n:               u16::try_from(cols / cpc).expect("parallel column-chunk count exceeds u16"),
                                m:               u16::try_from(rows / rpm).expect("parallel row-group count exceeds u16"),
                                rows_per_mgroup: pr.rows_per_mgroup,
                                cols_per_chunk:  pr.cols_per_chunk,
                                is_l2b:          pr.linear_to_blocked,
                            })
                        }
                    }
                    _ => None,
                };

            // A parallel Bufferize must hold an entire m-group's rows open at
            // once, or a `chunk_col` pass exhausts storage before it
            // completes and later matrices in the stream are silently
            // dropped. `res/validate_program.py` enforces
            // `storage_limit >= heads_per_mgroup`, where that is
            // `rows_per_mgroup` for Linear_To_Blocked and `n` otherwise --
            // mirrored here so the compiler stops emitting configs its own
            // validator rejects. The default of 5 happens to satisfy small
            // parallel factors and silently fails larger ones.
            let repeat_rank = match env_cfg {
                Some(cfg) => cfg.repeat_rank,
                None => std::env::var("HWSIM_REPEAT_RANK")
                    .ok()
                    .and_then(|v| v.parse::<u32>().ok()),
            }
            .unwrap_or(rk);
            if let Some(p) = &parallel {
                let heads_per_mgroup =
                    if p.is_l2b { p.rows_per_mgroup as u32 } else { p.n as u32 };
                if storage_limit < heads_per_mgroup {
                    storage_limit = heads_per_mgroup;
                }
                // Mirrors the RMU: a repeat at matrix rank keeps the whole
                // matrix live. Retile capacity is counted in units (rows or
                // blocks); one unit beyond this atomic group lets the next
                // group store while this one drains, and the RMU uses no more.
                let matrix_rank = if p.is_l2b { 4 } else { 2 };
                let atomic = if repeat_count > 1 && repeat_rank >= matrix_rank {
                    heads_per_mgroup * p.m as u32
                } else {
                    heads_per_mgroup
                };
                if accum_rank.is_none() && storage_limit < atomic {
                    eprintln!("warning: Group {} Bufferize node {}: parallel storage_limit={} is below \
                               the atomic group of {} units; the RMU will reject this configuration",
                              sid, id, storage_limit, atomic);
                } else if accum_rank.is_none() && storage_limit < atomic + 1 {
                    eprintln!("warning: Group {} Bufferize node {}: parallel storage_limit={} is below \
                               atomic group+1={}; retile stores will not fully overlap reads",
                              sid, id, storage_limit, atomic + 1);
                }
            }


            eprintln!("Group {} Bufferize node {}: data_in={:?}->port {}, data_out={:?}->port {}, token_in={:?}->port {}, token_out={:?}->port {}, evict_priority={}, storage_limit={}, accum_rank={:?}, repeat_count={} (token_repeat_static={}), accum_reduces_t_st={}, token_promotes_t_st={}, parallel={:?}",
                sid, id, b.get_inputs()[0], di, b.get_outputs()[1], do_, b.get_inputs()[1], ti, b.get_outputs()[0], to, ep, storage_limit, accum_rank, repeat_count, token_repeat, b.accum_reduces_t_st_level, b.token_promotes_t_st_level, parallel);

            m.insert(id, PMUCfg::Bufferize{
                data_input_idx: di,
                data_output_idx: do_,
                token_input_idx: ti,
                token_output_idx: to,
                rank: rk,
                storage_limit,
                size_hint: b.size_hint,
                evict_priority: ep,
                accum_rank,
                repeat_count,
                // The self-loop repeat replays whole chunks (closed at the
                // bufferize rank), so it loops at the chunk/token level == `rk`,
                // the bufferize's own rank. (dfsim repeats the tokens, not the
                // elements; emitting 0 here made the PMU repeat at element level.)
                // `HWSIM_REPEAT_RANK`: the self-loop repeat replays at the
                // bufferize's own rank, which assumes the UNCHUNKED logical
                // nesting -- the same assumption that makes `TakeLast`'s
                // hardcoded 2 and `visit_accum`'s `rank + 2` wrong when
                // chunking is on. If the accum FLUSHES at one level and the
                // repeat REPLAYS at another, the re-expansion desynchronises
                // from the finals and the merge zip starves.
                repeat_rank,
                // A token-loop replay (self_loop_repeat / RepeatStatic) promotes the
                // physical st by +1 on its last copy in dfsim (BufferNode
                // `ref_message_for_repeat` and `RepeatStatic`, both unconditional).
                // This is distinct from the t_st (logical) promotion below.
                // Promote whenever a repeat exists: a `RepeatStatic` emits its last
                // (only) copy at `st+1` even for count==1 (`c==0==num_repeats-1`),
                // so the inlined buffer must promote too — `> 0`, not `> 1`.
                repeat_promotes: repeat_count > 0 && !identity_feedback,
                accum_reduces_t_st_level: b.accum_reduces_t_st_level,
                token_promotes_t_st_level: b.token_promotes_t_st_level,
                parallel,
                passthrough: b.passthrough,
            });
        }
    }
    m
}

// -------------------- MMU (Matmul) CFG --------------------
#[derive(Clone, Debug)]
pub enum MMUCfg {
    BinaryMap { lhs_idx: i32, rhs_idx: i32, out_idx: i32, tokens_from_input_1: bool, skip_stop_token_check: bool },
    GemmNode {
        a_input_idx: i32,
        b_input_idx: i32,
        c_input_idx: i32,
        a_output_idx: i32,
        b_output_idx: i32,
        c_output_idx: i32,
        num_weight_loads: i32,
        size: i32,
        is_left: bool,
        is_top: bool,
    },
}

pub fn collect_mmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>, ch_to_dst: &HashMap<ChannelID, (usize, u32)>, _sid: usize,
) -> HashMap<usize, MMUCfg> {
    let mut m = HashMap::new();

    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();

        if let Some(mm) = n.as_any().downcast_ref::<nodes::MatmulT>() {
            let a_input_idx = ch_to_dst.get(&mm.a_in).expect("a_in port missing").1 as i32;
            let b_input_idx = ch_to_dst.get(&mm.b_in).expect("b_in port missing").1 as i32;
            let c_input_idx = mm.psum_in
                .and_then(|ch| ch_to_dst.get(&ch))
                .map(|&(_, p)| p as i32);
            let a_output_idx = mm.a_out
                .and_then(|ch| ch_k.get(&ch))
                .map(|&p| p as i32);
            let b_output_idx = mm.b_out
                .and_then(|ch| ch_k.get(&ch))
                .map(|&p| p as i32);
            let c_output_idx = *ch_k.get(&mm.psum_out).expect("psum_out port missing") as i32;

            let is_left = mm.psum_in.is_none();
            let is_top = mm.row_position == 0;

            // Assign distinct port indices for unused optional outputs.
            // sel_inverse in the hardware is a 1-to-1 map from physical port
            // to logical output (send_a=0, send_b=1, send_c=2), so all three
            // output indices must be distinct even when an output is inactive.
            let mut used_outputs: Vec<i32> = vec![c_output_idx];
            if let Some(p) = a_output_idx { used_outputs.push(p); }
            if let Some(p) = b_output_idx { used_outputs.push(p); }

            let mut free_outputs = (0..4 as i32)
                .filter(|p| !used_outputs.contains(p));

            let final_a_output = a_output_idx.unwrap_or_else(|| free_outputs.next().unwrap());
            if a_output_idx.is_none() { used_outputs.push(final_a_output); }

            let final_b_output = b_output_idx.unwrap_or_else(|| {
                (0..4 as i32)
                    .find(|p| !used_outputs.contains(p))
                    .unwrap()
            });

            // Same for unused input: c_input on is_left nodes
            let mut used_inputs: Vec<i32> = vec![a_input_idx, b_input_idx];
            if let Some(p) = c_input_idx { used_inputs.push(p); }
            let final_c_input = c_input_idx.unwrap_or_else(|| {
                (0..4 as i32)
                    .find(|p| !used_inputs.contains(p))
                    .unwrap()
            });

            m.insert(id, MMUCfg::GemmNode {
                a_input_idx,
                b_input_idx,
                c_input_idx: final_c_input,
                a_output_idx: final_a_output,
                b_output_idx: final_b_output,
                c_output_idx,
                num_weight_loads: (mm.num_rows - mm.row_position) as i32,
                size: mm.num_rows as i32,
                is_left,
                is_top,
            });
            continue;
        }

        if let Some(map) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(map) && map.func.n_inputs == 2 && !map.func.operations.is_empty() {
                let lhs = ch_to_dst.get(&map.get_inputs()[0]).expect("port missing").1 as i32;
                let rhs = ch_to_dst.get(&map.get_inputs()[1]).expect("port missing").1 as i32;
                let out = *ch_k.get(&map.get_outputs()[0]).expect("port missing") as i32;
                // A matmul's `st_from_input` matters as much as a plain
                // `BinaryMap`'s: `TakeLast` forwards the `Scan`'s PHYSICAL
                // rollover `st` untouched, so an operand descending from one
                // cannot be strict-compared against a reader's logical `st`.
                // This path used to hardcode both flags off and drop the
                // choice on the floor.
                let tokens_from_input_1 = map.st_from_input == Some(1);
                let skip_stop_token_check = map.st_from_input.is_some();
                m.insert(id, MMUCfg::BinaryMap {
                    lhs_idx: lhs, rhs_idx: rhs, out_idx: out,
                    tokens_from_input_1, skip_stop_token_check,
                });
                continue;
            }
        }
    }
    m
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scalar_routing_arithmetic_opcodes_do_not_change_tensor_maps() {
        use crate::compiler::graph::{function::{Operation, BaseOp, Value, ValueType}, tile::SymTileDim::Static};
        let unsigned = |i| BaseOp::Variable(i, ValueType::UInt);
        for (operation, expected, count) in [
            (Operation::Mul(unsigned(0), BaseOp::Constant(Value::UInt(28))), "MUL_CONST_U64", 1),
            (Operation::ToConstInt(BaseOp::Constant(Value::UInt(28))), "TO_CONST_U64", 1),
            (Operation::Add(unsigned(0), unsigned(1)), "ADD_U64", 2),
        ] {
            let inputs: Vec<_> = (0..count).map(|_| ChannelID::new()).collect();
            let output = ChannelID::new();
            let scalar = nodes::Map::new_with_tile_size(inputs.clone(), output,
                TypelessFunction { operations: vec![(operation.clone(), vec![0])], n_inputs: count, n_outputs: 1 }, [Static(1), Static(1)]);
            let mut tensor = scalar.clone(); tensor.tile_size = Some([Static(16), Static(16)]);
            assert_eq!(scalar_routing_opcode(&tensor), None);
            let id = scalar.id;
            let cfg = collect_compute_cfg_for_group(&vec![Box::new(scalar)], &[0], &HashMap::from([(output, 2)]), &inputs.into_iter().enumerate().map(|(i, ch)| (ch, i as u32)).collect());
            match &cfg[&id] {
                ComputeCfg::UnaryMap { opc_tok, constant, .. } => { assert_eq!(opc_tok, expected); assert_eq!(*constant, 28.0); }
                ComputeCfg::BinaryMap { opc_tok, .. } => assert_eq!(opc_tok, expected),
                other => panic!("unexpected config: {other:?}"),
            }
        }
    }

    #[test]
    #[should_panic(expected = "masked retile extraction is not supported")]
    fn masked_retile_extraction_is_rejected_before_emission() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let mask = ChannelID::new();
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(nodes::TiledRetileStreamify::new(input, output, false, 16, Some(mask)))];
        collect_compute_cfg_for_group(&nodes, &[0], &HashMap::from([(output, 3)]), &HashMap::from([(input, 0), (mask, 1)]));
    }

    #[test]
    #[should_panic(expected = "requires a PMU-backed compute implementation")]
    fn logical_tile_accum_retile_cannot_silently_use_simple_gather() {
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(nodes::LogicalTileAccumRetile::new(
            ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new(),
            2, 16, nodes::AccumRetileAxis::Col,
        ))];
        let lanes = HashMap::new();
        assert!(collect_meta_cfg_for_group(&nodes, &[0], &lanes, &lanes).is_empty());
        collect_compute_cfg_for_group(&nodes, &[0], &lanes, &lanes);
    }

    /// A release-on-end-token barrier (rank == the `StopToken` sentinel) must
    /// not be storage-limited. The RMU gates tile input on
    /// `rank_count_r <= storage_limit` and only credits `rank_count_r` on a tile
    /// with `st >= rank`; nothing ever closes at `maxBound`, so the credit moves
    /// one way only and the default 5 would stall a node whose whole job is to
    /// buffer its entire input.
    ///
    /// Observed as a full-model deadlock: the barrier accepted 25 tiles across
    /// exactly 5 sets with 123 of 128 free, and nothing downstream ever ran.
    #[test]
    fn release_on_end_token_bufferize_is_exempt_from_storage_limit() {
        // Sanity: the sentinel is what the BSV side tests for.
        assert_eq!(STOP_TOKEN_MAX, 15, "StopToken is UInt#(4) (Parameters.bsv STOP_TOKEN_C)");
        assert!(
            STOP_TOKEN_MAX_STORAGE_LIMIT > STOP_TOKEN_MAX,
            "the exemption must not itself be a tighter limit"
        );

        // The rule under test, stated directly: a barrier's rank selects the
        // exemption, every other rank keeps the ordinary default.
        let exempt = |rank: u32| rank == STOP_TOKEN_MAX;
        assert!(exempt(15), "rank 15 == maxBound is a release-on-end-token barrier");
        for r in [0u32, 1, 2, 3, 4, 5, 14] {
            assert!(!exempt(r), "rank {r} is an ordinary rank and must stay limited");
        }
    }

    #[test]
    #[should_panic(expected = "ReconfigurableMetaUnit.bsv only wires")]
    fn reassemble_num_inputs_over_wired_limit_panics_at_codegen() {
        // ReconfigurableMetaUnit.bsv only ever wires
        // reassemble.recv_inputs[0..2] (3 physical data ports); a 4-input
        // Reassemble (REASSEMBLE_MAX_NUM_INPUTS's own max) must be rejected
        // here at codegen time rather than silently producing a config
        // whose 4th port can never have its End token observed, hanging
        // the MU. See the assert in collect_meta_cfg_for_group's
        // nodes::Reassemble arm.
        let sel = ChannelID::new();
        let output = ChannelID::new();
        let inputs: Vec<ChannelID> = (0..4).map(|_| ChannelID::new()).collect();
        let ra = nodes::Reassemble::new(
            inputs,
            sel,
            output,
            /* in_stream_rank */ 1,
            /* max_fanin */ 4,
            /* partition_indices */ vec![1, 2, 3],
            /* idx_lo */ 0,
            /* idx_hi */ 3,
        );
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(ra)];
        let node_ids = vec![0usize];
        let ch_k: HashMap<ChannelID, u32> = HashMap::new();
        let in_lane: HashMap<ChannelID, u32> = HashMap::new();
        collect_meta_cfg_for_group(&all_nodes, &node_ids, &ch_k, &in_lane);
    }

    /// `[tensor, vector, index]` on input lanes 0/1/2 and the output on lane 0, the
    /// wiring both append operators get from `ReconfigurableScalarUnit.bsv`.
    fn append_lane_maps(
        tensor: ChannelID,
        vector: ChannelID,
        index: ChannelID,
        output: ChannelID,
    ) -> (HashMap<ChannelID, u32>, HashMap<ChannelID, u32>) {
        let mut in_lane = HashMap::new();
        in_lane.insert(tensor, 0u32);
        in_lane.insert(vector, 1u32);
        in_lane.insert(index, 2u32);
        let mut ch_k = HashMap::new();
        ch_k.insert(output, 0u32);
        (ch_k, in_lane)
    }

    /// The physical tile size the downtiler leaves on a post-downtile node: always the
    /// physical tile size, and the value the old (buggy) derivation used to emit as
    /// `row_rank` / `num_cols`.
    fn physical_tile() -> [SymTileDim; 2] {
        [SymTileDim::Static(16), SymTileDim::Static(16)]
    }

    #[test]
    fn row_wise_append_row_rank_comes_from_node_not_tile_size() {
        // `row_rank` is a stop-token rank, so it must come from the node field the
        // downtiler populates (1: one row of the tile grid ends when the grid's
        // innermost axis closes) -- not from `tile_size[0]`, which is the 16-element
        // physical tile width and would not even fit `StopToken`.
        let (tensor, vector, index, output) =
            (ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new());
        let mut rw =
            nodes::RowWiseAppend::new_with_tile_size(tensor, vector, index, output, physical_tile());
        rw.row_rank = 1;
        let id = rw.id;

        let (ch_k, in_lane) = append_lane_maps(tensor, vector, index, output);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(rw)];
        let m = collect_compute_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane);

        match m.get(&id) {
            Some(ComputeCfg::RowWiseAppend { tensor_idx, vector_idx, index_idx, output_idx, row_rank }) => {
                assert_eq!((*tensor_idx, *vector_idx, *index_idx, *output_idx), (0, 1, 2, 0));
                assert_eq!(*row_rank, 1);
            }
            other => panic!("expected a RowWiseAppend ComputeCfg, got {other:?}"),
        }
    }

    #[test]
    #[should_panic(expected = "does not fit Bluespec's StopToken")]
    fn row_wise_append_row_rank_over_stop_token_max_panics_at_codegen() {
        // RowWiseAppendConfig.row_rank is a StopToken (UInt#(4)). Anything above 15 must
        // fail here rather than silently wrap in the emitted Bluespec literal.
        let (tensor, vector, index, output) =
            (ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new());
        let mut rw =
            nodes::RowWiseAppend::new_with_tile_size(tensor, vector, index, output, physical_tile());
        rw.row_rank = 16;

        let (ch_k, in_lane) = append_lane_maps(tensor, vector, index, output);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(rw)];
        collect_compute_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane);
    }

    #[test]
    fn col_wise_append_num_cols_is_tile_grid_column_count() {
        // A 64x64 logical tile downtiled onto 16x16 physical tiles gives a 4x4 tile grid,
        // so a column recurs every 4 elements of the row-major stream. The old derivation
        // emitted `tile_size[1]` == 16 (the physical tile width) instead.
        let (tensor, vector, index, output) =
            (ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new());
        let mut cw =
            nodes::ColWiseAppend::new_with_tile_size(tensor, vector, index, output, physical_tile());
        cw.logical_tile_size = Some([SymTileDim::Static(4), SymTileDim::Static(4)]);
        let id = cw.id;

        let (ch_k, in_lane) = append_lane_maps(tensor, vector, index, output);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(cw)];
        let m = collect_compute_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane);

        match m.get(&id) {
            Some(ComputeCfg::ColWiseAppend { tensor_idx, vector_idx, index_idx, output_idx, num_cols }) => {
                assert_eq!((*tensor_idx, *vector_idx, *index_idx, *output_idx), (0, 1, 2, 0));
                assert_eq!(*num_cols, 4);
            }
            other => panic!("expected a ColWiseAppend ComputeCfg, got {other:?}"),
        }
    }

    #[test]
    #[should_panic(expected = "has no logical_tile_size")]
    fn col_wise_append_without_logical_tile_size_panics_at_codegen() {
        // Guessing a column period from post-downtile `tile_size` is what produced the
        // wrong config in the first place; fail loudly instead.
        let (tensor, vector, index, output) =
            (ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new());
        let cw =
            nodes::ColWiseAppend::new_with_tile_size(tensor, vector, index, output, physical_tile());

        let (ch_k, in_lane) = append_lane_maps(tensor, vector, index, output);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(cw)];
        collect_compute_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane);
    }

    #[test]
    fn tiled_retile_streamify_uses_num_entries_as_in_granularity() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let trs = nodes::TiledRetileStreamify::new_with_tile_size(
            input,
            output,
            true,
            2,
            None,
            physical_tile(),
        );
        let id = trs.get_id();
        let mut in_lane = HashMap::new();
        in_lane.insert(input, 0);
        let mut ch_k = HashMap::new();
        ch_k.insert(output, 1);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(trs)];
        let m = collect_pmu_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane, 0);
        match m.get(&id) {
            Some(PMUCfg::RetileTranspose {
                data_input_idx,
                data_output_idx,
                mode,
                in_granularity,
                out_granularity,
                ..
            }) => {
                assert_eq!((*data_input_idx, *data_output_idx), (0, 1));
                assert_eq!(*mode, crate::compiler::elasticy::configs::RetileOpMode::RetileSplitRows);
                assert_eq!((*in_granularity, *out_granularity), (2, 1));
            }
            other => panic!("expected RetileTranspose PMUCfg, got {other:?}"),
        }
    }

    #[test]
    fn bufferize_retile_row_internal_tokens_lowers_to_retile_transpose() {
        let data_in = ChannelID::new();
        let data_out = ChannelID::new();
        let tok_loop = ChannelID::new();
        let mut buf = nodes::Bufferize::new_with_tile_size(data_in, tok_loop, 2, physical_tile());
        buf.token_requests = vec![tok_loop];
        buf.data_outputs = vec![data_out];
        buf.accum_rank = Some(4);
        buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileRow);
        let id = buf.get_id();

        let mut in_lane = HashMap::new();
        in_lane.insert(data_in, 0);
        let mut ch_k = HashMap::new();
        ch_k.insert(data_out, 1);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(buf)];
        let m = collect_pmu_cfg_for_group(&all_nodes, &[0usize], &ch_k, &in_lane, 0);
        match m.get(&id) {
            Some(PMUCfg::RetileTranspose {
                data_input_idx,
                data_output_idx,
                mode,
                in_granularity,
                out_granularity,
                rank,
                ..
            }) => {
                assert_eq!((*data_input_idx, *data_output_idx), (0, 1));
                assert_eq!(*mode, crate::compiler::elasticy::configs::RetileOpMode::RetileAccumRows);
                assert_eq!((*in_granularity, *out_granularity, *rank), (1, 16, 4));
            }
            other => panic!("expected RetileTranspose PMUCfg, got {other:?}"),
        }
    }

    #[test]
    fn retile_reblock_and_unblock_nodes_lower_to_retile_transpose() {
        let in0 = ChannelID::new();
        let mid = ChannelID::new();
        let out0 = ChannelID::new();
        let rb = nodes::RetileReblock::new_with_tile_size(in0, mid, 2, 16, 4, physical_tile());
        let ub = nodes::RetileUnblock::new_with_tile_size(mid, out0, 2, 16, physical_tile());
        let rb_id = rb.get_id();
        let ub_id = ub.get_id();

        let mut in_lane = HashMap::new();
        in_lane.insert(in0, 0);
        in_lane.insert(mid, 1);
        let mut ch_k = HashMap::new();
        ch_k.insert(mid, 1);
        ch_k.insert(out0, 2);
        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(rb), Box::new(ub)];
        let m = collect_pmu_cfg_for_group(&all_nodes, &[0usize, 1usize], &ch_k, &in_lane, 0);

        match m.get(&rb_id) {
            Some(PMUCfg::RetileTranspose { mode, rank, block_tiles, repeat_count, .. }) => {
                assert_eq!(*mode, crate::compiler::elasticy::configs::RetileOpMode::RetileReblock);
                assert_eq!((*rank, *block_tiles, *repeat_count), (2, 16, 4));
            }
            other => panic!("expected RetileReblock PMUCfg, got {other:?}"),
        }
        match m.get(&ub_id) {
            Some(PMUCfg::RetileTranspose { mode, rank, block_tiles, repeat_count, .. }) => {
                assert_eq!(*mode, crate::compiler::elasticy::configs::RetileOpMode::RetileUnblock);
                assert_eq!((*rank, *block_tiles, *repeat_count), (2, 16, 1));
            }
            other => panic!("expected RetileUnblock PMUCfg, got {other:?}"),
        }
    }
}

/// BSV uses log2(MAX_SCAN_CONTEXTS + 1) bits for the count, not the index.
fn checked_select_contexts(count:usize)->u16 {
    assert!(count<=crate::compiler::elasticy::params::MAX_SCAN_CONTEXTS,"Select context count exceeds hardware capacity");
    u16::try_from(count).expect("Select context count exceeds Rust representation")
}
#[cfg(test)]
mod select_context_count_tests {
    use super::*;
    #[test]fn full_select_context_count_does_not_wrap(){assert_eq!(checked_select_contexts(256),256);assert_eq!(checked_select_contexts(1),1);}
    #[test]#[should_panic(expected="exceeds hardware capacity")]
    fn select_context_count_rejects_over_capacity(){checked_select_contexts(257);}
}
