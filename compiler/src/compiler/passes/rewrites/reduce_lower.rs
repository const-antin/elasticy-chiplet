//! Canonical lowering passes for [`nodes::Reduce`]:
//!
//! 1. [`choose_reduce_chunking`] — static analytical selection of `C*` and
//!    `feedback_buffer` from fold and combine costs, tile counts, storage and step count.
//! 2. [`lower_temporal_reduces`] — lowers temporal reductions (both `C = 1` and
//!    strided-interleaved `C > 1` with serial monoid epilogue) to `Accum`
//!    (trivial 1-field `Add`/`Max`) or `t_st`-free `Select(emit_final = true)`
//!    + `Map` + `Broadcast` + optional carry `Bufferize` (zero `TakeLast`,
//!    zero `t_st`, and zero attention-specific compiler recognition).

use std::collections::HashMap;
use std::time::{Duration, Instant};

use dam::channel::ChannelID;

use crate::compiler::elasticy::params::MAX_SCAN_CONTEXTS;
use crate::compiler::graph::function::Operation;
#[cfg(test)]
use crate::compiler::graph::function::{BaseOp, TypelessFunction, ValueType};
use crate::compiler::graph::nodes::{
    self, IterationBody, Node, NodeMeta, ReduceChunking, SelectInit,
};
use crate::compiler::graph::tile::{SymTileDim, Tile};
use crate::compiler::scalar::Scalar;
use crate::step_perf_parser::NodeVec;

/// Hardware cost-model parameters for static [`ReduceChunking::Auto`] selection.
#[derive(Debug, Clone, Copy)]
pub struct ChunkingModelConfig {
    /// Physical tile edge length (16 on current Elasticy fabrics).
    pub physical_tile_size: usize,
    /// Measured `PMU_SCAN` loop round-trip latency without carry PMU (cycles).
    /// See `docs/scan-pmu-hardware.md` (1 context -> II = 17).
    pub loop_latency_no_buf: usize,
    /// Loop round-trip latency with a passthrough carry PMU on feedback.
    pub loop_latency_with_buf: usize,
    /// In-flight network/FIFO credit depth before a carry PMU is required.
    pub net_credit_depth: usize,
    /// Per-PMU tile budget for carry/finals storage (`HWSIM_PASSTHROUGH_PHASE_TILES`).
    pub pmu_tile_budget: usize,
    /// Minimum latency per physical tile in the serial epilogue.
    pub merge_cycles_per_tile: usize,
    /// Extra map stages on the fold path, beyond the one-map calibration.
    pub fold_extra_cycles: usize,
    /// Separate serial state-merge latency when a combine graph is supplied.
    pub combine_cycles: Option<usize>,
}

impl Default for ChunkingModelConfig {
    fn default() -> Self {
        Self {
            physical_tile_size: 16,
            loop_latency_no_buf: 17,
            loop_latency_with_buf: 21,
            net_credit_depth: 16,
            pmu_tile_budget: 64,
            merge_cycles_per_tile: 2,
            fold_extra_cycles: 0,
            combine_cycles: None,
        }
    }
}

/// Summary of the static chunking choice for one [`nodes::Reduce`].
#[derive(Debug, Clone)]
pub struct ReduceChunkingDecision {
    pub node_id: usize,
    pub chosen_chunks: usize,
    pub feedback_buffer: bool,
    pub max_state_tiles: usize,
    pub feedforward_cycles: usize,
    pub fold_cycles: usize,
    pub combine_cycles: usize,
    pub max_chunks_ctx: usize,
    pub max_chunks_mem: usize,
    /// Predicted steady-state cycles per logical input step before placement.
    pub estimated_ii: Option<f64>,
}

/// Telemetry returned by [`lower_reduces`].
#[derive(Debug, Clone, Default)]
pub struct ReduceLoweringReport {
    pub reduces_lowered: usize,
    pub chunked_reduces_lowered: usize,
    pub decisions: Vec<ReduceChunkingDecision>,
    pub nodes_before: usize,
    pub nodes_after: usize,
    pub elapsed: Duration,
}

fn tile_fold_count(tile: &[SymTileDim; 2], phys: usize) -> usize {
    let dim_fold = |d: &SymTileDim| match d {
        SymTileDim::Static(v) => (*v + phys - 1).max(1) / phys,
        SymTileDim::Dynamic(_) => 1,
    };
    (dim_fold(&tile[0]) * dim_fold(&tile[1])).max(1)
}

/// Analytically choose the static chunk factor `C*` and `feedback_buffer` for a
/// temporal [`nodes::Reduce`].
pub fn choose_chunk_factor(
    state_folds: &[usize],
    seq_tiles_hint: Option<usize>,
    feedforward_cycles_hint: Option<usize>,
    explicit_feedback_buffer: Option<bool>,
    cfg: &ChunkingModelConfig,
) -> (usize, bool, ReduceChunkingDecision) {
    let s_max = state_folds.iter().copied().max().unwrap_or(1).max(1);
    let t_ff = feedforward_cycles_hint.unwrap_or(s_max).max(1);
    let max_ctx = ((MAX_SCAN_CONTEXTS - 1) / s_max).max(1);
    let max_mem = (cfg.pmu_tile_budget / s_max).max(1);
    let mut c_cap = max_ctx.min(max_mem);
    if let Some(n) = seq_tiles_hint {
        c_cap = c_cap.min(n.max(1));
    }

    let needs_buf = |c: usize| -> bool {
        explicit_feedback_buffer.unwrap_or_else(|| s_max * c > cfg.net_credit_depth)
    };
    let loop_lat = |c: usize| -> usize {
        if needs_buf(c) {
            cfg.loop_latency_with_buf
        } else {
            cfg.loop_latency_no_buf
        }
    };

    let (best_c, best_ii) = if seq_tiles_hint == Some(0) {
        (1, None)
    } else if let Some(n) = seq_tiles_hint {
        // With consecutive invocations, the serial epilogue can process the
        // previous C partials while this invocation consumes its N inputs.
        // Compare stage service intervals in cycles per logical input step.
        let mut best = (1usize, f64::INFINITY);
        for c in (1..=c_cap).filter(|c| n % c == 0) {
            let latency = loop_lat(c) + cfg.fold_extra_cycles;
            let local_ii = latency as f64 / c as f64;
            let merge_ii = if c > 1 {
                let serial_ii = cfg.combine_cycles.unwrap_or(latency)
                    .max(cfg.merge_cycles_per_tile * s_max);
                serial_ii as f64 * c as f64 / n as f64
            } else {
                0.0
            };
            let ii = (t_ff as f64).max(local_ii).max(merge_ii);
            // Divisors are ascending. Keep the smallest C on a tie, and
            // stop once the feed-forward floor (at least one cycle) is met.
            if ii < best.1 {
                best = (c, ii);
                if ii == t_ff as f64 {
                    break;
                }
            }
        }
        (best.0, Some(best.1))
    } else {
        // Dynamic/ragged length: zero-padding ragged Select handles arbitrary
        // unpadded N (including N < C and N % C != 0). Pick the smallest C
        // within budget that hides the recurrence round trip behind t_ff.
        let mut best = (1usize, f64::INFINITY);
        for c in 1..=c_cap {
            let latency = loop_lat(c) + cfg.fold_extra_cycles;
            let ii = (t_ff as f64).max(latency as f64 / c as f64);
            if ii < best.1 {
                best = (c, ii);
                if ii == t_ff as f64 {
                    break;
                }
            }
        }
        (best.0, Some(best.1))
    };

    let fb = needs_buf(best_c);
    let decision = ReduceChunkingDecision {
        node_id: 0,
        chosen_chunks: best_c,
        feedback_buffer: fb,
        max_state_tiles: s_max,
        feedforward_cycles: t_ff,
        fold_cycles: loop_lat(best_c) + cfg.fold_extra_cycles,
        combine_cycles: cfg.combine_cycles.unwrap_or(loop_lat(best_c) + cfg.fold_extra_cycles)
            .max(cfg.merge_cycles_per_tile * s_max),
        max_chunks_ctx: max_ctx,
        max_chunks_mem: max_mem,
        estimated_ii: best_ii,
    };
    (best_c, fb, decision)
}

/// Infer missing per-field tile sizes on `Reduce` from upstream producer nodes.
fn infer_field_tile_sizes(
    reduce: &nodes::Reduce,
    producer_tiles: &HashMap<ChannelID, [SymTileDim; 2]>,
    phys: usize,
) -> Vec<[SymTileDim; 2]> {
    let default_tile = [SymTileDim::Static(phys), SymTileDim::Static(phys)];
    (0..reduce.body.arity())
        .map(|f| {
            reduce.field_tile_sizes[f]
                .clone()
                .or_else(|| {
                    reduce
                        .inputs.get(f)
                        .and_then(|edge| producer_tiles.get(edge))
                        .cloned()
                })
                .unwrap_or_else(|| default_tile.clone())
        })
        .collect()
}

/// Recognize the direct one-map reductions supported by Accum. Scheduling
/// and lowering must agree on which bodies can bypass the feedback loop.
fn supports_accum(r: &nodes::Reduce, single_tile: bool) -> bool {
    let [map] = r.body.maps.as_slice() else { return false };
    r.combine.is_none() && r.body.arity() == 1
        && map.inputs == [r.body.states[0], r.body.elements[0]]
        && r.body.outputs == [map.output]
        && map.func.operations.len() == 1
        && match &map.func.operations[0].0 {
            Operation::Add(..) => true,
            Operation::Max(..) => single_tile,
            _ => false,
        }
}

/// Count state-dependent map stages. Pure input preprocessing is pipelined
/// before the recurrence. Routing and contention are unknown until placement.
fn extra_stages(body: &IterationBody) -> usize {
    let mut depths: HashMap<_, usize> = body.states.iter().map(|&id| (id, 0)).collect();
    for map in &body.maps {
        if let Some(depth) = map.inputs.iter().filter_map(|id| depths.get(id)).max().copied() {
            depths.insert(map.output, depth + 1);
        }
    }
    body.outputs.iter().filter_map(|id| depths.get(id)).copied().max().unwrap_or(0)
        .saturating_sub(1)
}

/// Pass 1: Resolve all [`ReduceChunking::Auto`] nodes into concrete static
/// chunk factors and `feedback_buffer` decisions.
pub fn choose_reduce_chunking(
    mut graph: NodeVec,
    cfg: &ChunkingModelConfig,
) -> (NodeVec, Vec<ReduceChunkingDecision>) {
    let mut producer_tiles: HashMap<ChannelID, [SymTileDim; 2]> = HashMap::new();
    for n in &graph {
        if let Some(ts) = n.get_tile_size() {
            for out in n.get_outputs() {
                producer_tiles.insert(out, ts.clone());
            }
        }
    }

    let mut decisions = Vec::new();
    for n in &mut graph {
        let Some(r) = n.as_any_mut().downcast_mut::<nodes::Reduce>() else {
            continue;
        };
        let field_tiles = infer_field_tile_sizes(r, &producer_tiles, cfg.physical_tile_size);
        let folds: Vec<usize> = field_tiles
            .iter()
            .map(|t| tile_fold_count(t, cfg.physical_tile_size))
            .collect();
        let mut model = *cfg;
        if let Some(combine) = &r.combine {
            // Model one serial context. A local carry can fuse the return
            // path into the same PMU, without another network round trip.
            model.fold_extra_cycles = extra_stages(&r.body) * cfg.merge_cycles_per_tile;
            model.combine_cycles = Some(cfg.loop_latency_no_buf
                + extra_stages(combine) * cfg.merge_cycles_per_tile);
            let input_cycles = r.input_tile_sizes.iter()
                .map(|t| tile_fold_count(t, cfg.physical_tile_size)).max().unwrap_or(1);
            let state_cycles = folds.iter().copied().max().unwrap_or(1);
            r.feedforward_cycles_hint.get_or_insert(input_cycles.max(state_cycles));
        }
        // Coupled states benefit from co-location on the four-lane
        // PMU_SCAN template. Keep the explicit override for comparisons.
        if r.body.arity() > 1 && r.feedback_buffer.is_none() {
            r.feedback_buffer = Some(true);
        }
        // A direct single-tile Accum has no Select round trip to hide.
        // Leave explicit multi-context requests intact for comparisons.
        let direct = folds == [1] && supports_accum(r, true);
        if matches!(r.chunking, ReduceChunking::Auto)
            && (direct || !r.body.associative || !r.body.commutative)
        {
            r.chunking = ReduceChunking::Static(1);
        }
        match r.chunking {
            ReduceChunking::Auto => {
                let (c, fb, mut dec) = choose_chunk_factor(
                    &folds,
                    r.seq_tiles_hint,
                    r.feedforward_cycles_hint,
                    r.feedback_buffer,
                    &model,
                );
                dec.node_id = r.id;
                r.chunking = ReduceChunking::Static(c);
                r.feedback_buffer = Some(fb);
                decisions.push(dec);
            }
            ReduceChunking::Static(c) => {
                assert!(c >= 1, "Reduce {}: chunk_factor must be >= 1", r.id);
                if c > 1 {
                    assert!(
                        r.body.associative && r.body.commutative,
                        "Reduce {}: chunk_factor={} > 1 requires associative & commutative IterationBody",
                        r.id,
                        c
                    );
                }
                let s_max = folds.iter().copied().max().unwrap_or(1);
                assert!(s_max * c < MAX_SCAN_CONTEXTS,
                    "Reduce chunk_factor exceeds the physical context limit");
                let fb = r
                    .feedback_buffer
                    .unwrap_or_else(|| s_max * c > cfg.net_credit_depth);
                r.feedback_buffer = Some(fb);
                let fold_cycles = model.fold_extra_cycles + if fb {
                    cfg.loop_latency_with_buf
                } else {
                    cfg.loop_latency_no_buf
                };
                decisions.push(ReduceChunkingDecision {
                    node_id: r.id,
                    chosen_chunks: c,
                    fold_cycles,
                    combine_cycles: model.combine_cycles.unwrap_or(fold_cycles)
                        .max(cfg.merge_cycles_per_tile * s_max),
                    feedback_buffer: fb,
                    max_state_tiles: s_max,
                    feedforward_cycles: r.feedforward_cycles_hint.unwrap_or(s_max).max(1),
                    max_chunks_ctx: ((MAX_SCAN_CONTEXTS - 1) / s_max).max(1),
                    max_chunks_mem: (cfg.pmu_tile_budget / s_max).max(1),
                    estimated_ii: None,
                });
            }
        }
    }
    (graph, decisions)
}

/// Pick a body-internal stream edge carrying stop tokens for `Select[state_idx]`
/// in stop-token-triggered mode (`stop_rank > 0`):
/// 1. Prefer an operand of a `Map` inside `state_idx`'s recurrence that does NOT
///    depend on `body.states[state_idx]` and matches `s_f` (so it already enters
///    this field's `PMU_SCAN` — zero extra external NoC links!).
/// 2. Fall back to any `body.elements` input matching `s_f` (or `body.elements[0]`).
fn pick_stop_ref_edge(
    body: &IterationBody,
    state_idx: usize,
    s_f: usize,
    field_tiles: &[[SymTileDim; 2]],
    element_tiles: &[[SymTileDim; 2]],
    physical_tile_size: usize,
) -> ChannelID {
    use std::collections::HashSet;
    let mut sizes: HashMap<ChannelID, [SymTileDim; 2]> = HashMap::new();
    for (&id, tile) in body.states.iter().zip(field_tiles) {
        sizes.insert(id, tile.clone());
    }
    for (&id, tile) in body.elements.iter().zip(element_tiles) {
        sizes.insert(id, tile.clone());
    }
    let mut dep_on_f: HashSet<ChannelID> = HashSet::new();
    dep_on_f.insert(body.states[state_idx]);
    let mut streamed: HashSet<ChannelID> = body.elements.iter().copied().collect();
    for m in &body.maps {
        let size = m.tile_size.clone().unwrap_or_else(|| {
            let mut size = sizes[&m.inputs[0]].clone();
            for e in &m.inputs[1..] {
                for (d, rhs) in size.iter_mut().zip(&sizes[e]) {
                    if matches!(d, SymTileDim::Static(1)) {
                        *d = rhs.clone();
                    }
                }
            }
            size
        });
        sizes.insert(m.output, size);
        if m.inputs.iter().any(|e| dep_on_f.contains(e)) {
            dep_on_f.insert(m.output);
        }
        if m.inputs.iter().any(|e| streamed.contains(e)) {
            streamed.insert(m.output);
        }
    }
    for m in &body.maps {
        if dep_on_f.contains(&m.output) {
            for &e in &m.inputs {
                if !dep_on_f.contains(&e)
                    && streamed.contains(&e)
                    && tile_fold_count(&sizes[&e], physical_tile_size) == s_f
                {
                    return e;
                }
            }
        }
    }
    for (&e, tile) in body.elements.iter().zip(element_tiles) {
        if tile_fold_count(tile, physical_tile_size) == s_f {
            return e;
        }
    }
    body.elements[0]
}

/// Emit one temporal recurrence over `inputs` -> `finals`
/// using `Select(emit_final = true)` + `IterationBody` DAG + optional carry
/// `Bufferize` (zero `TakeLast`, zero `t_st`).
/// When `stop_rank > 0`, `Select` is triggered directly by stop tokens tapped
/// from the recurrence's input stream (`ctr` / `ctr_literal` are unused).
#[allow(clippy::too_many_arguments)]
fn emit_select_reduce_ring(
    body: &IterationBody,
    inputs: &[ChannelID],
    finals: &[ChannelID],
    ctr_literal: Option<&nodes::Literal>,
    neutral: &[Scalar],
    field_tiles: &[[SymTileDim; 2]],
    element_tiles: &[[SymTileDim; 2]],
    chunk_factor: usize,
    stop_rank: usize,
    feedback_buffer: bool,
    balance_state_taps: bool,
    invocations: usize,
    physical_tile_size: usize,
    meta: &NodeMeta,
    emitted: &mut NodeVec,
) {
    let arity = body.arity();
    let stop_driven = stop_rank > 0;
    let mut extra_taps: Vec<(ChannelID, ChannelID)> = Vec::new();
    // Static autonomous mode: clone a private Literal per Select so
    // `scan_pmu::fold_controls` folds `(Counter, Literal)` into autonomous
    // `Select.static_scan` (0 external control lanes).
    // Stop-token mode (`stop_rank > 0`): tap a lockstep stop-token stream
    // directly from the body's input/operand edges (0 ctr_max, 0 trigger).
    let ctr_taps: Vec<ChannelID> = if stop_driven {
        (0..arity)
            .map(|f| {
                let s_f = tile_fold_count(&field_tiles[f], physical_tile_size);
                let body_edge = pick_stop_ref_edge(
                    body,
                    f,
                    s_f,
                    field_tiles,
                    element_tiles,
                    physical_tile_size,
                );
                let ref_ch = ChannelID::new();
                extra_taps.push((body_edge, ref_ch));
                ref_ch
            })
            .collect()
    } else {
        let lit_proto = ctr_literal.expect("autonomous Select ring requires static Literal ctr");
        (0..arity)
            .map(|f| {
                let s_f = tile_fold_count(&field_tiles[f], physical_tile_size);
                let num_contexts = s_f * chunk_factor.max(1);
                let ch = ChannelID::new();
                let mut lit = nodes::Literal::new_with_count(
                    lit_proto.value.clone(),
                    ch,
                    lit_proto
                        .get_tile_size()
                        .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]),
                    (invocations * num_contexts).max(1),
                );
                lit.meta = meta.clone();
                emitted.push(Box::new(lit));
                ch
            })
            .collect()
    };

    let mut acc_edges = Vec::with_capacity(arity);
    let mut fb_write_edges = Vec::with_capacity(arity);

    for f in 0..arity {
        let s_f = tile_fold_count(&field_tiles[f], physical_tile_size);
        let num_contexts = s_f * chunk_factor.max(1);
        assert!(
            num_contexts < MAX_SCAN_CONTEXTS,
            "Reduce field {f} needs {num_contexts} contexts >= MAX_SCAN_CONTEXTS ({MAX_SCAN_CONTEXTS})"
        );

        let trigger = ChannelID::new();
        if !stop_driven {
            let mut trig_ctr = nodes::Counter::new_with_tile_size(
                None,
                trigger,
                (invocations * num_contexts).max(1),
                field_tiles[f].clone(),
            );
            trig_ctr.meta = meta.clone();
            emitted.push(Box::new(trig_ctr));
        }

        let fb_in = ChannelID::new();
        let sel_out = ChannelID::new();
        let mut select = nodes::Select::new_with_tile_size(
            Some(SelectInit {
                value: neutral[f],
                st: 0,
                t_st: 0,
            }),
            trigger,
            fb_in,
            sel_out,
            ctr_taps[f],
            field_tiles[f].clone(),
        );
        select.num_contexts = num_contexts;
        select.index_output = Some(finals[f]);
        select.emit_final = true; // t_st-free Reduce mode: emits finals in AwaitingDiscard!
        select.stop_rank = stop_rank;
        select.meta = meta.clone();
        emitted.push(Box::new(select));

        let fb_write = if feedback_buffer {
            let write_ch = ChannelID::new();
            let tok = ChannelID::new();
            let mut carry = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                vec![write_ch],
                vec![tok],
                vec![tok],
                vec![fb_in],
                1,
                vec![],
                false,
                None,
                nodes::next_id(),
                [
                    SymTileDim::Static(physical_tile_size),
                    SymTileDim::Static(physical_tile_size),
                ],
            );
            carry.passthrough = true;
            carry.size_hint = Some(num_contexts.try_into().expect("bounded Reduce contexts"));
            carry.meta = meta.clone();
            emitted.push(Box::new(carry));
            write_ch
        } else {
            fb_in
        };

        acc_edges.push(sel_out);
        fb_write_edges.push(fb_write);
    }

    // Emit the generic IterationBody DAG feeding back into every Select.
    super::iteration::emit_body(
        body,
        &acc_edges,
        inputs,
        &fb_write_edges,
        field_tiles,
        element_tiles,
        &extra_taps,
        if chunk_factor <= 1 || field_tiles.iter().chain(element_tiles)
            .any(|t| tile_fold_count(t, physical_tile_size) != 1)
            || std::env::var("HWSIM_REDUCE_FORK_FIFO").as_deref() == Ok("0")
        {
            super::iteration::ForkBuffers::None
        } else if balance_state_taps {
            super::iteration::ForkBuffers::IncludeStateTaps
        } else {
            super::iteration::ForkBuffers::Shortcuts
        },
        meta,
        emitted,
    );
}

/// Pass 2: Lower all temporal [`nodes::Reduce`] nodes to hardware
/// primitives (`Accum` for trivial 1-field `Add`/`Max`, or `t_st`-free
/// `Select(emit_final = true)` rings + serial monoid merge epilogue for `C > 1`).
pub fn lower_temporal_reduces(
    graph: NodeVec,
    physical_tile_size: usize,
) -> (NodeVec, usize, usize) {
    let mut producer_tiles: HashMap<ChannelID, [SymTileDim; 2]> = HashMap::new();
    let mut literal_producers: HashMap<ChannelID, nodes::Literal> = HashMap::new();
    for n in &graph {
        if let Some(ts) = n.get_tile_size() {
            for out in n.get_outputs() {
                producer_tiles.insert(out, ts.clone());
            }
        }
        if let Some(lit) = n.as_any().downcast_ref::<nodes::Literal>() {
            literal_producers.insert(lit.output, lit.clone());
        }
    }

    let mut out_graph: NodeVec = Vec::with_capacity(graph.len());
    let mut retired_counts = std::collections::HashSet::new();
    let mut lowered_count = 0usize;
    let mut chunked_count = 0usize;

    for node in graph {
        let Some(r) = node.as_any().downcast_ref::<nodes::Reduce>() else {
            out_graph.push(node);
            continue;
        };
        lowered_count += 1;
        retired_counts.extend(r.ctr);

        let field_tiles = infer_field_tile_sizes(r, &producer_tiles, physical_tile_size);
        let element_tiles = if r.input_tile_sizes.is_empty() {
            &field_tiles
        } else {
            &r.input_tile_sizes
        };
        let chunks = match r.chunking {
            ReduceChunking::Static(c) => c.max(1),
            ReduceChunking::Auto => 1,
        };
        let fb = r.feedback_buffer.unwrap_or(false);

        if chunks == 1
            && r.ctr.map_or(true, |c| literal_producers.contains_key(&c))
            && supports_accum(r, tile_fold_count(&field_tiles[0], physical_tile_size) == 1)
        {
            let mut accum = nodes::Accum::new_with_tile_size(
                vec![r.inputs[0]],
                r.outputs[0],
                r.body.maps[0].func.clone(),
                r.reduce_rank.max(1),
                r.neutral[0],
                field_tiles[0].clone(),
            );
            accum.meta = r.meta.clone();
            out_graph.push(Box::new(accum));
            continue;
        }

        let ctr_lit = r.ctr.and_then(|c| literal_producers.get(&c));
        let static_divisible = ctr_lit.is_some_and(|lit| {
            !lit.value.data.is_empty()
                && lit.value.data.iter().flatten().all(|v| match *v {
                    Scalar::U32(n) => n > 0 && (n as usize) % chunks == 0,
                    Scalar::U64(n) => n > 0 && (n as usize) % chunks == 0,
                    Scalar::I32(n) => n > 0 && (n as usize) % chunks == 0,
                    _ => false,
                })
        });
        let stop_rank = if static_divisible { 0 } else { r.reduce_rank.max(1) };

        if chunks == 1 {
            emit_select_reduce_ring(
                &r.body,
                &r.inputs,
                &r.outputs,
                if stop_rank == 0 { ctr_lit } else { None },
                &r.neutral,
                &field_tiles,
                element_tiles,
                1,
                stop_rank,
                fb,
                false,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );
        } else {
            chunked_count += 1;
            // A full round can exceed the directed link's credit window.
            // Isolate single-tile state taps from backpressure and give each
            // serial merge a local carry so its recurrence can pack on a PMU.
            let balance = r.combine.is_some() && fb
                && r.meta.chiplet_placement.is_none()
                && chunks > ChunkingModelConfig::default().net_credit_depth
                && field_tiles.iter().chain(element_tiles)
                    .all(|t| tile_fold_count(t, physical_tile_size) == 1);
            // Stage 1: strided-interleaved inner reduce emitting `C` finals per invocation
            // on each Select's `emit_final` port (t_st-free, zero TakeLast).
            let chunk_finals: Vec<ChannelID> =
                (0..r.body.arity()).map(|_| ChannelID::new()).collect();
            let stage1_lit = if stop_rank > 0 {
                None
            } else {
                ctr_lit.map(|lit| {
                    let mut per_c = lit.clone();
                    if let Some(row) = per_c.value.data.first_mut() {
                        for v in row.iter_mut() {
                            *v = match *v {
                                Scalar::U32(n) => {
                                    Scalar::U32(((n as usize + chunks - 1) / chunks).max(1) as u32)
                                }
                                Scalar::U64(n) => {
                                    Scalar::U64(((n as usize + chunks - 1) / chunks).max(1) as u64)
                                }
                                Scalar::I32(n) if n > 0 => {
                                    Scalar::I32(((n as usize + chunks - 1) / chunks).max(1) as i32)
                                }
                                other => other,
                            };
                        }
                    }
                    per_c
                })
            };
            emit_select_reduce_ring(
                &r.body,
                &r.inputs,
                &chunk_finals,
                stage1_lit.as_ref(),
                &r.neutral,
                &field_tiles,
                element_tiles,
                chunks,
                stop_rank,
                fb,
                balance,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );

            // The serial epilogue receives exactly C partial states per sequence.
            let epilogue_ctr = ChannelID::new();
            let ep_lit = nodes::Literal::new_with_count(
                Tile::from_scalar(Scalar::U32(chunks as u32)),
                epilogue_ctr,
                [SymTileDim::Static(1), SymTileDim::Static(1)],
                r.invocations.max(1),
            );
            emit_select_reduce_ring(
                r.combine.as_ref().unwrap_or(&r.body),
                &chunk_finals,
                &r.outputs,
                Some(&ep_lit),
                &r.neutral,
                &field_tiles,
                &field_tiles,
                1,
                0,
                balance,
                false,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );
        }
    }

    // Drop superseded count producers (both static Literals and legacy
    // MetadataGen/SelectGen counts that only fed Reduce.ctr).
    let consumed: std::collections::HashSet<_> =
        out_graph.iter().flat_map(|n| n.get_inputs()).collect();
    out_graph.retain(|n| {
        if let Some(l) = n.as_any().downcast_ref::<nodes::Literal>() {
            !retired_counts.contains(&l.output) || consumed.contains(&l.output)
        } else if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            !retired_counts.contains(&sg.output) || consumed.contains(&sg.output)
        } else {
            true
        }
    });
    (out_graph, lowered_count, chunked_count)
}

/// Close the graph after lowering. Standalone lowering can export free
/// channels, but a complete program must never route an unused final lane.
/// For example normalization only consumes mass and numerator.
pub fn lower_program(nodes: NodeVec, physical_tile_size: usize) -> (NodeVec, ReduceLoweringReport) {
    let (mut graph, report) = lower_reduces(nodes, physical_tile_size);
    let used: std::collections::HashSet<_> =
        graph.iter().flat_map(|node| node.get_inputs()).collect();
    for node in &mut graph {
        if let Some(sel) = node.as_any_mut().downcast_mut::<nodes::Select>() {
            if sel.emit_final && sel.index_output.is_some_and(|edge| !used.contains(&edge)) {
                sel.index_output = None;
                sel.emit_final = false;
            }
        }
    }
    (graph, report)
}

/// Top-level entry point: runs all canonical `Reduce` passes in order and
/// returns `(lowered_graph, report)`.
pub fn lower_reduces(graph: NodeVec, physical_tile_size: usize) -> (NodeVec, ReduceLoweringReport) {
    let nodes_before = graph.len();
    let t0 = Instant::now();
    let cfg = ChunkingModelConfig {
        physical_tile_size,
        ..Default::default()
    };

    let (graph, decisions) = choose_reduce_chunking(graph, &cfg);
    let (graph, temporal_count, chunked_count) = lower_temporal_reduces(graph, physical_tile_size);

    let report = ReduceLoweringReport {
        reduces_lowered: temporal_count,
        chunked_reduces_lowered: chunked_count,
        decisions,
        nodes_before,
        nodes_after: graph.len(),
        elapsed: t0.elapsed(),
    };
    (graph, report)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::passes::rewrites::scan_pmu;

    fn var(i: usize) -> BaseOp {
        BaseOp::Variable(i, ValueType::Float)
    }

    fn append_map(body: &mut IterationBody, op: Operation, inputs: Vec<ChannelID>) -> ChannelID {
        let output = ChannelID::new();
        let func = TypelessFunction {
            operations: vec![(op, vec![0])],
            n_inputs: inputs.len(),
            n_outputs: 1,
        };
        body.maps.push(nodes::Map::new(inputs, output, func));
        output
    }

    fn attention_body() -> IterationBody {
        // Generic 3-field online-softmax monoid: (m, l, O) -> (m', l', O')
        // No shapes hardcoded anywhere in the program!
        let mut p = IterationBody {
            states: (0..3).map(|_| ChannelID::new()).collect(),
            elements: (0..3).map(|_| ChannelID::new()).collect(),
            maps: vec![],
            outputs: vec![],
            associative: true,
            commutative: true,
        };
        let ma = p.states[0];
        let la = p.states[1];
        let oa = p.states[2];
        let mb = p.elements[0];
        let lb = p.elements[1];
        let ob = p.elements[2];
        let m = append_map(&mut p, Operation::Max(var(0), var(1)), vec![ma, mb]);
        let dm_a = append_map(&mut p, Operation::Sub(var(0), var(1)), vec![ma, m]);
        let dm_b = append_map(&mut p, Operation::Sub(var(0), var(1)), vec![mb, m]);
        let wa = append_map(&mut p, Operation::Exp(var(0)), vec![dm_a]);
        let wb = append_map(&mut p, Operation::Exp(var(0)), vec![dm_b]);
        let la_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![la, wa]);
        let lb_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![lb, wb]);
        let l = append_map(&mut p, Operation::Add(var(0), var(1)), vec![la_s, lb_s]);
        let oa_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![oa, wa]);
        let ob_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![ob, wb]);
        let o = append_map(&mut p, Operation::Add(var(0), var(1)), vec![oa_s, ob_s]);
        p.outputs = vec![m, l, o];
        p
    }

    #[test]
    fn auto_chunking_selects_optimal_c_across_regimes() {
        let cfg = ChunkingModelConfig::default();
        // Short sequence (N=2): C=1 wins the throughput tie.
        let (c_short, _, _) = choose_chunk_factor(&[1, 1, 4], Some(2), Some(4), None, &cfg);
        assert_eq!(c_short, 1);

        // Long sequence (N=128), GPT-OSS shape (R=8, d=64 -> S_O=4, T_ff=4):
        // Compare overlap against the cost of the serial epilogue.
        let (c_long, fb_long, _) = choose_chunk_factor(&[1, 1, 4], Some(128), Some(4), None, &cfg);
        assert!(c_long >= 4 && c_long <= 16, "unexpected C*={c_long}");
        assert_eq!(fb_long, 4 * c_long > cfg.net_credit_depth);

        // Dynamic/ragged count now selects C > 1 via zero-padding ragged Select.
        let (c_dyn, _, _) = choose_chunk_factor(&[1, 1, 4], None, Some(4), None, &cfg);
        assert!(c_dyn >= 4 && c_dyn <= 16, "unexpected dynamic C*={c_dyn}");
    }

    #[test]
    fn trivial_add_and_max_lower_to_accum() {
        let mut p_add = IterationBody {
            states: (0..1).map(|_| ChannelID::new()).collect(),
            elements: (0..1).map(|_| ChannelID::new()).collect(),
            maps: vec![],
            outputs: vec![],
            associative: true,
            commutative: true,
        };
        let a = p_add.states[0];
        let b = p_add.elements[0];
        let s = append_map(&mut p_add, Operation::Add(var(0), var(1)), vec![a, b]);
        p_add.outputs = vec![s];

        let mut r = nodes::Reduce::new_temporal(
            vec![ChannelID::new()],
            vec![ChannelID::new()],
            None,
            p_add,
            vec![Scalar::FP32(0.0)],
            vec![Some([SymTileDim::Static(16), SymTileDim::Static(16)])],
            1,
        );
        r.chunking = ReduceChunking::Static(1);
        let (lowered, report) = lower_reduces(vec![Box::new(r)], 16);
        assert_eq!(report.reduces_lowered, 1);
        assert_eq!(lowered.len(), 1);
        assert!(lowered[0].as_any().is::<nodes::Accum>());
    }

    #[test]
    fn online_softmax_reduce_lowers_tst_free_and_maps_to_three_pmu_scan_groups() {
        let mut r = nodes::Reduce::new_temporal(
            vec![ChannelID::new(), ChannelID::new(), ChannelID::new()],
            vec![ChannelID::new(), ChannelID::new(), ChannelID::new()],
            Some(ChannelID::new()),
            attention_body(),
            vec![
                Scalar::FP32(-3.3895314e38),
                Scalar::FP32(0.0),
                Scalar::FP32(0.0),
            ],
            vec![
                Some([SymTileDim::Static(16), SymTileDim::Static(1)]),
                Some([SymTileDim::Static(16), SymTileDim::Static(1)]),
                Some([SymTileDim::Static(16), SymTileDim::Static(64)]),
            ],
            1,
        );
        r.chunking = ReduceChunking::Static(8);
        r.feedback_buffer = Some(true);
        let (lowered, report) = lower_reduces(vec![Box::new(r)], 16);
        assert_eq!(report.reduces_lowered, 1);
        assert_eq!(report.chunked_reduces_lowered, 1);
        // Zero TakeLast nodes anywhere in the lowered graph!
        assert!(!lowered.iter().any(|n| n.as_any().is::<nodes::TakeLast>()));
        // Every Select uses emit_final = true (t_st-free).
        let selects: Vec<_> = lowered
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<nodes::Select>())
            .collect();
        assert_eq!(selects.len(), 6); // 3 inner chunked + 3 serial epilogue
        assert!(selects
            .iter()
            .all(|s| s.emit_final && s.index_output.is_some()));
        // All 3 inner chunked recurrences are detected as complete PMU_SCAN SCCs!
        let sccs = scan_pmu::recurrences(&lowered);
        assert_eq!(
            sccs.len(),
            3,
            "expected 3 PMU_SCAN recurrences (m, l, O), got {}",
            sccs.len()
        );
    }
}
