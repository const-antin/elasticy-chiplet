//! Canonical lowering passes for [`nodes::Reduce`]:
//!
//! 1. [`choose_reduce_chunking`] — static analytical selection of `C*` and
//!    `feedback_buffer` from `(L_loop, S_i, T_ff, B_PMU, N_hint)`.
//! 2. [`lower_spatial_reduces`] — lowers multi-shard spatial reductions to
//!    balanced `Tree`, `Linear`, or `Gather` topologies using the generic
//!    [`CombineProgram`] DAG.
//! 3. [`lower_temporal_reduces`] — lowers temporal reductions (both `C = 1` and
//!    strided-interleaved `C > 1` with serial monoid epilogue) to `Accum`
//!    (trivial 1-field `Add`/`Max`) or `t_st`-free `Select(emit_final = true)`
//!    + `Map` + `Broadcast` + optional carry `Bufferize` (zero `TakeLast`,
//!    zero `t_st`, and zero attention-specific compiler recognition).

use std::collections::HashMap;
use std::time::{Duration, Instant};

use dam::channel::ChannelID;

use crate::compiler::elasticy::params::MAX_SCAN_CONTEXTS;
use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, Value, ValueType};
use crate::compiler::graph::nodes::{
    self, CombineBinaryOp, CombineOp, CombineProgram, CombineUnaryOp, Node, NodeMeta,
    ReduceChunking, SelectInit, SpatialReduceTopology,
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
    /// Fixed epilogue latency overhead when `C > 1` (cycles).
    pub merge_fixed_latency: usize,
    /// Per-chunk-tile epilogue cost factor when `C > 1`.
    pub merge_cycles_per_tile: usize,
}

impl Default for ChunkingModelConfig {
    fn default() -> Self {
        Self {
            physical_tile_size: 16,
            loop_latency_no_buf: 17,
            loop_latency_with_buf: 21,
            net_credit_depth: 16,
            pmu_tile_budget: 64,
            merge_fixed_latency: 17,
            merge_cycles_per_tile: 2,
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
    pub max_chunks_ctx: usize,
    pub max_chunks_mem: usize,
    pub estimated_cycles: Option<f64>,
}

/// Telemetry returned by [`lower_reduces`].
#[derive(Debug, Clone, Default)]
pub struct ReduceLoweringReport {
    pub reduces_lowered: usize,
    pub spatial_reduces_lowered: usize,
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

fn next_pow2(n: usize) -> usize {
    n.max(1).next_power_of_two()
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

    let (best_c, best_cost) = if let Some(n_tiles) = seq_tiles_hint {
        // Candidate set: powers of two up to c_cap plus exact divisors of n_tiles up to c_cap.
        let mut cands = Vec::new();
        let mut p = 1usize;
        while p <= c_cap {
            cands.push(p);
            p = p.saturating_mul(2);
            if p == 0 {
                break;
            }
        }
        for d in 1..=c_cap {
            if n_tiles % d == 0 && !cands.contains(&d) {
                cands.push(d);
            }
        }
        cands.sort_unstable();
        let mut best = (1usize, f64::INFINITY);
        for c in cands {
            let l = loop_lat(c) as f64;
            let t_step = (t_ff as f64).max(l / c as f64);
            let padded_steps = ((n_tiles + c - 1) / c) * c;
            let merge = if c > 1 {
                (cfg.merge_fixed_latency + cfg.merge_cycles_per_tile * c * s_max) as f64
            } else {
                0.0
            };
            let cost = padded_steps as f64 * t_step + merge;
            if cost + 1e-9 < best.1 {
                best = (c, cost);
            }
        }
        (best.0, Some(best.1))
    } else {
        // Dynamic/unknown sequence length: pick smallest power-of-two hiding loop latency.
        let l = cfg.loop_latency_no_buf;
        let c_lat = (l + t_ff - 1) / t_ff;
        let c = next_pow2(c_lat).min(c_cap);
        let c = if c > c_cap { c_cap } else { c.max(1) };
        (c, None)
    };

    let fb = needs_buf(best_c);
    let decision = ReduceChunkingDecision {
        node_id: 0,
        chosen_chunks: best_c,
        feedback_buffer: fb,
        max_state_tiles: s_max,
        feedforward_cycles: t_ff,
        max_chunks_ctx: max_ctx,
        max_chunks_mem: max_mem,
        estimated_cycles: best_cost,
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
    (0..reduce.combine.arity)
        .map(|f| {
            reduce.field_tile_sizes[f]
                .clone()
                .or_else(|| {
                    reduce
                        .shard_inputs
                        .first()
                        .and_then(|s| s.get(f))
                        .and_then(|edge| producer_tiles.get(edge))
                        .cloned()
                })
                .unwrap_or_else(|| default_tile.clone())
        })
        .collect()
}

/// Pass 1: Resolve all [`ReduceChunking::Auto`] nodes into concrete static
/// chunk factors and `feedback_buffer` decisions.
pub fn choose_reduce_chunking(
    mut graph: NodeVec,
    cfg: &ChunkingModelConfig,
) -> (NodeVec, Vec<ReduceChunkingDecision>) {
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

    let mut decisions = Vec::new();
    for n in &mut graph {
        let Some(r) = n.as_any_mut().downcast_mut::<nodes::Reduce>() else {
            continue;
        };
        if r.shard_inputs.len() > 1 {
            continue; // Spatial reduce; chunking applies after spatial lowering if Gather.
        }
        let field_tiles = infer_field_tile_sizes(r, &producer_tiles, cfg.physical_tile_size);
        let folds: Vec<usize> = field_tiles
            .iter()
            .map(|t| tile_fold_count(t, cfg.physical_tile_size))
            .collect();
        match r.chunking {
            ReduceChunking::Auto => {
                if !r.combine.associative || !r.combine.commutative {
                    r.chunking = ReduceChunking::Static(1);
                    if r.feedback_buffer.is_none() {
                        r.feedback_buffer = Some(false);
                    }
                    continue;
                }
                let (c, fb, mut dec) = choose_chunk_factor(
                    &folds,
                    r.seq_tiles_hint,
                    r.feedforward_cycles_hint,
                    r.feedback_buffer,
                    cfg,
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
                        r.combine.associative && r.combine.commutative,
                        "Reduce {}: chunk_factor={} > 1 requires associative & commutative CombineProgram",
                        r.id,
                        c
                    );
                }
                let s_max = folds.iter().copied().max().unwrap_or(1);
                let fb = r
                    .feedback_buffer
                    .unwrap_or_else(|| s_max * c > cfg.net_credit_depth);
                r.feedback_buffer = Some(fb);
                decisions.push(ReduceChunkingDecision {
                    node_id: r.id,
                    chosen_chunks: c,
                    feedback_buffer: fb,
                    max_state_tiles: s_max,
                    feedforward_cycles: r.feedforward_cycles_hint.unwrap_or(s_max).max(1),
                    max_chunks_ctx: ((MAX_SCAN_CONTEXTS - 1) / s_max).max(1),
                    max_chunks_mem: (cfg.pmu_tile_budget / s_max).max(1),
                    estimated_cycles: None,
                });
            }
        }
    }
    (graph, decisions)
}

fn unary_to_operation(op: CombineUnaryOp) -> Operation {
    let v0 = BaseOp::Variable(0, ValueType::Float);
    match op {
        CombineUnaryOp::Exp => Operation::Exp(v0),
        CombineUnaryOp::Neg => Operation::Mul(v0, BaseOp::Constant(Value::Float(-1.0))),
        CombineUnaryOp::Rsqrt => Operation::Rsqrt(v0),
    }
}

fn binary_to_operation(op: CombineBinaryOp) -> Operation {
    let v0 = BaseOp::Variable(0, ValueType::Float);
    let v1 = BaseOp::Variable(1, ValueType::Float);
    match op {
        CombineBinaryOp::Add => Operation::Add(v0, v1),
        CombineBinaryOp::Sub => Operation::Sub(v0, v1),
        CombineBinaryOp::Mul => Operation::Mul(v0, v1),
        CombineBinaryOp::Div => Operation::Div(v0, v1),
        CombineBinaryOp::Max => Operation::Max(v0, v1),
        CombineBinaryOp::Min => Operation::Min(v0, v1),
    }
}

/// Infer the tile size of each expression node in `combine` from the input
/// field tile sizes (broadcast-compatible max on static dims).
fn infer_combine_expr_tiles(
    combine: &CombineProgram,
    field_tiles: &[[SymTileDim; 2]],
) -> Vec<[SymTileDim; 2]> {
    let max_dim = |a: &SymTileDim, b: &SymTileDim| -> SymTileDim {
        match (a, b) {
            (SymTileDim::Static(x), SymTileDim::Static(y)) => SymTileDim::Static((*x).max(*y)),
            (SymTileDim::Dynamic(_), _) => a.clone(),
            (_, SymTileDim::Dynamic(_)) => b.clone(),
        }
    };
    let mut tiles: Vec<[SymTileDim; 2]> = Vec::with_capacity(combine.ops.len());
    for op in &combine.ops {
        let ts = match op {
            CombineOp::AccField(f) | CombineOp::ElemField(f) => field_tiles[*f].clone(),
            CombineOp::Const(_) => [SymTileDim::Static(1), SymTileDim::Static(1)],
            CombineOp::Unary(_, arg) => tiles[*arg].clone(),
            CombineOp::Binary(_, lhs, rhs) => [
                max_dim(&tiles[*lhs][0], &tiles[*rhs][0]),
                max_dim(&tiles[*lhs][1], &tiles[*rhs][1]),
            ],
        };
        tiles.push(ts);
    }
    tiles
}

/// Instantiate a [`CombineProgram`] DAG as standard `nodes::Map` +
/// `nodes::Broadcast` operators, wiring `acc_edges` and `elem_edges` to
/// `out_edges`.
///
/// Works identically for temporal loop bodies, serial chunk-merge epilogues,
/// and spatial inter-chiplet tree/linear merges.
fn emit_combine_dag(
    combine: &CombineProgram,
    acc_edges: &[ChannelID],
    elem_edges: &[ChannelID],
    out_edges: &[ChannelID],
    field_tiles: &[[SymTileDim; 2]],
    meta: &NodeMeta,
    st_from_elem: bool,
    emitted: &mut NodeVec,
) {
    assert_eq!(acc_edges.len(), combine.arity);
    assert_eq!(elem_edges.len(), combine.arity);
    assert_eq!(out_edges.len(), combine.arity);

    let expr_tiles = infer_combine_expr_tiles(combine, field_tiles);

    // Count how many consumers each expression node has (including outputs).
    let mut use_count = vec![0usize; combine.ops.len()];
    for op in &combine.ops {
        match op {
            CombineOp::Unary(_, a) => use_count[*a] += 1,
            CombineOp::Binary(_, a, b) => {
                use_count[*a] += 1;
                use_count[*b] += 1;
            }
            CombineOp::AccField(_) | CombineOp::ElemField(_) | CombineOp::Const(_) => {}
        }
    }
    for &out_idx in &combine.outputs {
        use_count[out_idx] += 1;
    }

    // Track if multiple ops refer to the same AccField / ElemField so we
    // share one Broadcast rather than double-consuming an input channel.
    let mut acc_users: Vec<usize> = vec![0; combine.arity];
    let mut elem_users: Vec<usize> = vec![0; combine.arity];
    for (idx, op) in combine.ops.iter().enumerate() {
        if use_count[idx] == 0 {
            continue;
        }
        match op {
            CombineOp::AccField(f) => acc_users[*f] += use_count[idx],
            CombineOp::ElemField(f) => elem_users[*f] += use_count[idx],
            _ => {}
        }
    }

    let make_fanout = |src: ChannelID,
                       count: usize,
                       ts: &[SymTileDim; 2],
                       emitted: &mut NodeVec|
     -> Vec<ChannelID> {
        if count <= 1 {
            vec![src]
        } else {
            let outs: Vec<ChannelID> = (0..count).map(|_| ChannelID::new()).collect();
            let mut bc = nodes::Broadcast::new_with_tile_size(src, outs.clone(), ts.clone());
            bc.meta = meta.clone();
            emitted.push(Box::new(bc));
            outs
        }
    };

    let mut acc_taps: Vec<Vec<ChannelID>> = (0..combine.arity)
        .map(|f| make_fanout(acc_edges[f], acc_users[f], &field_tiles[f], emitted))
        .collect();
    let mut elem_taps: Vec<Vec<ChannelID>> = (0..combine.arity)
        .map(|f| make_fanout(elem_edges[f], elem_users[f], &field_tiles[f], emitted))
        .collect();

    // Identify expressions that are both a state output AND used by >1 other
    // expression (e.g. `m_new` feeding feedback + two `Sub`s). Splitting their
    // fanout into a 2-way `[feedback, ext_tap]` Broadcast inside the recurrence
    // SCC and a second Broadcast outside keeps the SCC within the 4-lane
    // PMU_SCAN port budget.
    let mut output_expr_to_field: HashMap<usize, usize> = HashMap::new();
    for (f, &out_idx) in combine.outputs.iter().enumerate() {
        output_expr_to_field.insert(out_idx, f);
    }

    let make_expr_fanout = |idx: usize,
                            raw: ChannelID,
                            uses: usize,
                            ts: &[SymTileDim; 2],
                            emitted: &mut NodeVec|
     -> Vec<ChannelID> {
        if uses <= 1 {
            return vec![raw];
        }
        if st_from_elem && output_expr_to_field.contains_key(&idx) && uses > 2 {
            // 2-way inside SCC: [feedback_out, ext_tap]
            let fb_tap = ChannelID::new();
            let ext_tap = ChannelID::new();
            let mut inner_bc = nodes::Broadcast::new_with_tile_size(
                raw,
                vec![fb_tap, ext_tap],
                ts.clone(),
            );
            inner_bc.meta = meta.clone();
            emitted.push(Box::new(inner_bc));
            // External fanout for remaining `uses - 1` consumers.
            let mut ext_outs: Vec<ChannelID> = (0..(uses - 1)).map(|_| ChannelID::new()).collect();
            let mut outer_bc = nodes::Broadcast::new_with_tile_size(
                ext_tap,
                ext_outs.clone(),
                ts.clone(),
            );
            outer_bc.meta = meta.clone();
            emitted.push(Box::new(outer_bc));
            // Put external taps first (consumed by downstream ops), feedback tap last
            // (consumed by the final `combine.outputs` wiring loop).
            ext_outs.push(fb_tap);
            return ext_outs;
        }
        make_fanout(raw, uses, ts, emitted)
    };
    // Map each expression index to its available consumer channels.
    let mut expr_taps: Vec<Vec<ChannelID>> = vec![Vec::new(); combine.ops.len()];
    // Which output field (if any) directly owns expression `idx` when use_count == 1.
    let mut direct_out: HashMap<usize, ChannelID> = HashMap::new();
    for (f, &out_idx) in combine.outputs.iter().enumerate() {
        if use_count[out_idx] == 1 {
            direct_out.insert(out_idx, out_edges[f]);
        }
    }

    for (idx, op) in combine.ops.iter().enumerate() {
        let uses = use_count[idx];
        if uses == 0 {
            continue;
        }
        match op {
            CombineOp::AccField(f) => {
                for _ in 0..uses {
                    expr_taps[idx].push(acc_taps[*f].remove(0));
                }
            }
            CombineOp::ElemField(f) => {
                for _ in 0..uses {
                    expr_taps[idx].push(elem_taps[*f].remove(0));
                }
            }
            CombineOp::Const(scalar) => {
                let raw = direct_out.get(&idx).copied().unwrap_or_else(ChannelID::new);
                let mut lit = nodes::Literal::new_with_count(
                    Tile::from_scalar(*scalar),
                    raw,
                    expr_tiles[idx].clone(),
                    1,
                );
                lit.meta = meta.clone();
                emitted.push(Box::new(lit));
                expr_taps[idx] = make_fanout(raw, uses, &expr_tiles[idx], emitted);
            }
            CombineOp::Unary(uop, arg) => {
                let in_ch = expr_taps[*arg].remove(0);
                let raw = direct_out.get(&idx).copied().unwrap_or_else(ChannelID::new);
                let func = TypelessFunction {
                    operations: vec![(unary_to_operation(*uop), vec![0])],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                let mut map = nodes::Map::new_with_tile_size(
                    vec![in_ch],
                    raw,
                    func,
                    expr_tiles[idx].clone(),
                );
                map.meta = meta.clone();
                emitted.push(Box::new(map));
                expr_taps[idx] = make_expr_fanout(idx, raw, uses, &expr_tiles[idx], emitted);
            }
            CombineOp::Binary(bop, lhs, rhs) => {
                let in0 = expr_taps[*lhs].remove(0);
                let in1 = expr_taps[*rhs].remove(0);
                let raw = direct_out.get(&idx).copied().unwrap_or_else(ChannelID::new);
                let func = TypelessFunction {
                    operations: vec![(binary_to_operation(*bop), vec![0])],
                    n_inputs: 2,
                    n_outputs: 1,
                };
                let mut map = if st_from_elem {
                    nodes::Map::new_with_st_from_input(
                        vec![in0, in1],
                        raw,
                        func,
                        expr_tiles[idx].clone(),
                        1,
                    )
                } else {
                    nodes::Map::new_with_st_from_input(
                        vec![in0, in1],
                        raw,
                        func,
                        expr_tiles[idx].clone(),
                        0,
                    )
                };
                map.meta = meta.clone();
                emitted.push(Box::new(map));
                expr_taps[idx] = make_expr_fanout(idx, raw, uses, &expr_tiles[idx], emitted);
            }
        }
    }

    // Wire any output whose expression had fan-out > 1 (or came straight from a field).
    for (f, &out_idx) in combine.outputs.iter().enumerate() {
        let tap = expr_taps[out_idx].remove(0);
        if tap != out_edges[f] {
            // Re-target the Broadcast/node output edge directly to `out_edges[f]`
            // by rewriting the producer we just emitted.
            let mut rewired = false;
            for node in emitted.iter_mut().rev() {
                if node.rewrite_target(tap, vec![out_edges[f]]) {
                    rewired = true;
                    break;
                }
            }
            if !rewired {
                let mut bc = nodes::Broadcast::new_with_tile_size(
                    tap,
                    vec![out_edges[f]],
                    field_tiles[f].clone(),
                );
                bc.meta = meta.clone();
                emitted.push(Box::new(bc));
            }
        }
    }
}

/// Pass 2: Lower spatial multi-shard [`nodes::Reduce`] nodes (`shard_inputs.len() > 1`)
/// into `Tree`, `Linear`, or `Gather` topologies.
pub fn lower_spatial_reduces(graph: NodeVec, physical_tile_size: usize) -> (NodeVec, usize) {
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
    let mut spatial_count = 0usize;

    for node in graph {
        let Some(r) = node.as_any().downcast_ref::<nodes::Reduce>() else {
            out_graph.push(node);
            continue;
        };
        if r.shard_inputs.len() <= 1 {
            out_graph.push(node);
            continue;
        }
        assert!(
            r.combine.associative && r.combine.commutative,
            "Spatial Reduce {} requires associative & commutative CombineProgram",
            r.id
        );
        spatial_count += 1;
        let field_tiles = infer_field_tile_sizes(r, &producer_tiles, physical_tile_size);
        let topology = r.spatial_topology.unwrap_or(SpatialReduceTopology::Tree);

        let drain_tuple = |tuple: Vec<ChannelID>,
                           meta: &NodeMeta,
                           emitted: &mut NodeVec|
         -> Vec<ChannelID> {
            tuple
                .into_iter()
                .enumerate()
                .map(|(f, ch)| {
                    let tok = ChannelID::new();
                    let out = ChannelID::new();
                    let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![ch],
                        vec![tok],
                        vec![tok],
                        vec![out],
                        1,
                        vec![],
                        false,
                        None,
                        nodes::next_id(),
                        field_tiles[f].clone(),
                    );
                    buf.meta = meta.clone();
                    emitted.push(Box::new(buf));
                    out
                })
                .collect()
        };

        match topology {
            SpatialReduceTopology::Tree => {
                let mut current: Vec<(Vec<ChannelID>, Option<nodes::ChipletPlacement>)> = r
                    .shard_inputs
                    .iter()
                    .cloned()
                    .zip(r.shard_placements.iter().cloned())
                    .collect();
                let mut level = 0usize;
                while current.len() > 1 {
                    let final_level = current.len() <= 2;
                    let mut next = Vec::new();
                    let mut i = 0;
                    while i < current.len() {
                        if i + 1 == current.len() {
                            next.push(current[i].clone());
                            break;
                        }
                        let (a, place_a) = current[i].clone();
                        let (b, _) = current[i + 1].clone();
                        let mut lvl_meta = r.meta.clone();
                        lvl_meta.chiplet_placement = place_a.clone();
                        if let Some(ctx) = lvl_meta.context {
                            lvl_meta.context = Some(ctx + level);
                        }
                        let outs: Vec<ChannelID> = if final_level {
                            r.outputs.clone()
                        } else {
                            (0..r.combine.arity).map(|_| ChannelID::new()).collect()
                        };
                        emit_combine_dag(
                            &r.combine,
                            &a,
                            &b,
                            &outs,
                            &field_tiles,
                            &lvl_meta,
                            false,
                            &mut out_graph,
                        );
                        let carried = if final_level {
                            outs
                        } else {
                            drain_tuple(outs, &lvl_meta, &mut out_graph)
                        };
                        next.push((carried, place_a));
                        i += 2;
                    }
                    current = next;
                    level += 1;
                }
            }
            SpatialReduceTopology::Linear => {
                // Right-to-left chain in a single phase (matches `linear_grid_reduce`).
                let mut acc = r.shard_inputs.last().unwrap().clone();
                let total = r.shard_inputs.len();
                for idx in (0..total - 1).rev() {
                    let final_step = idx == 0;
                    let mut step_meta = r.meta.clone();
                    step_meta.chiplet_placement = r.shard_placements[idx].clone();
                    let outs: Vec<ChannelID> = if final_step {
                        r.outputs.clone()
                    } else {
                        (0..r.combine.arity).map(|_| ChannelID::new()).collect()
                    };
                    emit_combine_dag(
                        &r.combine,
                        &r.shard_inputs[idx],
                        &acc,
                        &outs,
                        &field_tiles,
                        &step_meta,
                        false,
                        &mut out_graph,
                    );
                    acc = if final_step {
                        outs
                    } else {
                        drain_tuple(outs, &step_meta, &mut out_graph)
                    };
                }
            }
            SpatialReduceTopology::Gather => {
                // Concatenate each field across shards into a single temporal stream,
                // then emit a standard temporal `Reduce` with `ctr = Literal(SP)`.
                let sp = r.shard_inputs.len();
                let mut gathered_fields = Vec::with_capacity(r.combine.arity);
                for f in 0..r.combine.arity {
                    let inputs_f: Vec<ChannelID> =
                        r.shard_inputs.iter().map(|s| s[f]).collect();
                    let merged = ChannelID::new();
                    let mut concat = nodes::Concatenate::new(inputs_f, merged, 0);
                    concat.tile_size = Some(field_tiles[f].clone());
                    concat.meta = r.meta.clone();
                    concat.meta.chiplet_placement = r.shard_placements[0].clone();
                    out_graph.push(Box::new(concat));
                    gathered_fields.push(merged);
                }
                let ctr_edge = ChannelID::new();
                let mut ctr_lit = nodes::Literal::new_with_count(
                    Tile::from_scalar(Scalar::U32(sp as u32)),
                    ctr_edge,
                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                    r.invocations.max(1),
                );
                ctr_lit.meta = r.meta.clone();
                ctr_lit.meta.chiplet_placement = r.shard_placements[0].clone();
                out_graph.push(Box::new(ctr_lit));

                let mut temporal = nodes::Reduce::new_temporal(
                    gathered_fields,
                    r.outputs.clone(),
                    Some(ctr_edge),
                    r.combine.clone(),
                    r.neutral.clone(),
                    field_tiles.into_iter().map(Some).collect(),
                    1,
                );
                temporal.chunking = ReduceChunking::Static(1);
                temporal.feedback_buffer = Some(true);
                temporal.use_emit_final = r.use_emit_final;
                temporal.invocations = r.invocations;
                temporal.meta = r.meta.clone();
                temporal.meta.chiplet_placement = r.shard_placements[0].clone();
                out_graph.push(Box::new(temporal));
            }
        }
    }

    (out_graph, spatial_count)
}

/// Emit one temporal strided-dealing recurrence over `inputs` -> `finals`
/// using `Select(emit_final = true)` + `CombineProgram` DAG + optional carry
/// `Bufferize` (zero `TakeLast`, zero `t_st`).
#[allow(clippy::too_many_arguments)]
fn emit_select_reduce_ring(
    combine: &CombineProgram,
    inputs: &[ChannelID],
    finals: &[ChannelID],
    ctr: ChannelID,
    ctr_literal: Option<&nodes::Literal>,
    neutral: &[Scalar],
    field_tiles: &[[SymTileDim; 2]],
    chunk_factor: usize,
    feedback_buffer: bool,
    invocations: usize,
    physical_tile_size: usize,
    meta: &NodeMeta,
    emitted: &mut NodeVec,
) {
    let arity = combine.arity;
    // Clone a private Literal per Select when `ctr` is a static Literal so
    // `scan_pmu::fold_controls` can fold `(Counter, Literal)` into autonomous
    // `Select.static_scan` (saving 2 external input lanes per PMU_SCAN group).
    let ctr_taps: Vec<ChannelID> = if arity == 1 {
        vec![ctr]
    } else if let Some(lit_proto) = ctr_literal {
        (0..arity)
            .map(|f| {
                let s_f = tile_fold_count(&field_tiles[f], physical_tile_size);
                let num_contexts = s_f * chunk_factor.max(1);
                let ch = ChannelID::new();
                let mut lit = nodes::Literal::new_with_count(
                    lit_proto.value.clone(),
                    ch,
                    lit_proto.get_tile_size().unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]),
                    (invocations * num_contexts).max(1),
                );
                lit.meta = meta.clone();
                emitted.push(Box::new(lit));
                ch
            })
            .collect()
    } else {
        let outs: Vec<ChannelID> = (0..arity).map(|_| ChannelID::new()).collect();
        let mut bc = nodes::Broadcast::new_with_tile_size(
            ctr,
            outs.clone(),
            [SymTileDim::Static(1), SymTileDim::Static(1)],
        );
        bc.meta = meta.clone();
        emitted.push(Box::new(bc));
        outs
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
        let mut trig_ctr = nodes::Counter::new_with_tile_size(
            None,
            trigger,
            (invocations * num_contexts).max(1),
            field_tiles[f].clone(),
        );
        trig_ctr.meta = meta.clone();
        emitted.push(Box::new(trig_ctr));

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

    // Emit the generic CombineProgram DAG feeding back into every Select.
    emit_combine_dag(
        combine,
        &acc_edges,
        inputs,
        &fb_write_edges,
        field_tiles,
        meta,
        true,
        emitted,
    );
}

/// Passes 3 & 4: Lower all temporal [`nodes::Reduce`] nodes to hardware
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
    let mut lowered_count = 0usize;
    let mut chunked_count = 0usize;

    for node in graph {
        let Some(r) = node.as_any().downcast_ref::<nodes::Reduce>() else {
            out_graph.push(node);
            continue;
        };
        assert_eq!(
            r.shard_inputs.len(),
            1,
            "Reduce {}: spatial reduces must be lowered before lower_temporal_reduces",
            r.id
        );
        lowered_count += 1;

        let field_tiles = infer_field_tile_sizes(r, &producer_tiles, physical_tile_size);
        let chunks = match r.chunking {
            ReduceChunking::Static(c) => c.max(1),
            ReduceChunking::Auto => 1,
        };
        let fb = r.feedback_buffer.unwrap_or(false);

        // Fast path: trivial 1-field Add or single-tile Max with C == 1 -> existing Accum.
        if chunks == 1 {
            if let Some(bop) = r.combine.trivial_binary_op() {
                let single_phys = tile_fold_count(&field_tiles[0], physical_tile_size) == 1;
                if bop == CombineBinaryOp::Add || (bop == CombineBinaryOp::Max && single_phys) {
                    let func = TypelessFunction {
                        operations: vec![(binary_to_operation(bop), vec![0])],
                        n_inputs: 2,
                        n_outputs: 1,
                    };
                    let mut accum = nodes::Accum::new_with_tile_size(
                        vec![r.shard_inputs[0][0]],
                        r.outputs[0],
                        func,
                        r.reduce_rank.max(1),
                        r.neutral[0],
                        field_tiles[0].clone(),
                    );
                    accum.meta = r.meta.clone();
                    out_graph.push(Box::new(accum));
                    continue;
                }
            }
        }

        let ctr = r.ctr.unwrap_or_else(|| {
            panic!(
                "Reduce {}: temporal multi-field/chunked Reduce requires `ctr` edge",
                r.id
            )
        });

        let ctr_lit = literal_producers.get(&ctr);
        if chunks == 1 {
            emit_select_reduce_ring(
                &r.combine,
                &r.shard_inputs[0],
                &r.outputs,
                ctr,
                ctr_lit,
                &r.neutral,
                &field_tiles,
                1,
                fb,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );
        } else {
            chunked_count += 1;
            // Stage 1: strided-interleaved inner reduce emitting `C` finals per invocation
            // on each Select's `emit_final` port (t_st-free, zero TakeLast).
            let chunk_finals: Vec<ChannelID> =
                (0..r.combine.arity).map(|_| ChannelID::new()).collect();
            let per_chunk_lit = ctr_lit.map(|lit| {
                let mut per_c = lit.clone();
                if let Some(row) = per_c.value.data.first_mut() {
                    for v in row.iter_mut() {
                        *v = match *v {
                            Scalar::U32(n) => Scalar::U32(((n as usize + chunks - 1) / chunks).max(1) as u32),
                            Scalar::U64(n) => Scalar::U64(((n as usize + chunks - 1) / chunks).max(1) as u64),
                            Scalar::I32(n) if n > 0 => Scalar::I32(((n as usize + chunks - 1) / chunks).max(1) as i32),
                            other => other,
                        };
                    }
                }
                per_c
            });
            emit_select_reduce_ring(
                &r.combine,
                &r.shard_inputs[0],
                &chunk_finals,
                ctr,
                per_chunk_lit.as_ref(),
                &r.neutral,
                &field_tiles,
                chunks,
                fb,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );

            // Stage 2: generic serial C-to-1 monoid epilogue using the EXACT SAME
            // CombineProgram with `C = 1` and `ctr = Literal(chunks)` — zero
            // reconvergent diamond, zero fast-path bufferizes, zero `t_st`.
            let epilogue_ctr = ChannelID::new();
            let ep_lit = nodes::Literal::new_with_count(
                Tile::from_scalar(Scalar::U32(chunks as u32)),
                epilogue_ctr,
                [SymTileDim::Static(1), SymTileDim::Static(1)],
                r.invocations.max(1),
            );
            if r.combine.arity == 1 {
                let mut l = ep_lit.clone();
                l.meta = r.meta.clone();
                out_graph.push(Box::new(l));
            }

            emit_select_reduce_ring(
                &r.combine,
                &chunk_finals,
                &r.outputs,
                epilogue_ctr,
                Some(&ep_lit),
                &r.neutral,
                &field_tiles,
                1,
                false,
                r.invocations,
                physical_tile_size,
                &r.meta,
                &mut out_graph,
            );
        }
    }

    (out_graph, lowered_count, chunked_count)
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

    let (graph, spatial_count) = lower_spatial_reduces(graph, physical_tile_size);
    let (graph, decisions) = choose_reduce_chunking(graph, &cfg);
    let (graph, temporal_count, chunked_count) = lower_temporal_reduces(graph, physical_tile_size);

    let report = ReduceLoweringReport {
        reduces_lowered: spatial_count + temporal_count,
        spatial_reduces_lowered: spatial_count,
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

    fn attention_combine_program() -> CombineProgram {
        // Generic 3-field online-softmax monoid: (m, l, O) -> (m', l', O')
        // No shapes hardcoded anywhere in the program!
        let mut p = CombineProgram::new(3, true, true);
        let ma = p.acc(0);
        let la = p.acc(1);
        let oa = p.acc(2);
        let mb = p.elem(0);
        let lb = p.elem(1);
        let ob = p.elem(2);
        let m = p.binary(CombineBinaryOp::Max, ma, mb);
        let dm_a = p.binary(CombineBinaryOp::Sub, ma, m);
        let dm_b = p.binary(CombineBinaryOp::Sub, mb, m);
        let wa = p.unary(CombineUnaryOp::Exp, dm_a);
        let wb = p.unary(CombineUnaryOp::Exp, dm_b);
        let la_s = p.binary(CombineBinaryOp::Mul, la, wa);
        let lb_s = p.binary(CombineBinaryOp::Mul, lb, wb);
        let l = p.binary(CombineBinaryOp::Add, la_s, lb_s);
        let oa_s = p.binary(CombineBinaryOp::Mul, oa, wa);
        let ob_s = p.binary(CombineBinaryOp::Mul, ob, wb);
        let o = p.binary(CombineBinaryOp::Add, oa_s, ob_s);
        p.with_outputs(vec![m, l, o])
    }

    #[test]
    fn auto_chunking_selects_optimal_c_across_regimes() {
        let cfg = ChunkingModelConfig::default();
        // Short sequence (N=2): C=1 avoids merge overhead.
        let (c_short, _, _) = choose_chunk_factor(&[1, 1, 4], Some(2), Some(4), None, &cfg);
        assert_eq!(c_short, 1);

        // Long sequence (N=128), GPT-OSS shape (R=8, d=64 -> S_O=4, T_ff=4):
        // L=17, T_ff=4 -> C_lat = ceil(17/4) = 5 -> C=8 gives full utilization.
        let (c_long, fb_long, _) = choose_chunk_factor(&[1, 1, 4], Some(128), Some(4), None, &cfg);
        assert!(c_long >= 4 && c_long <= 16, "unexpected C*={c_long}");
        assert_eq!(fb_long, 4 * c_long > cfg.net_credit_depth);

        // Unknown/dynamic sequence length: picks power-of-two hiding loop latency.
        let (c_dyn, _, _) = choose_chunk_factor(&[1, 1, 4], None, Some(4), None, &cfg);
        assert_eq!(c_dyn, 8);
    }

    #[test]
    fn trivial_add_and_max_lower_to_accum() {
        let mut p_add = CombineProgram::new(1, true, true);
        let a = p_add.acc(0);
        let b = p_add.elem(0);
        let s = p_add.binary(CombineBinaryOp::Add, a, b);
        let p_add = p_add.with_outputs(vec![s]);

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
            attention_combine_program(),
            vec![Scalar::FP32(-3.3895314e38), Scalar::FP32(0.0), Scalar::FP32(0.0)],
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
        assert!(selects.iter().all(|s| s.emit_final && s.index_output.is_some()));
        // All 3 inner chunked recurrences are detected as complete PMU_SCAN SCCs!
        let sccs = scan_pmu::recurrences(&lowered);
        assert_eq!(sccs.len(), 3, "expected 3 PMU_SCAN recurrences (m, l, O), got {}", sccs.len());
    }
}
