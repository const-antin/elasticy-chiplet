//! Synthetic lowering and DAM dataflow fixtures. These tests construct Rust
//! nodes directly. Use the STeP benchmark for placed Bluesim cycle counts.

use std::collections::HashMap;
use std::time::Instant;

use dam::{
    channel::Receiver,
    context::Context,
    dam_macros::context_macro,
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    structures::ContextInfo,
    utility_contexts::GeneratorContext,
};

use compiler::compiler::df::{
    data::{Message, TaggedTile, Tile as DfTile},
    operators::{Accum, BinaryMap, Broadcast, RepeatStatic, Select, TakeLast, UnaryMap},
};
use compiler::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
use compiler::compiler::graph::nodes::{
    self, IterationBody, ReduceChunking,
};
use compiler::compiler::graph::tile::{SymTileDim, Tile as IrTile};
use compiler::compiler::passes::{
    config_gen::bsv::ConvertPackedToDynamicBluespecPass,
    port_assignment,
    rewrites::{
        reduce_lower::{choose_chunk_factor, lower_reduces, ChunkingModelConfig},
        scan_pmu,
    },
};
use compiler::compiler::scalar::Scalar;
use dam::channel::ChannelID;

const SOFTMAX_MAX_NEUTRAL: f32 = -3.3895314e38;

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

// ============================================================================
// 1. Lowering Performance & PMU_SCAN Packing Verification
// ============================================================================

#[test]
fn bench_lowering_and_verify_pmu_scan_packing() {
    println!("\n=== 1. Canonical Reduce Lowering & Auto-Chunking Benchmark ===");
    println!(
        "{:<22} {:>6} {:>6} {:>10} {:>10} {:>10} {:>10} {:>10}",
        "Config", "C*", "FB_Buf", "Nodes_In", "Nodes_Out", "TakeLast", "PMU_SCAN", "Lower(us)"
    );

    let cases: Vec<(
        &str,
        [usize; 2],
        Option<usize>,
        ReduceChunking,
        Option<bool>,
    )> = vec![
        (
            "GPT-OSS C=1",
            [16, 64],
            Some(128),
            ReduceChunking::Static(1),
            Some(true),
        ),
        (
            "GPT-OSS C=4",
            [16, 64],
            Some(128),
            ReduceChunking::Static(4),
            Some(true),
        ),
        (
            "GPT-OSS C=8",
            [16, 64],
            Some(128),
            ReduceChunking::Static(8),
            Some(true),
        ),
        (
            "GPT-OSS Auto(N=2)",
            [16, 64],
            Some(2),
            ReduceChunking::Auto,
            None,
        ),
        (
            "GPT-OSS Auto(N=128)",
            [16, 64],
            Some(128),
            ReduceChunking::Auto,
            None,
        ),
        (
            "Qwen128 Auto(N=128)",
            [16, 128],
            Some(128),
            ReduceChunking::Auto,
            None,
        ),
        (
            "No length hint",
            [16, 64],
            None,
            ReduceChunking::Auto,
            None,
        ),
    ];

    for (label, o_shape, seq_hint, chunking, fb_hint) in cases {
        // 20-iteration timing for stable microsecond measurement.
        let iters = 20usize;
        let mut last_graph = Vec::new();
        let mut last_report = Default::default();
        let t0 = Instant::now();
        for _ in 0..iters {
            let ctr_ch = ChannelID::new();
            let mut ctr_lit = nodes::Literal::new_with_count(
                IrTile::from_scalar(Scalar::U32(seq_hint.unwrap_or(64) as u32)),
                ctr_ch,
                [SymTileDim::Static(1), SymTileDim::Static(1)],
                1,
            );
            ctr_lit.meta.context = Some(0);

            let mut r = nodes::Reduce::new_temporal(
                vec![ChannelID::new(), ChannelID::new(), ChannelID::new()],
                vec![ChannelID::new(), ChannelID::new(), ChannelID::new()],
                Some(ctr_ch),
                attention_body(),
                vec![
                    Scalar::FP32(SOFTMAX_MAX_NEUTRAL),
                    Scalar::FP32(0.0),
                    Scalar::FP32(0.0),
                ],
                vec![
                    Some([SymTileDim::Static(o_shape[0]), SymTileDim::Static(1)]),
                    Some([SymTileDim::Static(o_shape[0]), SymTileDim::Static(1)]),
                    Some([
                        SymTileDim::Static(o_shape[0]),
                        SymTileDim::Static(o_shape[1]),
                    ]),
                ],
                1,
            );
            r.chunking = chunking;
            r.seq_tiles_hint = seq_hint;
            r.feedback_buffer = fb_hint;
            r.meta.context = Some(0);

            let (lowered, report) = lower_reduces(vec![Box::new(ctr_lit), Box::new(r)], 16);
            last_graph = lowered;
            last_report = report;
        }
        let avg_us = t0.elapsed().as_secs_f64() * 1e6 / iters as f64;

        // Verify zero TakeLast and t_st-free Select.emit_final on every Select.
        let take_last_cnt = last_graph
            .iter()
            .filter(|n| n.as_any().is::<nodes::TakeLast>())
            .count();
        assert_eq!(take_last_cnt, 0, "{label}: expected 0 TakeLast nodes");
        for n in &last_graph {
            if let Some(s) = n.as_any().downcast_ref::<nodes::Select>() {
                assert!(s.emit_final, "{label}: expected emit_final=true on Select");
                assert!(
                    s.index_output.is_some(),
                    "{label}: expected final output port on Select"
                );
            }
        }

        // Verify PMU_SCAN SCC detection and real 4-lane scan_layout fitting!
        let folded = scan_pmu::fold_controls(last_graph);
        let sccs = scan_pmu::recurrences(&folded);
        let mut fitted_pmu_scan = 0usize;
        for (scc_idx, ids) in sccs.iter().enumerate() {
            let layout = port_assignment::scan_layout(&folded, ids, &[]);
            assert!(
                layout.is_some(),
                "{label}: SCC {scc_idx} (len={}) failed 4-lane PMU_SCAN scan_layout!",
                ids.len()
            );
            fitted_pmu_scan += 1;

            // Also verify BSV PackedConfigs codegen succeeds for every PMU_SCAN group!
            let dir = std::env::temp_dir()
                .join(format!("reduce_pmu_scan_{}_{scc_idx}", std::process::id()))
                .to_string_lossy()
                .into_owned();
            std::fs::create_dir_all(&dir).unwrap();
            let group = (
                "PMU_SCAN".to_string(),
                ids.clone(),
                scan_pmu::pipeline_types(),
            );
            ConvertPackedToDynamicBluespecPass::new(16, dir.clone()).convert_to_bluespec(
                &folded,
                &vec![group],
                &HashMap::from([(0, (0, 0))]),
            );
            let bsv = std::fs::read_to_string(format!("{dir}/PackedConfigs.bsv")).unwrap();
            assert!(
                bsv.contains("emit_final: True"),
                "{label}: PackedConfigs.bsv missing `emit_final: True`"
            );
        }

        let dec = &last_report.decisions[0];
        if seq_hint.is_none() {
            assert!(dec.chosen_chunks >= 4, "{label}: expected ragged Auto C >= 4, got {}", dec.chosen_chunks);
            assert!(dec.estimated_ii.is_some());
        }
        if dec.feedback_buffer {
            assert_eq!(
                fitted_pmu_scan, 3,
                "{label}: expected all 3 recurrences (m, l, O) to fit PMU_SCAN!"
            );
        }

        println!(
            "{:<22} {:>6} {:>6} {:>10} {:>10} {:>10} {:>10} {:>10.1}",
            label,
            dec.chosen_chunks,
            dec.feedback_buffer,
            last_report.nodes_before,
            last_report.nodes_after,
            take_last_cnt,
            fitted_pmu_scan,
            avg_us
        );
    }

}

// ============================================================================
// 2. DAM Dataflow Numerical & E2E Cycle Benchmark: Baseline vs Canonical Reduce
// ============================================================================

fn to_f32(t: DfTile) -> f32 {
    f32::from_bits(t.data as u32)
}
fn from_f32(v: f32) -> DfTile {
    DfTile {
        data: v.to_bits() as u128,
        ..Default::default()
    }
}
fn tile_f32(v: f32) -> Message {
    Message::Tile(TaggedTile {
        tile: from_f32(v),
        st: 0,
        t_st: 0,
    })
}
fn max_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a).max(to_f32(b)))
}
fn sub_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a) - to_f32(b))
}
fn mul_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a) * to_f32(b))
}
fn add_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a) + to_f32(b))
}
fn div_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a) / to_f32(b))
}
fn exp_fn(a: DfTile) -> DfTile {
    from_f32(to_f32(a).exp())
}

fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
    Box::new(data.into_iter().chain(std::iter::once(Message::End)))
}
fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
    Box::new(
        (0..n)
            .map(|_| tile_f32(0.0))
            .chain(std::iter::once(Message::End)),
    )
}
fn ctr_max_stream(counts: Vec<usize>) -> Box<dyn Iterator<Item = Message>> {
    Box::new(
        counts
            .into_iter()
            .map(|c| {
                Message::Tile(TaggedTile {
                    tile: DfTile {
                        data: c as u128,
                        ..Default::default()
                    },
                    st: 0,
                    t_st: 0,
                })
            })
            .chain(std::iter::once(Message::End)),
    )
}

fn close_last_logical(mut msgs: Vec<Message>, physical_tiles: usize) -> Vec<Message> {
    let from = msgs.len().saturating_sub(physical_tiles);
    for m in msgs.iter_mut().skip(from) {
        if let Message::Tile(t) = m {
            t.t_st = 1;
        }
    }
    if let Some(Message::Tile(t)) = msgs.last_mut() {
        t.st = 1;
    }
    msgs
}

#[context_macro]
struct Collector {
    input: Receiver<Message>,
    collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
}
impl Collector {
    fn new(
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    ) -> Self {
        let s = Self {
            input,
            collected,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s
    }
}
impl Context for Collector {
    fn run(&mut self) {
        let mut out = Vec::new();
        loop {
            match self.input.dequeue(&self.time) {
                Ok(el) => {
                    let done = matches!(el.data, Message::End);
                    out.push(el.data);
                    self.time.incr_cycles(1);
                    if done {
                        break;
                    }
                }
                Err(_) => break,
            }
        }
        *self.collected.lock().unwrap() = out;
    }
}

fn fp64_reference(scores: &[f32], values: &[f32]) -> f32 {
    let m = scores
        .iter()
        .copied()
        .map(f64::from)
        .fold(f64::NEG_INFINITY, f64::max);
    let ws: Vec<f64> = scores.iter().map(|&s| (f64::from(s) - m).exp()).collect();
    let l: f64 = ws.iter().sum();
    let o: f64 = ws.iter().zip(values).map(|(w, &v)| w * f64::from(v)).sum();
    (o / l) as f32
}

/// Baseline FlashDecode in DAM: 3 coupled Scans + TakeLast (t_st) + 2-Pass Accum merge.
fn run_baseline_flashdecode(scores: &[f32], values: &[f32], chunks: usize) -> (f32, u64) {
    let t = scores.len();
    let per_chunk = (t + chunks - 1) / chunks;
    let padded = per_chunk * chunks;
    let mut s_pad = scores.to_vec();
    let mut v_pad = values.to_vec();
    s_pad.resize(padded, f32::NEG_INFINITY);
    v_pad.resize(padded, 0.0);

    let s_msgs = close_last_logical(s_pad.iter().map(|&x| tile_f32(x)).collect(), chunks);
    let v_msgs = close_last_logical(v_pad.iter().map(|&x| tile_f32(x)).collect(), chunks);

    let mut pb = ProgramBuilder::default();
    let cap = (chunks * 4).max(16);

    let (s_tx, s_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || data_then_end(s_msgs.clone()),
        s_tx,
    ));
    let (s_m_tx, s_m_rx) = pb.bounded(cap);
    let (s_p_tx, s_p_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(vec![true, true], s_rx, vec![s_m_tx, s_p_tx]));

    let (v_tx, v_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || data_then_end(v_msgs.clone()),
        v_tx,
    ));

    // m-scan
    let (tm_tx, tm_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || triggers_then_end(chunks),
        tm_tx,
    ));
    let (cm_tx, cm_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || ctr_max_stream(vec![per_chunk; chunks]),
        cm_tx,
    ));
    let (fb_m_tx, fb_m_rx) = pb.bounded(cap);
    let (sel_m_tx, sel_m_rx) = pb.bounded(cap);
    pb.add_child(Select::new_with_contexts(
        cm_rx,
        TaggedTile {
            tile: from_f32(SOFTMAX_MAX_NEUTRAL),
            st: 0,
            t_st: 0,
        },
        tm_rx,
        fb_m_rx,
        sel_m_tx,
        chunks,
    ));
    let (mp_max_tx, mp_max_rx) = pb.bounded(cap);
    let (mp_sub_tx, mp_sub_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true, true],
        sel_m_rx,
        vec![mp_max_tx, mp_sub_tx],
    ));
    let (mn_tx, mn_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        max_fn,
        None,
        Some(1),
        mp_max_rx,
        s_m_rx,
        mn_tx,
    ));
    let (mn_r_tx, mn_r_rx) = pb.bounded(cap);
    let (mn_p_tx, mn_p_rx) = pb.bounded(cap);
    let (mn_tl_tx, mn_tl_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true; 4],
        mn_rx,
        vec![fb_m_tx, mn_r_tx, mn_p_tx, mn_tl_tx],
    ));

    // rescale = exp(m_prior - m_next)
    let (r_sub_tx, r_sub_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        sub_fn,
        None,
        Some(1),
        mp_sub_rx,
        mn_r_rx,
        r_sub_tx,
    ));
    let (r_exp_tx, r_exp_rx) = pb.bounded(cap);
    pb.add_child(UnaryMap::new(exp_fn, r_sub_rx, r_exp_tx));
    let (r_l_tx, r_l_rx) = pb.bounded(cap);
    let (r_o_tx, r_o_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true, true],
        r_exp_rx,
        vec![r_l_tx, r_o_tx],
    ));

    // P = exp(S - m_next), pv = P * V
    let (p_sub_tx, p_sub_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        sub_fn,
        None,
        Some(0),
        s_p_rx,
        mn_p_rx,
        p_sub_tx,
    ));
    let (p_exp_tx, p_exp_rx) = pb.bounded(cap);
    pb.add_child(UnaryMap::new(exp_fn, p_sub_rx, p_exp_tx));
    let (p_l_tx, p_l_rx) = pb.bounded(cap);
    let (p_v_tx, p_v_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true, true],
        p_exp_rx,
        vec![p_l_tx, p_v_tx],
    ));
    let (pv_tx, pv_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        mul_fn,
        None,
        Some(1),
        p_v_rx,
        v_rx,
        pv_tx,
    ));

    // l-scan
    let (tl_tx, tl_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || triggers_then_end(chunks),
        tl_tx,
    ));
    let (cl_tx, cl_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || ctr_max_stream(vec![per_chunk; chunks]),
        cl_tx,
    ));
    let (fb_l_tx, fb_l_rx) = pb.bounded(cap);
    let (sel_l_tx, sel_l_rx) = pb.bounded(cap);
    pb.add_child(Select::new_with_contexts(
        cl_rx,
        TaggedTile {
            tile: from_f32(0.0),
            st: 0,
            t_st: 0,
        },
        tl_rx,
        fb_l_rx,
        sel_l_tx,
        chunks,
    ));
    let (ls_tx, ls_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        mul_fn,
        None,
        Some(1),
        sel_l_rx,
        r_l_rx,
        ls_tx,
    ));
    let (ln_tx, ln_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        add_fn,
        None,
        Some(1),
        ls_rx,
        p_l_rx,
        ln_tx,
    ));
    let (l_tl_tx, l_tl_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true, true],
        ln_rx,
        vec![fb_l_tx, l_tl_tx],
    ));

    // o-scan
    let (to_tx, to_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || triggers_then_end(chunks),
        to_tx,
    ));
    let (co_tx, co_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || ctr_max_stream(vec![per_chunk; chunks]),
        co_tx,
    ));
    let (fb_o_tx, fb_o_rx) = pb.bounded(cap);
    let (sel_o_tx, sel_o_rx) = pb.bounded(cap);
    pb.add_child(Select::new_with_contexts(
        co_rx,
        TaggedTile {
            tile: from_f32(0.0),
            st: 0,
            t_st: 0,
        },
        to_rx,
        fb_o_rx,
        sel_o_tx,
        chunks,
    ));
    let (os_tx, os_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        mul_fn,
        None,
        Some(1),
        sel_o_rx,
        r_o_rx,
        os_tx,
    ));
    let (on_tx, on_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        add_fn,
        None,
        Some(1),
        os_rx,
        pv_rx,
        on_tx,
    ));
    let (o_tl_tx, o_tl_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(
        vec![true, true],
        on_rx,
        vec![fb_o_tx, o_tl_tx],
    ));

    // TakeLast (uses t_st >= 1)
    let (mf_tx, mf_rx) = pb.bounded(cap);
    pb.add_child(TakeLast::new(mn_tl_rx, mf_tx, 1));
    let (lf_tx, lf_rx) = pb.bounded(cap);
    pb.add_child(TakeLast::new(l_tl_rx, lf_tx, 1));
    let (of_tx, of_rx) = pb.bounded(cap);
    pb.add_child(TakeLast::new(o_tl_rx, of_tx, 1));

    let (out_tx, out_rx) = pb.bounded(cap);
    if chunks == 1 {
        let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(mf_rx, sink));
        pb.add_child(BinaryMap::new_with_st_from_input(
            div_fn,
            None,
            Some(0),
            of_rx,
            lf_rx,
            out_tx,
        ));
    } else {
        let (mf_a_tx, mf_a_rx) = pb.bounded(cap);
        let (mf_b_tx, mf_b_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true],
            mf_rx,
            vec![mf_a_tx, mf_b_tx],
        ));
        let (mg_tx, mg_rx) = pb.bounded(cap);
        pb.add_child(Accum::new(1, max_fn, mf_a_rx, mg_tx));
        let (mg_r_tx, mg_r_rx) = pb.bounded(cap);
        pb.add_child(RepeatStatic::new(chunks as u16, mg_rx, mg_r_tx));
        let (ws_tx, ws_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            sub_fn,
            None,
            Some(0),
            mf_b_rx,
            mg_r_rx,
            ws_tx,
        ));
        let (w_tx, w_rx) = pb.bounded(cap);
        pb.add_child(UnaryMap::new(exp_fn, ws_rx, w_tx));
        let (wl_tx, wl_rx) = pb.bounded(cap);
        let (wo_tx, wo_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(vec![true, true], w_rx, vec![wl_tx, wo_tx]));
        let (lw_tx, lw_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(0),
            lf_rx,
            wl_rx,
            lw_tx,
        ));
        let (lg_tx, lg_rx) = pb.bounded(cap);
        pb.add_child(Accum::new(1, add_fn, lw_rx, lg_tx));
        let (ow_tx, ow_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(0),
            of_rx,
            wo_rx,
            ow_tx,
        ));
        let (og_tx, og_rx) = pb.bounded(cap);
        pb.add_child(Accum::new(1, add_fn, ow_rx, og_tx));
        pb.add_child(BinaryMap::new_with_st_from_input(
            div_fn,
            None,
            Some(0),
            og_rx,
            lg_rx,
            out_tx,
        ));
    }

    let out_buf = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(out_rx, out_buf.clone()));

    let sim = pb
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()
                .unwrap(),
        )
        .unwrap()
        .run(RunOptions::default());
    let cycles = sim.elapsed_cycles().unwrap_or(0);
    let msgs = out_buf.lock().unwrap();
    let val = match msgs[0] {
        Message::Tile(tt) => to_f32(tt.tile),
        _ => panic!("expected Tile"),
    };
    (val, cycles)
}

/// Canonical Reduce FlashDecode in DAM: feed-forward block summary + `t_st`-free
/// `Select::new_with_contexts_and_final` rings + serial monoid epilogue (`C > 1`).
/// Zero `TakeLast`, zero `t_st`!
fn run_canonical_reduce_flashdecode(
    invocations: &[(&[f32], &[f32])],
    chunks: usize,
) -> (Vec<f32>, u64) {
    let mut m_msgs = Vec::new();
    let mut l_msgs = Vec::new();
    let mut o_msgs = Vec::new();
    let mut per_chunk_counts = Vec::new();

    for (scores, values) in invocations {
        let t = scores.len();
        let per_chunk = (t + chunks - 1) / chunks;
        let padded = per_chunk * chunks;
        for _ in 0..chunks {
            per_chunk_counts.push(per_chunk);
        }
        for i in 0..padded {
            if i < t {
                let s = scores[i];
                let v = values[i];
                m_msgs.push(tile_f32(s));
                l_msgs.push(tile_f32(1.0));
                o_msgs.push(tile_f32(v));
            } else {
                m_msgs.push(tile_f32(SOFTMAX_MAX_NEUTRAL));
                l_msgs.push(tile_f32(0.0));
                o_msgs.push(tile_f32(0.0));
            }
        }
    }

    let n_inv = invocations.len();
    let mut pb = ProgramBuilder::default();
    let cap = (chunks * 4).max(16);

    let (mj_tx, mj_rx) = pb.bounded(cap);
    let (lj_tx, lj_rx) = pb.bounded(cap);
    let (oj_tx, oj_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || data_then_end(m_msgs.clone()),
        mj_tx,
    ));
    pb.add_child(GeneratorContext::new(
        move || data_then_end(l_msgs.clone()),
        lj_tx,
    ));
    pb.add_child(GeneratorContext::new(
        move || data_then_end(o_msgs.clone()),
        oj_tx,
    ));

    let wire_ring = |pb: &mut ProgramBuilder,
                     mj_rx: Receiver<Message>,
                     lj_rx: Receiver<Message>,
                     oj_rx: Receiver<Message>,
                     ctrs: Vec<usize>,
                     ring_contexts: usize|
     -> (Receiver<Message>, Receiver<Message>, Receiver<Message>) {
        let total_triggers = ctrs.len();
        let (tm_tx, tm_rx) = pb.bounded(cap);
        let (tl_tx, tl_rx) = pb.bounded(cap);
        let (to_tx, to_rx) = pb.bounded(cap);
        pb.add_child(GeneratorContext::new(
            move || triggers_then_end(total_triggers),
            tm_tx,
        ));
        pb.add_child(GeneratorContext::new(
            move || triggers_then_end(total_triggers),
            tl_tx,
        ));
        pb.add_child(GeneratorContext::new(
            move || triggers_then_end(total_triggers),
            to_tx,
        ));

        let ctrs_m = ctrs.clone();
        let ctrs_l = ctrs.clone();
        let ctrs_o = ctrs;
        let (cm_tx, cm_rx) = pb.bounded(cap);
        let (cl_tx, cl_rx) = pb.bounded(cap);
        let (co_tx, co_rx) = pb.bounded(cap);
        pb.add_child(GeneratorContext::new(
            move || ctr_max_stream(ctrs_m.clone()),
            cm_tx,
        ));
        pb.add_child(GeneratorContext::new(
            move || ctr_max_stream(ctrs_l.clone()),
            cl_tx,
        ));
        pb.add_child(GeneratorContext::new(
            move || ctr_max_stream(ctrs_o.clone()),
            co_tx,
        ));

        let (fb_m_tx, fb_m_rx) = pb.bounded(cap);
        let (sel_m_tx, sel_m_rx) = pb.bounded(cap);
        let (fin_m_tx, fin_m_rx) = pb.bounded(cap);
        pb.add_child(Select::new_with_contexts_and_final(
            cm_rx,
            TaggedTile {
                tile: from_f32(SOFTMAX_MAX_NEUTRAL),
                st: 0,
                t_st: 0,
            },
            tm_rx,
            fb_m_rx,
            sel_m_tx,
            ring_contexts,
            fin_m_tx,
        ));

        let (fb_l_tx, fb_l_rx) = pb.bounded(cap);
        let (sel_l_tx, sel_l_rx) = pb.bounded(cap);
        let (fin_l_tx, fin_l_rx) = pb.bounded(cap);
        pb.add_child(Select::new_with_contexts_and_final(
            cl_rx,
            TaggedTile {
                tile: from_f32(0.0),
                st: 0,
                t_st: 0,
            },
            tl_rx,
            fb_l_rx,
            sel_l_tx,
            ring_contexts,
            fin_l_tx,
        ));

        let (fb_o_tx, fb_o_rx) = pb.bounded(cap);
        let (sel_o_tx, sel_o_rx) = pb.bounded(cap);
        let (fin_o_tx, fin_o_rx) = pb.bounded(cap);
        pb.add_child(Select::new_with_contexts_and_final(
            co_rx,
            TaggedTile {
                tile: from_f32(0.0),
                st: 0,
                t_st: 0,
            },
            to_rx,
            fb_o_rx,
            sel_o_tx,
            ring_contexts,
            fin_o_tx,
        ));

        let (ma_1_tx, ma_1_rx) = pb.bounded(cap);
        let (ma_2_tx, ma_2_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true],
            sel_m_rx,
            vec![ma_1_tx, ma_2_tx],
        ));
        let (mb_1_tx, mb_1_rx) = pb.bounded(cap);
        let (mb_2_tx, mb_2_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true],
            mj_rx,
            vec![mb_1_tx, mb_2_tx],
        ));

        let (m_tx, m_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            max_fn,
            None,
            Some(1),
            ma_1_rx,
            mb_1_rx,
            m_tx,
        ));
        let (m_sub_a_tx, m_sub_a_rx) = pb.bounded(cap);
        let (m_sub_b_tx, m_sub_b_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true, true],
            m_rx,
            vec![fb_m_tx, m_sub_a_tx, m_sub_b_tx],
        ));

        let (dma_tx, dma_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            sub_fn,
            None,
            Some(1),
            ma_2_rx,
            m_sub_a_rx,
            dma_tx,
        ));
        let (wa_tx, wa_rx) = pb.bounded(cap);
        pb.add_child(UnaryMap::new(exp_fn, dma_rx, wa_tx));
        let (wa_l_tx, wa_l_rx) = pb.bounded(cap);
        let (wa_o_tx, wa_o_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true],
            wa_rx,
            vec![wa_l_tx, wa_o_tx],
        ));

        let (dmb_tx, dmb_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            sub_fn,
            None,
            Some(1),
            mb_2_rx,
            m_sub_b_rx,
            dmb_tx,
        ));
        let (wb_tx, wb_rx) = pb.bounded(cap);
        pb.add_child(UnaryMap::new(exp_fn, dmb_rx, wb_tx));
        let (wb_l_tx, wb_l_rx) = pb.bounded(cap);
        let (wb_o_tx, wb_o_rx) = pb.bounded(cap);
        pb.add_child(Broadcast::new(
            vec![true, true],
            wb_rx,
            vec![wb_l_tx, wb_o_tx],
        ));

        let (la_s_tx, la_s_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(1),
            sel_l_rx,
            wa_l_rx,
            la_s_tx,
        ));
        let (lb_s_tx, lb_s_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(1),
            lj_rx,
            wb_l_rx,
            lb_s_tx,
        ));
        pb.add_child(BinaryMap::new_with_st_from_input(
            add_fn,
            None,
            Some(1),
            la_s_rx,
            lb_s_rx,
            fb_l_tx,
        ));

        let (oa_s_tx, oa_s_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(1),
            sel_o_rx,
            wa_o_rx,
            oa_s_tx,
        ));
        let (ob_s_tx, ob_s_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(
            mul_fn,
            None,
            Some(1),
            oj_rx,
            wb_o_rx,
            ob_s_tx,
        ));
        pb.add_child(BinaryMap::new_with_st_from_input(
            add_fn,
            None,
            Some(1),
            oa_s_rx,
            ob_s_rx,
            fb_o_tx,
        ));

        (fin_m_rx, fin_l_rx, fin_o_rx)
    };

    let (m_mid, l_mid, o_mid) = wire_ring(&mut pb, mj_rx, lj_rx, oj_rx, per_chunk_counts, chunks);

    let (m_fin, l_fin, o_fin) = if chunks == 1 {
        (m_mid, l_mid, o_mid)
    } else {
        wire_ring(&mut pb, m_mid, l_mid, o_mid, vec![chunks; n_inv], 1)
    };

    let m_buf = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(m_fin, m_buf.clone()));

    let (out_tx, out_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        div_fn,
        None,
        Some(0),
        o_fin,
        l_fin,
        out_tx,
    ));
    let out_buf = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(out_rx, out_buf.clone()));

    let sim = pb
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()
                .unwrap(),
        )
        .unwrap()
        .run(RunOptions::default());
    let cycles = sim.elapsed_cycles().unwrap_or(0);

    // Verify ZERO t_st was ever set!
    for msg in m_buf.lock().unwrap().iter() {
        if let Message::Tile(tt) = msg {
            assert_eq!(tt.t_st, 0, "t_st-free Reduce emitted non-zero t_st!");
        }
    }
    let outs: Vec<f32> = out_buf
        .lock()
        .unwrap()
        .iter()
        .filter_map(|m| match m {
            Message::Tile(tt) => {
                assert_eq!(tt.t_st, 0, "t_st-free Reduce output had non-zero t_st!");
                Some(to_f32(tt.tile))
            }
            _ => None,
        })
        .collect();
    (outs, cycles)
}

#[test]
fn verify_numerics_and_bench_e2e_cycles() {
    println!("\n=== 3. E2E DAM Numerical Verification & Cycle Comparison (Baseline vs Reduce) ===");
    println!(
        "{:<18} {:>4} {:>10} {:>10} {:>10} {:>12} {:>12}",
        "Workload", "C", "Base_Cyc", "Red_Cyc", "Speedup", "Base_Err", "Red_Err"
    );

    let make_seq = |len: usize, seed: usize| -> (Vec<f32>, Vec<f32>) {
        let s = (0..len)
            .map(|i| (((i * 37 + seed * 13) % 97) as f32 - 48.0) * 0.08)
            .collect();
        let v = (0..len)
            .map(|i| (((i * 23 + seed * 7) % 89) as f32 - 44.0) * 0.05)
            .collect();
        (s, v)
    };

    for &(len, chunks) in &[
        (16, 1),
        (16, 4),
        (32, 1),
        (32, 4),
        (32, 8),
        (64, 1),
        (64, 4),
        (64, 8),
        (64, 16),
        (128, 1),
        (128, 4),
        (128, 8),
        (128, 16),
        (33, 4),
        (63, 8),
    ] {
        let (s, v) = make_seq(len, 1);
        let expected = fp64_reference(&s, &v);
        let (base_val, base_cyc) = run_baseline_flashdecode(&s, &v, chunks);
        let (red_vals, red_cyc) = run_canonical_reduce_flashdecode(&[(&s, &v)], chunks);
        let red_val = red_vals[0];
        let base_err = (base_val - expected).abs();
        let red_err = (red_val - expected).abs();
        assert!(
            base_err < 1e-5,
            "baseline err {base_err} too high at T={len}, C={chunks}"
        );
        assert!(
            red_err < 1e-5,
            "reduce err {red_err} too high at T={len}, C={chunks}"
        );
        let speedup = base_cyc as f64 / red_cyc as f64;
        println!(
            "{:<18} {:>4} {:>10} {:>10} {:>9.2}x {:>12.2e} {:>12.2e}",
            format!("T={len}"),
            chunks,
            base_cyc,
            red_cyc,
            speedup,
            base_err,
            red_err
        );
    }

    // Multi-invocation ragged + extreme negative scores (verifies clean context reset & stability)
    let (s1, v1) = make_seq(1, 2);
    let (s2, v2) = make_seq(17, 3);
    let s3 = vec![-25.0f32; 33];
    let v3: Vec<f32> = (0..33).map(|i| i as f32 * 0.1).collect();
    let invs: Vec<(&[f32], &[f32])> = vec![(&s1, &v1), (&s2, &v2), (&s3, &v3)];
    for chunks in [1, 4, 8] {
        let (outs, cyc) = run_canonical_reduce_flashdecode(&invs, chunks);
        assert_eq!(outs.len(), 3);
        for (i, (s, v)) in invs.iter().enumerate() {
            let exp = fp64_reference(s, v);
            let err = (outs[i] - exp).abs();
            assert!(
                err < 1e-5,
                "multi-inv {i} C={chunks}: got {} expected {} (err={err})",
                outs[i],
                exp
            );
        }
        println!("Multi-invocation (1, 17, 33-neg) C={chunks}: PASS in {cyc} cycles (t_st=0)");
    }
}

#[test]
fn steady_state_stops_at_the_first_saturating_factor() {
    let cfg = ChunkingModelConfig::default();
    let choose = |n, t_ff| choose_chunk_factor(&[1], Some(n), Some(t_ff), Some(true), &cfg);

    // L=21. Both 32 and 64 hide the loop on a long stream. The old
    // sum of stage latencies preferred C=16 at N=1024.
    for n in [1024, 4096] {
        let (c, _, report) = choose(n, 1);
        assert_eq!(c, 32);
        assert_eq!(report.estimated_ii, Some(1.0));
    }
    // With a slower producer there is no benefit from C > 8.
    let (c, _, report) = choose(1024, 3);
    assert_eq!(c, 8);
    assert_eq!(report.estimated_ii, Some(3.0));
    // At N=256 the serial merge would limit C=32 to II=2.625.
    let (c, _, report) = choose(256, 1);
    assert_eq!(c, 16);
    assert_eq!(report.estimated_ii, Some(21.0 / 16.0));
    // Search all divisors, including non-powers of two.
    assert_eq!(choose(21 * 64, 1).0, 21);
    assert_eq!(choose(4096, 21).0, 1);
    assert_eq!(choose(0, 1).2.estimated_ii, None);
}

#[test]
fn choose_only_equal_length_contexts() {
    let cfg = ChunkingModelConfig::default();
    // Coupled states use buffered feedback in the production pass.
    let choose = |n| choose_chunk_factor(&[1, 1, 4], n, Some(4), Some(true), &cfg);
    // The epilogue is a serial feedback loop. With 32 inputs the model
    // ties C=4 and C=8, so the smaller context count wins.
    for buffered in [false, true] {
        let (c, _, _) = choose_chunk_factor(&[1], Some(32), None, Some(buffered), &cfg);
        assert_eq!(c, 4);
    }
    assert_eq!(choose(Some(128)).0, 8);
    assert_eq!(choose(Some(127)).0, 1);
    // Dynamic/ragged count (None) now selects C > 1 via zero-padding ragged Select.
    let (c, _, decision) = choose(None);
    assert!(c >= 4 && c <= 16, "unexpected dynamic C*={c}");
    assert!(decision.estimated_ii.is_some());
}

// ============================================================================
// 3. General Reductions Suite: LogSumExp, Sum+SumSq, Max/Min, Chunked Add,
//    and Non-Commutative Affine Composition
// ============================================================================

fn logsumexp_body() -> IterationBody {
    let mut p = IterationBody {
        states: (0..2).map(|_| ChannelID::new()).collect(),
        elements: (0..2).map(|_| ChannelID::new()).collect(),
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: true,
    };
    let ma = p.states[0];
    let la = p.states[1];
    let mb = p.elements[0];
    let lb = p.elements[1];
    let m = append_map(&mut p, Operation::Max(var(0), var(1)), vec![ma, mb]);
    let dma = append_map(&mut p, Operation::Sub(var(0), var(1)), vec![ma, m]);
    let dmb = append_map(&mut p, Operation::Sub(var(0), var(1)), vec![mb, m]);
    let wa = append_map(&mut p, Operation::Exp(var(0)), vec![dma]);
    let wb = append_map(&mut p, Operation::Exp(var(0)), vec![dmb]);
    let la_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![la, wa]);
    let lb_s = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![lb, wb]);
    let l = append_map(&mut p, Operation::Add(var(0), var(1)), vec![la_s, lb_s]);
    p.outputs = vec![m, l];
    p
}

fn sum_sumsq_body() -> IterationBody {
    let mut p = IterationBody {
        states: (0..2).map(|_| ChannelID::new()).collect(),
        elements: (0..2).map(|_| ChannelID::new()).collect(),
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: true,
    };
    let s1a = p.states[0];
    let s2a = p.states[1];
    let s1b = p.elements[0];
    let s2b = p.elements[1];
    let s1 = append_map(&mut p, Operation::Add(var(0), var(1)), vec![s1a, s1b]);
    let s2 = append_map(&mut p, Operation::Add(var(0), var(1)), vec![s2a, s2b]);
    p.outputs = vec![s1, s2];
    p
}

fn unary_binary_combine(op: fn(BaseOp, BaseOp) -> Operation) -> IterationBody {
    let mut p = IterationBody {
        states: (0..1).map(|_| ChannelID::new()).collect(),
        elements: (0..1).map(|_| ChannelID::new()).collect(),
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: true,
    };
    let a = p.states[0];
    let b = p.elements[0];
    let out = append_map(&mut p, op(var(0), var(1)), vec![a, b]);
    p.outputs = vec![out];
    p
}

#[test]
fn automatic_accum_keeps_an_explicit_interleaving_override() {
    for (body, seed) in [
        (unary_binary_combine(Operation::Add), 0.0),
        (unary_binary_combine(Operation::Max), SOFTMAX_MAX_NEUTRAL),
    ] {
        for (request, expected) in [(ReduceChunking::Auto, 1), (ReduceChunking::Static(4), 4)] {
            let ctr = ChannelID::new();
            let literal = nodes::Literal::new_with_count(
                IrTile::from_scalar(Scalar::U32(32)),
                ctr,
                [SymTileDim::Static(1), SymTileDim::Static(1)],
                1,
            );
            let mut r = nodes::Reduce::new_temporal(
                vec![ChannelID::new()],
                vec![ChannelID::new()],
                Some(ctr),
                body.clone(),
                vec![Scalar::FP32(seed)],
                vec![Some([SymTileDim::Static(16), SymTileDim::Static(16)])],
                1,
            );
            r.seq_tiles_hint = Some(32);
            r.chunking = request;
            let (graph, report) = lower_reduces(vec![Box::new(literal), Box::new(r)], 16);
            assert_eq!(report.decisions[0].chosen_chunks, expected);
            assert_eq!(graph.iter().any(|n| n.as_any().is::<nodes::Accum>()), expected == 1);
            assert_eq!(
                graph.iter().filter(|n| n.as_any().is::<nodes::Select>()).count(),
                if expected == 1 { 0 } else { 2 },
            );
        }
    }
}

fn affine_non_commutative_program() -> IterationBody {
    // (a, b) ⊕ (c, d) = (c * a, c * b + d) — associative, NOT commutative!
    let mut p = IterationBody {
        states: (0..2).map(|_| ChannelID::new()).collect(),
        elements: (0..2).map(|_| ChannelID::new()).collect(),
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: false,
    };
    let a = p.states[0];
    let b = p.states[1];
    let c = p.elements[0];
    let d = p.elements[1];
    let ca = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![c, a]);
    let cb = append_map(&mut p, Operation::Mul(var(0), var(1)), vec![c, b]);
    let cbd = append_map(&mut p, Operation::Add(var(0), var(1)), vec![cb, d]);
    p.outputs = vec![ca, cbd];
    p
}

fn min_fn(a: DfTile, b: DfTile) -> DfTile {
    from_f32(to_f32(a).min(to_f32(b)))
}

/// Helper: run a 1-field chunked `Select.emit_final` reduction in DAM (t_st == 0).
fn run_1field_reduce_dam(
    vals: &[f32],
    neutral: f32,
    op: fn(DfTile, DfTile) -> DfTile,
    chunks: usize,
) -> (f32, u64) {
    let per_chunk = (vals.len() + chunks - 1) / chunks;
    let padded = per_chunk * chunks;
    let mut msgs = Vec::with_capacity(padded);
    for i in 0..padded {
        msgs.push(tile_f32(if i < vals.len() { vals[i] } else { neutral }));
    }
    let mut pb = ProgramBuilder::default();
    let cap = (chunks * 4).max(16);
    let (in_tx, in_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || data_then_end(msgs.clone()),
        in_tx,
    ));

    let wire = |pb: &mut ProgramBuilder,
                rx: Receiver<Message>,
                ctrs: Vec<usize>,
                ctxs: usize|
     -> Receiver<Message> {
        let n = ctrs.len();
        let (t_tx, t_rx) = pb.bounded(cap);
        pb.add_child(GeneratorContext::new(move || triggers_then_end(n), t_tx));
        let (c_tx, c_rx) = pb.bounded(cap);
        pb.add_child(GeneratorContext::new(
            move || ctr_max_stream(ctrs.clone()),
            c_tx,
        ));
        let (fb_tx, fb_rx) = pb.bounded(cap);
        let (sel_tx, sel_rx) = pb.bounded(cap);
        let (fin_tx, fin_rx) = pb.bounded(cap);
        pb.add_child(Select::new_with_contexts_and_final(
            c_rx,
            TaggedTile {
                tile: from_f32(neutral),
                st: 0,
                t_st: 0,
            },
            t_rx,
            fb_rx,
            sel_tx,
            ctxs,
            fin_tx,
        ));
        pb.add_child(BinaryMap::new_with_st_from_input(
            op,
            None,
            Some(1),
            sel_rx,
            rx,
            fb_tx,
        ));
        fin_rx
    };

    let mid = wire(&mut pb, in_rx, vec![per_chunk; chunks], chunks);
    let fin = if chunks == 1 {
        mid
    } else {
        wire(&mut pb, mid, vec![chunks], 1)
    };
    let buf = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(fin, buf.clone()));
    let sim = pb
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()
                .unwrap(),
        )
        .unwrap()
        .run(RunOptions::default());
    let cyc = sim.elapsed_cycles().unwrap_or(0);
    let msgs = buf.lock().unwrap();
    let val = match msgs[0] {
        Message::Tile(tt) => {
            assert_eq!(tt.t_st, 0, "1-field Reduce emitted non-zero t_st!");
            to_f32(tt.tile)
        }
        _ => panic!("expected Tile"),
    };
    (val, cyc)
}

#[test]
fn verify_diverse_reductions_numerics_and_pmu_scan() {
    println!("\n=== 4. Diverse Reductions Suite (Lowering, PMU_SCAN & DAM Numerics) ===");

    // Helper: lower a Reduce node, verify 0 TakeLast, verify all SCCs fit 4-lane PMU_SCAN & BSV codegen.
    let check_pmu_scan = |name: &str,
                          prog: IterationBody,
                          neutral: Vec<Scalar>,
                          tiles: Vec<[SymTileDim; 2]>,
                          chunking: ReduceChunking,
                          fb: Option<bool>,
                          expect_pmu_groups: usize| {
        let arity = prog.arity();
        let ctr_ch = ChannelID::new();
        let mut ctr_lit = nodes::Literal::new_with_count(
            IrTile::from_scalar(Scalar::U32(64)),
            ctr_ch,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            1,
        );
        ctr_lit.meta.context = Some(0);
        let mut r = nodes::Reduce::new_temporal(
            (0..arity).map(|_| ChannelID::new()).collect(),
            (0..arity).map(|_| ChannelID::new()).collect(),
            Some(ctr_ch),
            prog,
            neutral,
            tiles.into_iter().map(Some).collect(),
            1,
        );
        r.chunking = chunking;
        r.seq_tiles_hint = Some(64);
        r.feedback_buffer = fb;
        r.meta.context = Some(0);
        let (lowered, report) = lower_reduces(vec![Box::new(ctr_lit), Box::new(r)], 16);
        assert!(
            !lowered.iter().any(|n| n.as_any().is::<nodes::TakeLast>()),
            "{name}: unexpected TakeLast"
        );
        let folded = scan_pmu::fold_controls(lowered);
        let sccs = scan_pmu::recurrences(&folded);
        assert_eq!(
            sccs.len(),
            expect_pmu_groups,
            "{name}: expected {expect_pmu_groups} PMU_SCAN SCCs, got {}",
            sccs.len()
        );
        for (i, ids) in sccs.iter().enumerate() {
            assert!(
                port_assignment::scan_layout(&folded, ids, &[]).is_some(),
                "{name}: SCC {i} failed 4-lane PMU_SCAN scan_layout"
            );
        }
        println!(
            "  {:<28} nodes {:>2} -> {:>2}, PMU_SCAN={}/{}, elapsed={:.1} us",
            name,
            report.nodes_before,
            report.nodes_after,
            sccs.len(),
            expect_pmu_groups,
            report.elapsed.as_secs_f64() * 1e6
        );
    };

    let t16 = [SymTileDim::Static(16), SymTileDim::Static(16)];
    let t16x1 = [SymTileDim::Static(16), SymTileDim::Static(1)];

    // 1. 2-field LogSumExp (m, l)
    check_pmu_scan(
        "LogSumExp (2-field, C=8)",
        logsumexp_body(),
        vec![Scalar::FP32(SOFTMAX_MAX_NEUTRAL), Scalar::FP32(0.0)],
        vec![t16x1.clone(), t16x1.clone()],
        ReduceChunking::Static(8),
        Some(true),
        2,
    );

    // 2. 2-field Sum+SumSq (LayerNorm / RMSNorm stats)
    check_pmu_scan(
        "Sum+SumSq (2-field, C=8)",
        sum_sumsq_body(),
        vec![Scalar::FP32(0.0), Scalar::FP32(0.0)],
        vec![t16x1.clone(), t16x1.clone()],
        ReduceChunking::Static(8),
        Some(true),
        2,
    );

    // 3a. 1-field Max single-tile C=1 -> fast-path Accum(Max) (0 PMU_SCAN SCCs)
    check_pmu_scan(
        "Max (1-field, C=1 -> Accum)",
        unary_binary_combine(Operation::Max),
        vec![Scalar::FP32(SOFTMAX_MAX_NEUTRAL)],
        vec![t16.clone()],
        ReduceChunking::Static(1),
        Some(false),
        0,
    );

    // 3b. 1-field Max chunked C=8 -> Select.emit_final + PMU_SCAN
    check_pmu_scan(
        "Max (1-field, C=8)",
        unary_binary_combine(Operation::Max),
        vec![Scalar::FP32(SOFTMAX_MAX_NEUTRAL)],
        vec![t16.clone()],
        ReduceChunking::Static(8),
        Some(true),
        1,
    );

    // 3c. 1-field Min chunked C=8 -> Select.emit_final + PMU_SCAN
    check_pmu_scan(
        "Min (1-field, C=8)",
        unary_binary_combine(Operation::Min),
        vec![Scalar::FP32(3.3895314e38)],
        vec![t16.clone()],
        ReduceChunking::Static(8),
        Some(true),
        1,
    );

    // 4. 1-field Chunked Add (C=8) -> Select.emit_final + PMU_SCAN
    check_pmu_scan(
        "Add (1-field, C=8)",
        unary_binary_combine(Operation::Add),
        vec![Scalar::FP32(0.0)],
        vec![t16.clone()],
        ReduceChunking::Static(8),
        Some(true),
        1,
    );

    // 5. Non-commutative 2-field Affine (associative=true, commutative=false):
    //    Auto MUST choose C=1 (reject strided chunking), and C=1 fits 2/2 PMU_SCAN groups!
    check_pmu_scan(
        "Affine non-comm (Auto->C=1)",
        affine_non_commutative_program(),
        vec![Scalar::FP32(1.0), Scalar::FP32(0.0)],
        vec![t16.clone(), t16.clone()],
        ReduceChunking::Auto,
        Some(true),
        2,
    );

    // DAM numerical verification (t_st == 0) for Add, Max, Min, Sum+SumSq, and Affine!
    let data: Vec<f32> = (0..63)
        .map(|i| ((i * 19 + 7) % 53) as f32 * 0.125 - 3.25)
        .collect();
    let sum_ref: f64 = data.iter().map(|&x| f64::from(x)).sum();
    let sumsq_ref: f64 = data.iter().map(|&x| f64::from(x) * f64::from(x)).sum();
    let max_ref: f32 = data.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let min_ref: f32 = data.iter().copied().fold(f32::INFINITY, f32::min);

    for chunks in [1, 4, 8] {
        let (got_sum, cyc_sum) = run_1field_reduce_dam(&data, 0.0, add_fn, chunks);
        let (got_max, cyc_max) = run_1field_reduce_dam(&data, SOFTMAX_MAX_NEUTRAL, max_fn, chunks);
        let (got_min, cyc_min) = run_1field_reduce_dam(&data, 3.3895314e38, min_fn, chunks);
        let sq: Vec<f32> = data.iter().map(|&x| x * x).collect();
        let (got_sq, _) = run_1field_reduce_dam(&sq, 0.0, add_fn, chunks);
        assert!(
            (got_sum as f64 - sum_ref).abs() < 1e-4,
            "Add C={chunks}: {got_sum} vs {sum_ref}"
        );
        assert!(
            (got_sq as f64 - sumsq_ref).abs() < 1e-3,
            "SumSq C={chunks}: {got_sq} vs {sumsq_ref}"
        );
        assert_eq!(got_max, max_ref, "Max C={chunks}");
        assert_eq!(got_min, min_ref, "Min C={chunks}");
        println!(
            "  DAM Numerics (N=63 ragged, C={chunks}): Add={cyc_sum} cyc, Max={cyc_max} cyc, Min={cyc_min} cyc — ALL EXACT (t_st=0)"
        );
    }

    // Non-commutative affine sequential check in DAM (C=1): (a, b) ⊕ (c, d) = (c*a, c*b + d)
    let cs: Vec<f32> = (0..16).map(|i| 0.5 + 0.03 * i as f32).collect();
    let ds: Vec<f32> = (0..16).map(|i| (i as f32 - 7.0) * 0.25).collect();
    let (mut ref_a, mut ref_b) = (1.0f64, 0.0f64);
    for (&c, &d) in cs.iter().zip(&ds) {
        ref_a *= f64::from(c);
        ref_b = ref_b * f64::from(c) + f64::from(d);
    }
    let mut pb = ProgramBuilder::default();
    let cap = 16;
    let c_msgs: Vec<Message> = cs.iter().map(|&x| tile_f32(x)).collect();
    let d_msgs: Vec<Message> = ds.iter().map(|&x| tile_f32(x)).collect();
    let (c_tx, c_rx) = pb.bounded(cap);
    let (d_tx, d_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(
        move || data_then_end(c_msgs.clone()),
        c_tx,
    ));
    pb.add_child(GeneratorContext::new(
        move || data_then_end(d_msgs.clone()),
        d_tx,
    ));
    let (c1_tx, c1_rx) = pb.bounded(cap);
    let (c2_tx, c2_rx) = pb.bounded(cap);
    pb.add_child(Broadcast::new(vec![true, true], c_rx, vec![c1_tx, c2_tx]));
    let (ta_tx, ta_rx) = pb.bounded(cap);
    let (tb_tx, tb_rx) = pb.bounded(cap);
    let (ca_tx, ca_rx) = pb.bounded(cap);
    let (cb_tx, cb_rx) = pb.bounded(cap);
    pb.add_child(GeneratorContext::new(|| triggers_then_end(1), ta_tx));
    pb.add_child(GeneratorContext::new(|| triggers_then_end(1), tb_tx));
    pb.add_child(GeneratorContext::new(|| ctr_max_stream(vec![16]), ca_tx));
    pb.add_child(GeneratorContext::new(|| ctr_max_stream(vec![16]), cb_tx));
    let (fba_tx, fba_rx) = pb.bounded(cap);
    let (sa_tx, sa_rx) = pb.bounded(cap);
    let (fa_tx, fa_rx) = pb.bounded(cap);
    pb.add_child(Select::new_with_contexts_and_final(
        ca_rx,
        TaggedTile {
            tile: from_f32(1.0),
            st: 0,
            t_st: 0,
        },
        ta_rx,
        fba_rx,
        sa_tx,
        1,
        fa_tx,
    ));
    let (fbb_tx, fbb_rx) = pb.bounded(cap);
    let (sb_tx, sb_rx) = pb.bounded(cap);
    let (fb_tx, fb_rx) = pb.bounded(cap);
    pb.add_child(Select::new_with_contexts_and_final(
        cb_rx,
        TaggedTile {
            tile: from_f32(0.0),
            st: 0,
            t_st: 0,
        },
        tb_rx,
        fbb_rx,
        sb_tx,
        1,
        fb_tx,
    ));
    pb.add_child(BinaryMap::new_with_st_from_input(
        mul_fn,
        None,
        Some(1),
        c1_rx,
        sa_rx,
        fba_tx,
    ));
    let (cb_mul_tx, cb_mul_rx) = pb.bounded(cap);
    pb.add_child(BinaryMap::new_with_st_from_input(
        mul_fn,
        None,
        Some(1),
        c2_rx,
        sb_rx,
        cb_mul_tx,
    ));
    pb.add_child(BinaryMap::new_with_st_from_input(
        add_fn,
        None,
        Some(1),
        cb_mul_rx,
        d_rx,
        fbb_tx,
    ));
    let out_a = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let out_b = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(fa_rx, out_a.clone()));
    pb.add_child(Collector::new(fb_rx, out_b.clone()));
    let sim = pb
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()
                .unwrap(),
        )
        .unwrap()
        .run(RunOptions::default());
    let cyc_aff = sim.elapsed_cycles().unwrap_or(0);
    let got_a = match out_a.lock().unwrap()[0] {
        Message::Tile(tt) => {
            assert_eq!(tt.t_st, 0);
            to_f32(tt.tile)
        }
        _ => panic!(),
    };
    let got_b = match out_b.lock().unwrap()[0] {
        Message::Tile(tt) => {
            assert_eq!(tt.t_st, 0);
            to_f32(tt.tile)
        }
        _ => panic!(),
    };
    assert!(
        (got_a as f64 - ref_a).abs() < 1e-5,
        "Affine a: {got_a} vs {ref_a}"
    );
    assert!(
        (got_b as f64 - ref_b).abs() < 1e-4,
        "Affine b: {got_b} vs {ref_b}"
    );
    println!("  DAM Numerics (Affine non-comm N=16, C=1): {cyc_aff} cyc — EXACT (t_st=0)");
}

#[test]
fn four_field_reduce_reuses_each_field_in_the_serial_merge() {
    let channels = || (0..4).map(|_| ChannelID::new()).collect::<Vec<_>>();
    let mut body = IterationBody {
        states: channels(),
        elements: channels(),
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: true,
    };
    for (i, op) in [Operation::Add, Operation::Max, Operation::Max, Operation::Add]
        .into_iter().enumerate()
    {
        let inputs = vec![body.states[i], body.elements[i]];
        let out = append_map(&mut body, op(var(0), var(1)), inputs);
        body.outputs.push(out);
    }
    let ctr = ChannelID::new();
    let count = nodes::Literal::new_with_count(
        IrTile::from_scalar(Scalar::U32(32)), ctr, [SymTileDim::Static(1), SymTileDim::Static(1)], 1,
    );
    let mut r = nodes::Reduce::new_temporal(
        channels(), channels(), Some(ctr), body,
        [0.0, f32::MIN, f32::MIN, 0.0].map(Scalar::FP32).to_vec(),
        vec![Some([SymTileDim::Static(16), SymTileDim::Static(16)]); 4], 1,
    );
    r.seq_tiles_hint = Some(32);
    r.chunking = ReduceChunking::Static(4);
    let (graph, _) = lower_reduces(vec![Box::new(count), Box::new(r)], 16);
    let mut widths = graph.iter().filter_map(|n| n.as_any().downcast_ref::<nodes::Select>())
        .map(|s| {
            assert!(s.emit_final);
            s.num_contexts
        }).collect::<Vec<_>>();
    widths.sort_unstable();
    assert_eq!(widths, [1, 1, 1, 1, 4, 4, 4, 4]);
    assert!(!graph.iter().any(|n| n.as_any().is::<nodes::TakeLast>()));
}

#[test]
fn separate_fold_and_combine_costs_choose_the_smallest_steady_factor() {
    // At N=1024, a slow independent epilogue makes C=16 preferable to 32.
    let mut cfg = ChunkingModelConfig {
        fold_extra_cycles: 8,
        combine_cycles: Some(64),
        ..Default::default()
    };
    let choose = |cfg: &ChunkingModelConfig| choose_chunk_factor(&[1], Some(1024), Some(1), Some(true), cfg);
    let (c, _, report) = choose(&cfg);
    assert_eq!(c, 16);
    assert_eq!(report.fold_cycles, 29);
    assert_eq!(report.combine_cycles, 64);
    assert_eq!(report.estimated_ii, Some(29.0 / 16.0));
    cfg.combine_cycles = Some(12);
    let (c, _, report) = choose(&cfg);
    assert_eq!(c, 32);
    assert_eq!(report.estimated_ii, Some(1.0));
}

#[test]
fn one_element_two_states_fold_is_distinct_from_merge() {
    // One x stream updates (sum, sum of squares). The merge only adds.
    let mut fold = IterationBody {
        states: vec![ChannelID::new(), ChannelID::new()],
        elements: vec![ChannelID::new()],
        maps: vec![],
        outputs: vec![],
        associative: true,
        commutative: true,
    };
    let x = fold.elements[0];
    let square = append_map(&mut fold, Operation::Mul(var(0), var(1)), vec![x, x]);
    for (i, operand) in [x, square].into_iter().enumerate() {
        let state = fold.states[i];
        let next = append_map(&mut fold, Operation::Add(var(0), var(1)), vec![state, operand]);
        fold.outputs.push(next);
    }
    let ctrl = ChannelID::new();
    let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
    let mut r = nodes::Reduce::new_temporal(
        vec![ChannelID::new()], vec![ChannelID::new(), ChannelID::new()],
        Some(ctrl), fold, vec![Scalar::FP32(0.0); 2], vec![Some(tile.clone()); 2], 1,
    );
    r.input_tile_sizes = vec![tile];
    r.combine = Some(sum_sumsq_body());
    r.seq_tiles_hint = Some(1024);
    let count = nodes::Literal::new_with_count(
        IrTile::from_scalar(Scalar::U32(1024)), ctrl,
        [SymTileDim::Static(1), SymTileDim::Static(1)], 1,
    );
    let (graph, report) = lower_reduces(vec![Box::new(count), Box::new(r)], 16);
    assert_eq!(report.decisions[0].chosen_chunks, 32);
    let maps: Vec<_> = graph.iter().filter_map(|n| n.as_any().downcast_ref::<nodes::Map>()).collect();
    assert_eq!(maps.len(), 5);
    assert_eq!(maps.iter().filter(|m| matches!(m.func.operations[0].0, Operation::Mul(..))).count(), 1);
}

#[test]
fn ragged_dynamic_flashdecode_reduce_matches_fp64_without_padding() {
    // Back-to-back ragged decode invocations with ZERO input padding:
    // N = (1, 17, 33, 4, 2) covers N < C, N % C != 0, and N == C across
    // C = 4, 8, 16, 32 (including C = 32 where 4 of 5 invocations have N < C!).
    let lengths = [1usize, 17, 33, 4, 2];
    let inv_data: Vec<(Vec<f32>, Vec<f32>)> = lengths
        .iter()
        .enumerate()
        .map(|(k, &n)| {
            let scores: Vec<f32> = (0..n)
                .map(|i| ((i as f32 * 0.37 + k as f32 * 1.1).sin() * 2.5) - 0.5)
                .collect();
            let values: Vec<f32> = (0..n)
                .map(|i| ((i as f32 * 0.23 + k as f32 * 0.7).cos() * 1.5) + 0.25)
                .collect();
            (scores, values)
        })
        .collect();
    let refs: Vec<f64> = inv_data
        .iter()
        .map(|(s, v)| {
            let max_s = s.iter().map(|&x| x as f64).fold(f64::NEG_INFINITY, f64::max);
            let mut sum_w = 0.0f64;
            let mut sum_wv = 0.0f64;
            for (&si, &vi) in s.iter().zip(v.iter()) {
                let w = ((si as f64) - max_s).exp();
                sum_w += w;
                sum_wv += w * (vi as f64);
            }
            sum_wv / sum_w
        })
        .collect();

    for chunks in [4usize, 8, 16, 32] {
        let mut m_msgs = Vec::new();
        let mut l_msgs = Vec::new();
        let mut o_msgs = Vec::new();
        // Zero padding and ZERO ctr_max stream: emit ONLY the exact N_k real
        // elements per sequence, with `st = 1` on the last element of each sequence!
        for (scores, values) in &inv_data {
            let n = scores.len();
            for (idx, (&s, &v)) in scores.iter().zip(values.iter()).enumerate() {
                let st = if idx + 1 == n { 1 } else { 0 };
                m_msgs.push(Message::Tile(TaggedTile { tile: from_f32(s), st, t_st: 0 }));
                l_msgs.push(Message::Tile(TaggedTile { tile: from_f32(1.0), st, t_st: 0 }));
                o_msgs.push(Message::Tile(TaggedTile { tile: from_f32(v), st, t_st: 0 }));
            }
        }
        let n_inv = lengths.len();
        let mut pb = ProgramBuilder::default();
        let cap = (chunks * 4).max(32);

        let (mj_tx, mj_rx) = pb.bounded(cap);
        let (lj_tx, lj_rx) = pb.bounded(cap);
        let (oj_tx, oj_rx) = pb.bounded(cap);
        pb.add_child(GeneratorContext::new(move || data_then_end(m_msgs.clone()), mj_tx));
        pb.add_child(GeneratorContext::new(move || data_then_end(l_msgs.clone()), lj_tx));
        pb.add_child(GeneratorContext::new(move || data_then_end(o_msgs.clone()), oj_tx));

        let wire_ring = |pb: &mut ProgramBuilder,
                         mj_rx: Receiver<Message>,
                         lj_rx: Receiver<Message>,
                         oj_rx: Receiver<Message>,
                         ctrs: Option<Vec<usize>>,
                         ring_contexts: usize,
                         stop_rank: usize|
         -> (Receiver<Message>, Receiver<Message>, Receiver<Message>) {
            let (fb_m_tx, fb_m_rx) = pb.bounded(cap);
            let (sel_m_tx, sel_m_rx) = pb.bounded(cap);
            let (fin_m_tx, fin_m_rx) = pb.bounded(cap);
            let (fb_l_tx, fb_l_rx) = pb.bounded(cap);
            let (sel_l_tx, sel_l_rx) = pb.bounded(cap);
            let (fin_l_tx, fin_l_rx) = pb.bounded(cap);
            let (fb_o_tx, fb_o_rx) = pb.bounded(cap);
            let (sel_o_tx, sel_o_rx) = pb.bounded(cap);
            let (fin_o_tx, fin_o_rx) = pb.bounded(cap);

            let (mj_use, lj_use, oj_use) = if stop_rank > 0 {
                // Local Broadcast tap of the already-entering operands — ZERO ctr_max!
                let (m_ref_tx, m_ref_rx) = pb.bounded(cap);
                let (m_dat_tx, m_dat_rx) = pb.bounded(cap);
                pb.add_child(Broadcast::new(vec![true, true], mj_rx, vec![m_ref_tx, m_dat_tx]));
                let (l_ref_tx, l_ref_rx) = pb.bounded(cap);
                let (l_dat_tx, l_dat_rx) = pb.bounded(cap);
                pb.add_child(Broadcast::new(vec![true, true], lj_rx, vec![l_ref_tx, l_dat_tx]));
                let (o_ref_tx, o_ref_rx) = pb.bounded(cap);
                let (o_dat_tx, o_dat_rx) = pb.bounded(cap);
                pb.add_child(Broadcast::new(vec![true, true], oj_rx, vec![o_ref_tx, o_dat_tx]));
                pb.add_child(Select::new_with_contexts_and_final_stop_ref(
                    m_ref_rx,
                    TaggedTile { tile: from_f32(SOFTMAX_MAX_NEUTRAL), st: 0, t_st: 0 },
                    fb_m_rx, sel_m_tx, ring_contexts, fin_m_tx, stop_rank,
                ));
                pb.add_child(Select::new_with_contexts_and_final_stop_ref(
                    l_ref_rx,
                    TaggedTile { tile: from_f32(0.0), st: 0, t_st: 0 },
                    fb_l_rx, sel_l_tx, ring_contexts, fin_l_tx, stop_rank,
                ));
                pb.add_child(Select::new_with_contexts_and_final_stop_ref(
                    o_ref_rx,
                    TaggedTile { tile: from_f32(0.0), st: 0, t_st: 0 },
                    fb_o_rx, sel_o_tx, ring_contexts, fin_o_tx, stop_rank,
                ));
                (m_dat_rx, l_dat_rx, o_dat_rx)
            } else {
                let ctrs = ctrs.expect("static epilogue uses static C");
                let total_trigs = ctrs.len();
                let (cm_tx, cm_rx) = pb.bounded(cap);
                let (cl_tx, cl_rx) = pb.bounded(cap);
                let (co_tx, co_rx) = pb.bounded(cap);
                let c1 = ctrs.clone();
                let c2 = ctrs.clone();
                let c3 = ctrs.clone();
                pb.add_child(GeneratorContext::new(move || ctr_max_stream(c1.clone()), cm_tx));
                pb.add_child(GeneratorContext::new(move || ctr_max_stream(c2.clone()), cl_tx));
                pb.add_child(GeneratorContext::new(move || ctr_max_stream(c3.clone()), co_tx));
                let (tm_tx, tm_rx) = pb.bounded(cap);
                let (tl_tx, tl_rx) = pb.bounded(cap);
                let (to_tx, to_rx) = pb.bounded(cap);
                pb.add_child(GeneratorContext::new(move || triggers_then_end(total_trigs), tm_tx));
                pb.add_child(GeneratorContext::new(move || triggers_then_end(total_trigs), tl_tx));
                pb.add_child(GeneratorContext::new(move || triggers_then_end(total_trigs), to_tx));
                pb.add_child(Select::new_with_contexts_and_final(
                    cm_rx,
                    TaggedTile { tile: from_f32(SOFTMAX_MAX_NEUTRAL), st: 0, t_st: 0 },
                    tm_rx, fb_m_rx, sel_m_tx, ring_contexts, fin_m_tx,
                ));
                pb.add_child(Select::new_with_contexts_and_final(
                    cl_rx,
                    TaggedTile { tile: from_f32(0.0), st: 0, t_st: 0 },
                    tl_rx, fb_l_rx, sel_l_tx, ring_contexts, fin_l_tx,
                ));
                pb.add_child(Select::new_with_contexts_and_final(
                    co_rx,
                    TaggedTile { tile: from_f32(0.0), st: 0, t_st: 0 },
                    to_rx, fb_o_rx, sel_o_tx, ring_contexts, fin_o_tx,
                ));
                (mj_rx, lj_rx, oj_rx)
            };

            let (ma1_tx, ma1_rx) = pb.bounded(cap);
            let (ma2_tx, ma2_rx) = pb.bounded(cap);
            pb.add_child(Broadcast::new(vec![true, true], sel_m_rx, vec![ma1_tx, ma2_tx]));
            let (mb1_tx, mb1_rx) = pb.bounded(cap);
            let (mb2_tx, mb2_rx) = pb.bounded(cap);
            pb.add_child(Broadcast::new(vec![true, true], mj_use, vec![mb1_tx, mb2_tx]));
            let (m_new_tx, m_new_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), ma1_rx, mb1_rx, m_new_tx));
            let (mn1_tx, mn1_rx) = pb.bounded(cap);
            let (mn2_tx, mn2_rx) = pb.bounded(cap);
            pb.add_child(Broadcast::new(vec![true, true, true], m_new_rx, vec![fb_m_tx, mn1_tx, mn2_tx]));

            let (da_tx, da_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), ma2_rx, mn1_rx, da_tx));
            let (wa_tx, wa_rx) = pb.bounded(cap);
            pb.add_child(UnaryMap::new(exp_fn, da_rx, wa_tx));
            let (wal_tx, wal_rx) = pb.bounded(cap);
            let (wao_tx, wao_rx) = pb.bounded(cap);
            pb.add_child(Broadcast::new(vec![true, true], wa_rx, vec![wal_tx, wao_tx]));

            let (db_tx, db_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), mb2_rx, mn2_rx, db_tx));
            let (wb_tx, wb_rx) = pb.bounded(cap);
            pb.add_child(UnaryMap::new(exp_fn, db_rx, wb_tx));
            let (wbl_tx, wbl_rx) = pb.bounded(cap);
            let (wbo_tx, wbo_rx) = pb.bounded(cap);
            pb.add_child(Broadcast::new(vec![true, true], wb_rx, vec![wbl_tx, wbo_tx]));

            let (las_tx, las_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), sel_l_rx, wal_rx, las_tx));
            let (lbs_tx, lbs_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), lj_use, wbl_rx, lbs_tx));
            pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(1), las_rx, lbs_rx, fb_l_tx));

            let (oas_tx, oas_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), sel_o_rx, wao_rx, oas_tx));
            let (obs_tx, obs_rx) = pb.bounded(cap);
            pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), oj_use, wbo_rx, obs_tx));
            pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(1), oas_rx, obs_rx, fb_o_tx));

            (fin_m_rx, fin_l_rx, fin_o_rx)
        };

        // Stage 1: stop-token-triggered strided-interleaved reduce (ZERO ctr_max, ZERO padding!)
        let (cm_rx, cl_rx, co_rx) = wire_ring(&mut pb, mj_rx, lj_rx, oj_rx, None, chunks, 1);
        // Stage 2: serial monoid epilogue (static C steps per sequence)
        let (fm_rx, fl_rx, fo_rx) = wire_ring(&mut pb, cm_rx, cl_rx, co_rx, Some(vec![chunks; n_inv]), 1, 0);

        let sink_m = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(fm_rx, sink_m));
        let (out_tx, out_rx) = pb.bounded(cap);
        pb.add_child(BinaryMap::new_with_st_from_input(div_fn, None, Some(0), fo_rx, fl_rx, out_tx));
        let out_buf = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(out_rx, out_buf.clone()));

        let sim = pb
            .initialize(InitializationOptionsBuilder::default().run_flavor_inference(false).build().unwrap())
            .unwrap()
            .run(RunOptions::default());
        let cyc = sim.elapsed_cycles().unwrap_or(0);
        let msgs = out_buf.lock().unwrap();
        let vals: Vec<f32> = msgs
            .iter()
            .filter_map(|m| match m {
                Message::Tile(tt) => {
                    assert_eq!(tt.t_st, 0, "ragged Reduce must stay t_st-free!");
                    Some(to_f32(tt.tile))
                }
                _ => None,
            })
            .collect();
        assert_eq!(vals.len(), n_inv, "C={chunks}: expected {n_inv} outputs, got {}", vals.len());
        for (i, (&got, &expected)) in vals.iter().zip(refs.iter()).enumerate() {
            let err = (got as f64 - expected).abs();
            assert!(err < 1e-5, "C={chunks} inv={i} (N={}): got={got} ref={expected} err={err}", lengths[i]);
        }
        println!("  DAM Ragged FlashDecode (N={lengths:?}, C={chunks:2}, zero-padding): {cyc} cyc — EXACT (t_st=0)");
    }
}
