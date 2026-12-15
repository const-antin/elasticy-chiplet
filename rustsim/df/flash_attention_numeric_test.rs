//! Numeric verification of the FlashAttention line-9 cascade (m_i -> l_i,
//! O_i -> attention_output), wired directly from real `hwsim-df` operators
//! with REAL arithmetic closures -- unlike `attach_prepack_df_simulation`
//! (used by every `prepack_df_sim_graph_examples` test), which stubs out
//! real computation (`identity_tile`/`binary_stub_first_tile`) regardless
//! of the actual `Operation`, because its job is modeling timing/dataflow
//! for the compiler's own tests, not functional simulation. The operators
//! themselves (`Select`, `BinaryMap`, `UnaryMap`, `Broadcast`, `TakeLast`)
//! are fully capable of real computation -- it's specifically that one
//! dispatch layer that chooses not to. Every one of them is used here with
//! a real `f32`-decoding closure instead.
//!
//! `Tile.data` is an opaque `u128` at the `hwsim-df` level (unlike real
//! BSV's 16-lane bf16 packing) -- this test just reinterprets the low 32
//! bits as an `f32`'s bit pattern, which is a private convention of this
//! test alone, not a general `hwsim-df` capability.
//!
//! ## Why there's no `Filter` here, unlike the IR-level cascade tests
//! `nodes::Scan`'s lowering (`visit_scan`) unconditionally reduces both its
//! `prior`/`next` output taps by one element via `Filter` (dropping
//! `ctr=0`) -- necessary for `Scan`'s ORIGINAL single-canonical-output use
//! case (exclusive/inclusive prefix scan), where only one of prior/next is
//! ever consumed. This cascade instead consumes BOTH prior AND next
//! simultaneously, and hand-tracing the actual index correspondence shows
//! they're already correctly aligned by POSITION with no reduction needed:
//! `select_out[j] = m^(j-1)`, `loop_value[j] = m^(j)` for `j = 0..tc-1`,
//! matching `s[j]` directly. See
//! `flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer`
//! below for an EMPIRICAL confirmation (not just hand-derivation) that
//! applying `Scan`'s baked-in `Filter` step to both taps -- as the IR-level
//! cascade tests do, inheriting it from `visit_scan` -- shifts prior and
//! next out of sync with each other and produces a numerically WRONG
//! answer. **This means `nodes::Scan`'s own compiled lowering likely
//! computes the wrong numbers for this dual-tap cascade pattern** -- a
//! real, previously undetected bug, since every earlier test of it only
//! checked structure (no panics, right node counts), never actual values.
//! Filed as follow-up work, not fixed here (this file's purpose is
//! verifying the CASCADE PATTERN itself, hand-wired without `Scan`'s
//! baked-in `Filter` step).
#![cfg(test)]

use dam::{
    channel::{Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    utility_contexts::GeneratorContext,
};

use crate::compiler::df::{
    data::{Message, TaggedTile, Tile},
    operators::{
        BinaryMap, Broadcast, Counter2D, RepeatStatic, Select, TakeLast, UnaryMap,
    },
};

fn to_f32(t: Tile) -> f32 {
    f32::from_bits(t.data as u32)
}
fn from_f32(v: f32) -> Tile {
    Tile { data: v.to_bits() as u128 , ..Default::default() }
}
fn tile_f32(v: f32) -> Message {
    Message::Tile(TaggedTile { tile: from_f32(v), st: 0, t_st: 0 })
}

fn max_fn(a: Tile, b: Tile) -> Tile { from_f32(to_f32(a).max(to_f32(b))) }
fn sub_fn(a: Tile, b: Tile) -> Tile { from_f32(to_f32(a) - to_f32(b)) }
fn mul_fn(a: Tile, b: Tile) -> Tile { from_f32(to_f32(a) * to_f32(b)) }
fn add_fn(a: Tile, b: Tile) -> Tile { from_f32(to_f32(a) + to_f32(b)) }
fn div_fn(a: Tile, b: Tile) -> Tile { from_f32(to_f32(a) / to_f32(b)) }
fn exp_fn(a: Tile) -> Tile { from_f32(to_f32(a).exp()) }

fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
    Box::new(data.into_iter().chain(std::iter::once(Message::End)))
}

/// Closes a logical level on the final logical tile of an operand stream,
/// the way a real `AR_Linear` does via `logical_tile_stop`. `t_st` closes
/// logical levels only, so it is constant across the `physical_tiles` physical
/// tiles that make up one logical tile -- hence the whole trailing group is
/// marked, not just the last message. `TakeLast` keys off exactly this, so
/// without it a cascade's final fold value is never recognised as final.
fn close_last_logical(mut msgs: Vec<Message>, physical_tiles: usize) -> Vec<Message> {
    let from = msgs.len().saturating_sub(physical_tiles);
    for m in msgs.iter_mut().skip(from) {
        if let Message::Tile(t) = m {
            t.t_st = 1;
        }
    }
    msgs
}

fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
    Box::new((0..n).map(|_| tile_f32(0.0)).chain(std::iter::once(Message::End)))
}

/// One real tile per invocation (that invocation's trip count) -- real
/// per-invocation metadata, delivered up front alongside `trigger`, not a
/// per-step index stream and not f32-encoded (`Select` reads
/// `.tile.data as usize` directly, same convention `Filter`'s ctr predicate
/// already uses). See `Select`'s module doc (`hwsim-df/operators/select.rs`).
fn ctr_max_stream(counts: Vec<usize>) -> Box<dyn Iterator<Item = Message>> {
    Box::new(
        counts
            .into_iter()
            .map(|c| Message::Tile(TaggedTile { tile: Tile { data: c as u128 , ..Default::default() }, st: 0, t_st: 0 }))
            .chain(std::iter::once(Message::End)),
    )
}

#[context_macro]
struct Collector {
    input: Receiver<Message>,
    collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
}

impl Collector {
    fn new(input: Receiver<Message>, collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>) -> Self {
        let s = Self { input, collected, context_info: ContextInfo::default() };
        s.input.attach_receiver(&s);
        s
    }
}

use dam::structures::ContextInfo;

impl Context for Collector {
    fn init(&mut self) {}
    fn run(&mut self) {
        loop {
            match self.input.dequeue(&self.time) {
                Ok(el) => {
                    self.collected.lock().unwrap().push(el.data);
                    self.time.incr_cycles(1);
                }
                Err(_) => return,
            }
        }
    }
}

/// Real, independently-derived FlashAttention line-9 cascade: m_i (running
/// max) cascades into l_i/O_i (online-softmax denominator/output
/// accumulator), each computed with genuine f32 arithmetic, ending in
/// `attention_output = O_final / l_final`.
///
/// Reference computed a SEPARATE way (direct closed-form softmax, not the
/// incremental rescale recurrence) so this isn't just checking the formula
/// against itself: for `s = [1, 3, 2]`, `v = [2, 1, 0.5]`,
/// `max(s) = 3`; weights `[exp(1-3), exp(3-3), exp(2-3)] = [0.1353, 1.0, 0.3679]`;
/// `l_ref = sum(weights) = 1.5032`; `O_ref = sum(weights[j] * v[j]) = 1.45465`;
/// `attention_output_ref = O_ref / l_ref = 0.96774`.
#[test]
fn flash_attention_line9_cascade_computes_correct_numbers() {
    let s_vals = [1.0f32, 3.0, 2.0];
    let v_vals = [2.0f32, 1.0, 0.5];
    let tc = s_vals.len();

    let mut pb = ProgramBuilder::default();

    // Triggers: single invocation, one per Select.
    let (s_trig, r_trig) = pb.unbounded();
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    let (s_trig_o, r_trig_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(1), s_trig));
    pb.add_child(Broadcast::new(vec![true, true, true], r_trig, vec![s_trig_m, s_trig_l, s_trig_o]));

    // s, v: real data sources.
    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_expterm, r_s_expterm) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(close_last_logical(s_vals.iter().map(|&v| tile_f32(v)).collect(), 1)),
        s_s,
    ));
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_expterm]));

    let (s_v, r_v) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(close_last_logical(v_vals.iter().map(|&v| tile_f32(v)).collect(), 1)),
        s_v,
    ));

    // Scan A: m_j = max(m_{j-1}, s_j).
    let (s_ctr_max_m, r_ctr_max_m) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_m));
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    pb.add_child(Select::new(
        r_ctr_max_m,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig_m,
        r_feedback_m,
        s_output_m,
    ));
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior]));
    // `map_input_m` (Select's own loop-carried state) and `s_to_fold` (the
    // real streamed operand) come from independent sources with
    // independently-numbered `st` -- `st_from_input=1` designates the real
    // operand canonical, mirroring `visit_scan`'s own first-fold convention.
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next]));

    let (s_m_next_rescale, r_m_next_rescale) = pb.unbounded();
    let (s_m_next_expterm, r_m_next_expterm) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_m_next, vec![s_m_next_rescale, s_m_next_expterm]));

    // rescale_j = exp(m_prior_j - m_next_j); exp_term_j = exp(s_j - m_next_j).
    // `m_prior` and `m_next` are two independently-broadcast taps of the
    // SAME Scan A step -- each numbers its own `st` independently (`m_prior`
    // inherits `st=1` from Scan A's `init` at step 0, `m_next` always
    // inherits the real operand's `st` via the fold above) -- `st_from_input
    // =1` designates `m_next`'s `st` canonical for this whole cascade,
    // mirroring the IR-level cascade test's exact convention.
    let (s_rescale_sub, r_rescale_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_m_prior, r_m_next_rescale, s_rescale_sub));
    let (s_rescale, r_rescale) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_rescale_sub, s_rescale));
    let (s_rescale_l, r_rescale_l) = pb.unbounded();
    let (s_rescale_o, r_rescale_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_rescale, vec![s_rescale_l, s_rescale_o]));

    let (s_expterm_sub, r_expterm_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_s_expterm, r_m_next_expterm, s_expterm_sub));
    let (s_expterm, r_expterm) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_expterm_sub, s_expterm));
    let (s_expterm_l, r_expterm_l) = pb.unbounded();
    let (s_expterm_o, r_expterm_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_expterm, vec![s_expterm_l, s_expterm_o]));

    // pv_j = exp_term_j * v_j. `exp_term`'s `st` (traced to `m_next`) is
    // canonical over `v`'s own independent `st` numbering.
    let (s_pv, r_pv) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_expterm_o, r_v, s_pv));

    // Scan B: l_j = l_{j-1} * rescale_j + exp_term_j.
    let (s_ctr_max_l, r_ctr_max_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_l));
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_l, TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 }, r_trig_l, r_feedback_l, s_output_l));
    // Same convention as Scan A's own fold: `st_from_input=1` favors the
    // real operand (`rescale_l`, traced to `m_next`) over Select's own
    // loop-carried state.
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale_l, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm_l, s_loop_value_l));
    let (s_l_for_takelast, r_l_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_for_takelast]));
    let (s_l_final, r_l_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_final, 1));

    // Scan C: O_j = O_{j-1} * rescale_j + pv_j.
    let (s_ctr_max_o, r_ctr_max_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_o));
    let (s_feedback_o, r_feedback_o) = pb.unbounded();
    let (s_output_o, r_output_o) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_o, TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 }, r_trig_o, r_feedback_o, s_output_o));
    let (s_fold_o1, r_fold_o1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_o, r_rescale_o, s_fold_o1));
    let (s_loop_value_o, r_loop_value_o) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_o1, r_pv, s_loop_value_o));
    let (s_o_for_takelast, r_o_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_o, vec![s_feedback_o, s_o_for_takelast]));
    let (s_o_final, r_o_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_o_for_takelast, s_o_final, 1));

    // Final normalization.
    let (s_output, r_output) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(div_fn, None, Some(0), r_o_final, r_l_final, s_output));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_output, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let collected = got.lock().unwrap().clone();
    assert_eq!(collected.len(), 2, "expected [attention_output, End], got {collected:?}");
    let output_val = match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    };
    assert!(matches!(collected[1], Message::End));

    // Independent reference: direct closed-form softmax (not the
    // incremental recurrence being tested).
    let m_ref = s_vals.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
    let weights: Vec<f32> = s_vals.iter().map(|&s| (s - m_ref).exp()).collect();
    let l_ref: f32 = weights.iter().sum();
    let o_ref: f32 = weights.iter().zip(v_vals.iter()).map(|(&w, &v)| w * v).sum();
    let expected = o_ref / l_ref;

    eprintln!("cascade output = {output_val}, independent reference = {expected}");
    assert!(
        (output_val - expected).abs() < 1e-4,
        "cascade output {output_val} does not match independent reference {expected}"
    );
}

/// Empirical confirmation of the claim in this module's doc comment: applies
/// `Scan`'s own baked-in `Filter` step (exclusive predicate, dropping
/// `ctr=0`) to `m_prior`/`m_next`/`s` -- exactly what `visit_scan` does
/// unconditionally for every `nodes::Scan` lowering, including the IR-level
/// cascade tests (`flash_attention_line9_cascaded_scan_lowers_and_attaches`,
/// `_full_cascade_with_output_accumulator`) -- and checks whether `l_final`
/// still matches the correct answer (`1.5032...`, from the same independent
/// reference as the test above) or not.
///
/// Only `l_i` is computed here (not `O_i`/the full cascade) -- sufficient
/// to demonstrate the misalignment; no need to duplicate the entire
/// pipeline just to show the same effect twice.
#[test]
fn flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer() {
    use crate::compiler::df::operators::{scan_tuple_predicate, Filter};

    let s_vals = [1.0f32, 3.0, 2.0];
    let tc = s_vals.len();

    let mut pb = ProgramBuilder::default();

    let (s_trig, r_trig) = pb.unbounded();
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(1), s_trig));
    pb.add_child(Broadcast::new(vec![true, true], r_trig, vec![s_trig_m, s_trig_l]));

    // ctr (0, 1, 2), needed by Filter's predicate -- integer tiles, NOT
    // f32-encoded (Filter reads `ctr.tile.data as usize` directly).
    let (s_ctr, r_ctr) = pb.unbounded();
    let (s_ctr_prior, r_ctr_prior) = pb.unbounded();
    let (s_ctr_next, r_ctr_next) = pb.unbounded();
    let (s_ctr_s, r_ctr_s) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end((0..tc as u128).map(|i| Message::Tile(TaggedTile { tile: Tile { data: i , ..Default::default() }, st: 0, t_st: 0 })).collect()),
        s_ctr,
    ));
    pb.add_child(Broadcast::new(vec![true, true, true], r_ctr, vec![s_ctr_prior, s_ctr_next, s_ctr_s]));

    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_rescale_raw, r_s_rescale_raw) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(close_last_logical(s_vals.iter().map(|&v| tile_f32(v)).collect(), 1)),
        s_s,
    ));
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_rescale_raw]));
    // Same alignment Scan's own IR-level cascade test needed: raw `s` is
    // `tc`-long, `m_prior`/`m_next` are about to become `tc - 1`-long.
    let (s_s_rescale, r_s_rescale) = pb.unbounded();
    pb.add_child(Filter::new(scan_tuple_predicate(false, tc), r_s_rescale_raw, r_ctr_s, s_s_rescale));

    // Scan A: m_j = max(m_{j-1}, s_j) -- identical to the test above.
    let (s_ctr_max_m, r_ctr_max_m) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_m));
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_m, TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 }, r_trig_m, r_feedback_m, s_output_m));
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior_raw, r_m_prior_raw) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior_raw]));
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next_raw, r_m_next_raw) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next_raw]));

    // THE difference from the test above: apply Scan's own baked-in
    // Filter step (exclusive, drop ctr=0) to both prior and next.
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Filter::new(scan_tuple_predicate(false, tc), r_m_prior_raw, r_ctr_prior, s_m_prior));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Filter::new(scan_tuple_predicate(false, tc), r_m_next_raw, r_ctr_next, s_m_next));

    let (s_m_next_rescale, r_m_next_rescale) = pb.unbounded();
    let (s_m_next_expterm, r_m_next_expterm) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_m_next, vec![s_m_next_rescale, s_m_next_expterm]));

    let (s_rescale_sub, r_rescale_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_m_prior, r_m_next_rescale, s_rescale_sub));
    let (s_rescale, r_rescale) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_rescale_sub, s_rescale));

    let (s_expterm_sub, r_expterm_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_s_rescale, r_m_next_expterm, s_expterm_sub));
    let (s_expterm, r_expterm) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_expterm_sub, s_expterm));

    // Scan B: l_j = l_{j-1} * rescale_j + exp_term_j. `rescale`/`expterm`
    // are now `tc - 1`-long (Filter-reduced), so Scan B's own `ctr_max`
    // must match, same as the IR-level cascade test's `tc - 1`.
    let (s_ctr_max_l, r_ctr_max_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc - 1]), s_ctr_max_l));
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_l, TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 }, r_trig_l, r_feedback_l, s_output_l));
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm, s_loop_value_l));
    let (s_l_for_takelast, r_l_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_for_takelast]));
    let (s_l_final, r_l_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_final, 1));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_l_final, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let collected = got.lock().unwrap().clone();
    let l_final = match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    };

    let m_ref = s_vals.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
    let l_correct: f32 = s_vals.iter().map(|&s| (s - m_ref).exp()).sum();

    eprintln!("l_final WITH Scan's own Filter step = {l_final}, correct l_final (no Filter) = {l_correct}");
    assert!(
        (l_final - l_correct).abs() > 1e-3,
        "expected Scan's own Filter-based prior/next reduction to misalign and give a WRONG \
         l_final -- got {l_final}, which unexpectedly matches the correct answer {l_correct}. \
         If this assertion fails, the hypothesized `visit_scan` bug does NOT reproduce here and \
         the doc comment's claim needs re-examining."
    );
}

/// The MULTI-hardware-physical tile cascade oracle (design doc §6's "how to
/// validate it"): the same line-9 cascade as
/// [`flash_attention_line9_cascade_computes_correct_numbers`], but with the
/// carried state spanning multiple physical tiles -- the regime of the
/// chaining bug. Models a `[32,64]` O state at a 16-elem physical tile:
///
/// * `R = 2` row-fold groups (independent softmax row blocks) and
///   `C = 4` column-fold groups, so the O scan carries `S = R*C = 8`
///   physical tiles per step (8 `Select` contexts);
/// * the m and l scans carry `[32,1]`-shaped state -> `R = 2` physical tiles
///   per step (2 contexts each);
/// * `rescale`/`exp_term` are per-`(step, r)` streams that must be
///   repeated `C = 4x` consecutively to zip against the O scan's
///   `(step, r, c)` stream -- the exact `RepeatStatic` broadcast
///   adaptation `Downtiler::adapt_scan_fold_operand` inserts (the
///   "o-scan fold zipped 8 against 32" failure, hand-wired here with the
///   real `RepeatStatic` operator).
///
/// Streams use the downtiler's real post-fold layout: fold axes appended
/// inside the scanned axis, d0(row)-fold outer / d1(col)-fold inner, i.e.
/// per step j: `(r0,c0) (r0,c1) .. (r0,c3) (r1,c0) .. (r1,c3)`.
///
/// Physical tiles are scalar stand-ins (one f32 per physical tile, as everywhere in
/// this file) -- enough to detect any cross-context chaining or repeat
/// misalignment numerically. Reference is the independent closed-form
/// softmax per row group, NOT the incremental recurrence being tested.
#[test]
fn flash_attention_multi_physical_tile_cascade_s8_computes_correct_numbers() {
    const R: usize = 2;
    const C: usize = 4;
    const S: usize = R * C;
    const TC: usize = 3;

    // Per-row-group scores s[r][j]: chosen so the two row groups' running
    // maxima evolve differently (r0 peaks mid-sequence, r1 at the end).
    let s_vals: [[f32; TC]; R] = [[1.0, 3.0, 2.0], [2.0, 0.0, 4.0]];
    // Per-(step, col-group) values v[j][c], all distinct.
    let v_vals: [[f32; C]; TC] = [
        [2.0, 1.0, 0.5, 4.0],
        [1.0, 3.0, 2.0, 0.25],
        [0.5, 2.0, 1.0, 3.0],
    ];

    let mut pb = ProgramBuilder::default();

    // Per-scan triggers and ctr_max: one per (outer invocation x context),
    // exactly what `compute_scan_invocations` produces (outer = 1 here).
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    let (s_trig_o, r_trig_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(R), s_trig_m));
    pb.add_child(GeneratorContext::new(move || triggers_then_end(R), s_trig_l));
    pb.add_child(GeneratorContext::new(move || triggers_then_end(S), s_trig_o));
    let (s_ctr_m, r_ctr_m) = pb.unbounded();
    let (s_ctr_l, r_ctr_l) = pb.unbounded();
    let (s_ctr_o, r_ctr_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![TC; R]), s_ctr_m));
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![TC; R]), s_ctr_l));
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![TC; S]), s_ctr_o));

    // s stream, (step, r) interleaved: s[0][0] s[1][0] s[0][1] s[1][1] ...
    let s_interleaved: Vec<f32> = (0..TC).flat_map(|j| (0..R).map(move |r| s_vals[r][j])).collect();
    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_expterm, r_s_expterm) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(s_interleaved.iter().map(|&v| tile_f32(v)).collect()),
        s_s,
    ));
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_expterm]));

    // v operand stream for pv, already in the O scan's (step, r, c) layout.
    let v_interleaved: Vec<f32> = (0..TC)
        .flat_map(|j| (0..R).flat_map(move |_r| (0..C).map(move |c| v_vals[j][c])))
        .collect();
    let (s_v, r_v) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(v_interleaved.iter().map(|&v| tile_f32(v)).collect()),
        s_v,
    ));

    // Scan A (m, R=2 contexts): m_j^r = max(m_{j-1}^r, s_j^r).
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_m,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig_m,
        r_feedback_m,
        s_output_m,
        R,
    ));
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior]));
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next]));

    let (s_m_next_rescale, r_m_next_rescale) = pb.unbounded();
    let (s_m_next_expterm, r_m_next_expterm) = pb.unbounded();
    let (s_m_next_tap, r_m_next_tap) = pb.unbounded();
    pb.add_child(Broadcast::new(
        vec![true, true, true],
        r_m_next,
        vec![s_m_next_rescale, s_m_next_expterm, s_m_next_tap],
    ));

    // rescale_j^r = exp(m_prior - m_next); exp_term_j^r = exp(s - m_next).
    let (s_rescale_sub, r_rescale_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_m_prior, r_m_next_rescale, s_rescale_sub));
    let (s_rescale, r_rescale) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_rescale_sub, s_rescale));
    let (s_rescale_l, r_rescale_l) = pb.unbounded();
    let (s_rescale_o_raw, r_rescale_o_raw) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_rescale, vec![s_rescale_l, s_rescale_o_raw]));

    let (s_expterm_sub, r_expterm_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_s_expterm, r_m_next_expterm, s_expterm_sub));
    let (s_expterm, r_expterm) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_expterm_sub, s_expterm));
    let (s_expterm_l, r_expterm_l) = pb.unbounded();
    let (s_expterm_pv_raw, r_expterm_pv_raw) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_expterm, vec![s_expterm_l, s_expterm_pv_raw]));

    // THE broadcast adaptation under test: the per-(step, r) streams are
    // repeated C times consecutively to match the O scan's (step, r, c)
    // physical tile layout (col folds innermost => consecutive repetition).
    let (s_rescale_o, r_rescale_o) = pb.unbounded();
    pb.add_child(RepeatStatic::new(C as u16, r_rescale_o_raw, s_rescale_o));
    let (s_expterm_pv, r_expterm_pv) = pb.unbounded();
    pb.add_child(RepeatStatic::new(C as u16, r_expterm_pv_raw, s_expterm_pv));

    // pv_j^{rc} = exp_term_j^r * v_j^c (v side's clean st is canonical --
    // RepeatStatic rewrites its output's st for its own stop-rank
    // bookkeeping, which this scalar-stand-in test doesn't model).
    let (s_pv, r_pv) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_expterm_pv, r_v, s_pv));

    // Scan B (l, R=2 contexts): l_j^r = l_{j-1}^r * rescale_j^r + exp_term_j^r.
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_l,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_l,
        r_feedback_l,
        s_output_l,
        R,
    ));
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale_l, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm_l, s_loop_value_l));
    let (s_l_next, r_l_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_next]));

    // Scan C (O, S=8 contexts): O_j^{rc} = O_{j-1}^{rc} * rescale_j^r + pv_j^{rc}.
    let (s_feedback_o, r_feedback_o) = pb.unbounded();
    let (s_output_o, r_output_o) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_o,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_o,
        r_feedback_o,
        s_output_o,
        S,
    ));
    let (s_fold_o1, r_fold_o1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_output_o, r_rescale_o, s_fold_o1));
    let (s_loop_value_o, r_loop_value_o) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(1), r_fold_o1, r_pv, s_loop_value_o));
    let (s_o_next, r_o_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_o, vec![s_feedback_o, s_o_next]));

    // Collect the full m/l/O "next" streams -- asserting every step of
    // every context, not just the finals, so any mis-interleaving shows up
    // at the earliest step it corrupts.
    let got_m = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let got_l = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let got_o = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_m_next_tap, got_m.clone()));
    pb.add_child(Collector::new(r_l_next, got_l.clone()));
    pb.add_child(Collector::new(r_o_next, got_o.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let unpack = |v: Vec<Message>, want_len: usize, what: &str| -> Vec<f32> {
        assert!(matches!(v.last(), Some(Message::End)), "{what}: expected trailing End, got {v:?}");
        let vals: Vec<f32> = v[..v.len() - 1]
            .iter()
            .map(|m| match m {
                Message::Tile(t) => to_f32(t.tile),
                other => panic!("{what}: expected Tile, got {other:?}"),
            })
            .collect();
        assert_eq!(vals.len(), want_len, "{what}: wrong count: {vals:?}");
        vals
    };
    let m_next = unpack(got_m.lock().unwrap().clone(), TC * R, "m_next");
    let l_next = unpack(got_l.lock().unwrap().clone(), TC * R, "l_next");
    let o_next = unpack(got_o.lock().unwrap().clone(), TC * S, "o_next");

    // Independent reference: per row group, closed-form softmax.
    let m_ref: Vec<f32> = (0..R)
        .map(|r| s_vals[r].iter().cloned().fold(f32::NEG_INFINITY, f32::max))
        .collect();
    let w_ref: Vec<Vec<f32>> = (0..R)
        .map(|r| s_vals[r].iter().map(|&s| (s - m_ref[r]).exp()).collect())
        .collect();

    // m_next[(j, r)] must be r's own inclusive running max at step j.
    for j in 0..TC {
        for r in 0..R {
            let got = m_next[j * R + r];
            let want = s_vals[r][..=j].iter().cloned().fold(f32::NEG_INFINITY, f32::max);
            assert!(
                (got - want).abs() < 1e-5,
                "m_next[step {j}, r{r}] = {got}, want {want}; full: {m_next:?}"
            );
        }
    }

    // Every l step: l_j^r = sum_{k<=j} exp(s_k^r - m_j^r) (the online
    // softmax partial denominator, derived in closed form per step).
    for j in 0..TC {
        for r in 0..R {
            let m_j = s_vals[r][..=j].iter().cloned().fold(f32::NEG_INFINITY, f32::max);
            let want: f32 = s_vals[r][..=j].iter().map(|&s| (s - m_j).exp()).sum();
            let got = l_next[j * R + r];
            assert!(
                (got - want).abs() < 1e-4,
                "l_next[step {j}, r{r}] = {got}, want {want}; full: {l_next:?}"
            );
        }
    }

    // Every O step: O_j^{rc} = sum_{k<=j} exp(s_k^r - m_j^r) * v_k^c.
    for j in 0..TC {
        for r in 0..R {
            let m_j = s_vals[r][..=j].iter().cloned().fold(f32::NEG_INFINITY, f32::max);
            for c in 0..C {
                let want: f32 = (0..=j).map(|k| (s_vals[r][k] - m_j).exp() * v_vals[k][c]).sum();
                let got = o_next[j * S + r * C + c];
                assert!(
                    (got - want).abs() < 1e-4,
                    "o_next[step {j}, r{r}, c{c}] = {got}, want {want}; full: {o_next:?}"
                );
            }
        }
    }

    // Final attention output per (r, c) against the independent
    // closed-form softmax (the actual deliverable of the cascade).
    for r in 0..R {
        let l_final = l_next[(TC - 1) * R + r];
        for c in 0..C {
            let o_final = o_next[(TC - 1) * S + r * C + c];
            let got = o_final / l_final;
            let l_ref: f32 = w_ref[r].iter().sum();
            let o_ref: f32 = w_ref[r].iter().zip(v_vals.iter()).map(|(&w, v)| w * v[c]).sum();
            let want = o_ref / l_ref;
            assert!(
                (got - want).abs() < 1e-4,
                "attention_output[r{r}, c{c}] = {got}, want {want}"
            );
        }
    }
}

/// Does `TakeLast` actually reduce, once there is more than one invocation
/// and the operand's `t_st` is not hand-marked?
///
/// Every cascade oracle above runs a SINGLE invocation and hand-marks its one
/// logical close with `close_last_logical`, so "keep the last tile" and "keep
/// every tile" are indistinguishable. The real decode layer runs 256
/// invocations, and measuring the stream feeding its `TakeLast` on Bluesim
/// showed `t_st >= 1` on **every** tile (20,328 of 20,328, zero with
/// `t_st == 0`). Since `TakeLast` keeps exactly the tiles with
/// `t_st >= rank`, it then passes everything and reduces nothing -- which is
/// what leaves surplus tiles stranded at the `o_proj` matmul and deadlocks
/// the layer.
///
/// This drives `visit_scan`'s real loop topology (Select -> Broadcast ->
/// fold -> Broadcast -> TakeLast) over N invocations and returns how many
/// payload tiles `TakeLast` emits, under either marking.
/// `mark_inner`: the operand closes its own innermost logical level on every
/// tile (what a real `AR_Linear` does -- one physical tile per logical tile).
/// `add_loop_level`: the Scan loop's added logical dim closes on each
/// invocation's final step, per `T_ST.md` rule 2 ("the added level must
/// appear in `t_st`"). `rank`: what `TakeLast` filters on.
fn take_last_payloads(mark_inner: bool, add_loop_level: bool, rank: u8) -> usize {
    const N: usize = 3; // invocations
    const TC: usize = 4; // steps per invocation

    let mut pb = ProgramBuilder::default();

    let (s_trig, r_trig) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(N), s_trig));
    let (s_ctr, r_ctr) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![TC; N]), s_ctr));

    // The real per-step operand. `t_st` either closes on every tile (what
    // the decode layer produces) or only on each invocation's final step
    // (what a per-invocation boundary marker would produce).
    let (s_in, r_in) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || {
            let mut msgs = Vec::new();
            for inv in 0..N {
                for step in 0..TC {
                    let is_last_step = step + 1 == TC;
                    let base: u8 = if mark_inner { 1 } else { 0 };
                    let t_st = if add_loop_level && is_last_step { base + 1 } else { base };
                    msgs.push(Message::Tile(TaggedTile {
                        tile: from_f32((inv * TC + step) as f32),
                        st: 0,
                        t_st,
                    }));
                }
            }
            data_then_end(msgs)
        },
        s_in,
    ));

    // `visit_scan`'s loop: Select -> Broadcast(map_input, prior) -> fold
    // (st_from_input=1) -> Broadcast(feedback, next) -> TakeLast.
    let (s_fb, r_fb) = pb.unbounded();
    let (s_sel, r_sel) = pb.unbounded();
    pb.add_child(Select::new(
        r_ctr,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig,
        r_fb,
        s_sel,
    ));
    let (s_map_in, r_map_in) = pb.unbounded();
    let (s_prior, r_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_sel, vec![s_map_in, s_prior]));
    let (s_next_raw, r_next_raw) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_in, r_in, s_next_raw));
    let (s_next, r_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_next_raw, vec![s_fb, s_next]));
    let (s_final, r_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_next, s_final, rank));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let prior_sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_final, got.clone()));
    // The `prior` tap is unused here but must still be drained.
    pb.add_child(Collector::new(r_prior, prior_sink));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let collected = got.lock().unwrap().clone();
    println!("mark_inner={mark_inner} add_loop_level={add_loop_level} rank={rank} -> {collected:?}");
    collected.iter().filter(|m| matches!(m, Message::Tile(_))).count()
}

/// Baseline: with a per-invocation boundary in `t_st`, `TakeLast` keeps
/// exactly one tile per invocation. This is the behavior the cascade needs.
#[test]
fn take_last_keeps_one_tile_per_invocation_when_boundaries_are_marked() {
    let n = take_last_payloads(false, true, 1);
    assert_eq!(n, 3, "expected one surviving tile per invocation (3), got {n}");
}

/// The decode layer's actual condition: `t_st` closes on every tile, so
/// `TakeLast` cannot distinguish an invocation's final step and passes all
/// N*TC of them. Documents the defect; flip the expectation once the
/// per-invocation boundary is established.
#[test]
fn take_last_passes_everything_when_every_tile_closes_a_level() {
    let n = take_last_payloads(true, false, 1);
    assert_eq!(n, 12, "expected NO reduction (3 invocations x 4 steps = 12), got {n}");
}

/// The proposed fix, validated end to end at IR level: the operand closes its
/// own innermost logical level on every tile (realistic `AR_Linear` output),
/// the Scan loop's added dim closes on each invocation's final step per
/// `T_ST.md` rule 2, and `TakeLast` filters on that added level. `TakeLast`
/// then keeps exactly one tile per invocation without any operator having to
/// invent a level number: the value is the operand's own `t_st + 1`.
#[test]
fn take_last_reduces_per_invocation_when_the_loop_adds_its_logical_level() {
    let n = take_last_payloads(true, true, 2);
    assert_eq!(n, 3, "expected one tile per invocation (3), got {n}");
}

/// The real fix, with nothing hand-marked: the operand carries only its own
/// innermost logical level (`t_st = 1` on every tile, exactly what a real
/// `AR_Linear` emits), and the Scan loop supplies the level it added --
/// `Select` bumps `t_st` on the step where `idx + 1 == ctr_max`, and the fold
/// preserves it by taking `max` of both operands' `t_st`. `TakeLast` then
/// filters on that added level and keeps one tile per invocation.
///
/// This is the case the decode layer actually presents, and the one no
/// existing oracle covered: multi-invocation with non-hand-marked `t_st`.
#[test]
fn scan_loop_supplies_its_own_logical_level_so_take_last_reduces() {
    let n = take_last_payloads(true, false, 2);
    assert_eq!(n, 3, "expected one tile per invocation (3), got {n}");
}

// ===========================================================================
// Padding / causal masking (GH #3)
// ===========================================================================

/// Index streams carry **raw integers** (`Counter`/`Counter2D` emit
/// `Tile { data: i as u128 , ..Default::default() }`), while the data path is f32-bit-encoded. A mask
/// therefore sits exactly on that boundary: it compares raw-int positions and
/// produces an f32 0/1 multiplier for the data path. Same split the `ctr_max`
/// helper above notes -- metadata is not f32-encoded.
fn leq_mask_fn(pos: Tile, limit: Tile) -> Tile {
    from_f32(if pos.data <= limit.data { 1.0 } else { 0.0 })
}

/// `qkt' = qkt*mask + (mask - 1)*BIG`, the composition that pushes a masked
/// score below the running max instead of letting it dominate. Built from
/// ops that already exist in the proto (`mul`, `sub`, `mul_constant`), so no
/// new mask-generator operator is required.
const MASK_BIG: f32 = 1e30;
fn mask_apply_fn(score: Tile, mask: Tile) -> Tile {
    let m = to_f32(mask);
    from_f32(to_f32(score) * m + (m - 1.0) * MASK_BIG)
}

/// A ragged request's last KV tile is only partly real: with `tile_seq_len=32`
/// a 91-token request occupies 3 tiles = 96 slots, so 5 carry garbage. Across
/// the decode workload that is 847*32 - 26,594 = 510 junk slots feeding `exp`
/// and `rowsum`.
///
/// This pins the two properties a padding mask must have, using the real
/// `Counter2D` and `BinaryMap` operators rather than re-deriving the algebra:
///
/// 1. Masked positions contribute **exactly zero** to the denominator.
/// 2. A masked position holding huge garbage does **not** inflate the running
///    max. That is the part that matters: softmax is shift-invariant, so a
///    merely-wrong max is harmless, but an inflated one underflows every real
///    `exp(s-m)` to zero and yields 0/0.
#[test]
fn padding_mask_excludes_garbage_from_both_max_and_denominator() {
    // 4 key slots, 3 real (L=3) and one padding slot holding garbage.
    let scores = [1.0f32, 2.0, 0.5, 8.0e29];
    let limit = 2u128; // keep positions <= L-1 = 2

    let mut pb = ProgramBuilder::default();
    let (s_row, r_row) = pb.unbounded();
    let (s_col, r_col) = pb.unbounded();
    let (s_lim, r_lim) = pb.unbounded();
    let (s_score, r_score) = pb.unbounded();
    let (s_mask, r_mask) = pb.unbounded();
    let (s_masked, r_masked) = pb.unbounded();

    // Counter2D supplies the logical position. rows=1 because decode has
    // query_per_kvhead=1, so `r` is always 0 and the predicate reduces to the
    // 1D padding case; the same operator gives the 2D causal triangle when
    // rows > 1.
    pb.add_child(Counter2D::new(1, scores.len(), s_row, s_col));
    // Drain the unused row stream so the operator can finish.
    let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_row, sink.clone()));

    pb.add_child(GeneratorContext::new(
        move || {
            Box::new(
                (0..4)
                    .map(move |_| Message::Tile(TaggedTile { tile: Tile { data: limit , ..Default::default() }, st: 0, t_st: 0 }))
                    .chain(std::iter::once(Message::End)),
            ) as Box<dyn Iterator<Item = Message>>
        },
        s_lim,
    ));
    pb.add_child(GeneratorContext::new(
        move || data_then_end(scores.iter().map(|v| tile_f32(*v)).collect()),
        s_score,
    ));

    // mask = Leq(col_idx, limit); masked = qkt*mask + (mask-1)*BIG
    pb.add_child(BinaryMap::new_with_st_from_input(leq_mask_fn, None, Some(1), r_col, r_lim, s_mask));
    pb.add_child(BinaryMap::new_with_st_from_input(mask_apply_fn, None, Some(0), r_score, r_mask, s_masked));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_masked, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let vals: Vec<f32> = got
        .lock()
        .unwrap()
        .iter()
        .filter_map(|m| match m {
            Message::Tile(t) => Some(to_f32(t.tile)),
            _ => None,
        })
        .collect();
    assert_eq!(vals.len(), 4, "expected one masked score per slot, got {vals:?}");

    // Real slots pass through untouched.
    for i in 0..3 {
        assert_eq!(vals[i], scores[i], "real slot {i} must be unchanged");
    }
    // The padding slot is driven far below any real score.
    assert!(vals[3] < -1.0e29, "padding slot should be ~-BIG, got {}", vals[3]);

    // Property 2: the max is now a real score, not the garbage.
    let m = vals.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
    assert_eq!(m, 2.0, "running max must come from the real scores");

    // Property 1: the padding slot contributes exactly zero to the denominator.
    let terms: Vec<f32> = vals.iter().map(|v| (v - m).exp()).collect();
    assert_eq!(terms[3], 0.0, "masked slot must contribute 0, got {}", terms[3]);
    let denom: f32 = terms.iter().sum();
    let expected: f32 = scores[..3].iter().map(|s| (s - 2.0f32).exp()).sum();
    assert!(
        (denom - expected).abs() < 1e-6,
        "denominator {denom} should equal the sum over real slots only ({expected})"
    );

    // Without the mask the garbage would dominate and destroy the row: every
    // real term underflows and the result is 0/0.
    let unmasked_m = scores.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
    let unmasked_denom: f32 = scores.iter().map(|s| (s - unmasked_m).exp()).sum();
    assert_eq!(
        scores[..3].iter().map(|s| (s - unmasked_m).exp()).sum::<f32>(),
        0.0,
        "precondition: unmasked garbage underflows every real term"
    );
    assert_eq!(unmasked_denom, 1.0, "unmasked denominator is just the garbage term");
}

/// The 2D case the GH #3 comment asks for: "a node with a 2D counter so we can
/// causal-mask logical tiles". Same `Counter2D` and same `Leq`, but with
/// `rows > 1` the predicate `col <= row` becomes the causal triangle rather
/// than the 1D padding cut.
///
/// This is why the two index streams have to come from **one** node: the
/// predicate is evaluated per position, so `row` and `col` must be aligned
/// element-for-element. Two independent `Counter`s on a shared trigger would
/// not guarantee that.
#[test]
fn causal_mask_from_counter_2d_is_lower_triangular() {
    const N: usize = 3;

    let mut pb = ProgramBuilder::default();
    let (s_row, r_row) = pb.unbounded();
    let (s_col, r_col) = pb.unbounded();
    let (s_mask, r_mask) = pb.unbounded();

    pb.add_child(Counter2D::new(N, N, s_row, s_col));
    // mask[r,c] = 1 iff c <= r. Operand order is (pos, limit) = (col, row).
    pb.add_child(BinaryMap::new_with_st_from_input(leq_mask_fn, None, Some(1), r_col, r_row, s_mask));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_mask, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let vals: Vec<f32> = got
        .lock()
        .unwrap()
        .iter()
        .filter_map(|m| match m {
            Message::Tile(t) => Some(to_f32(t.tile)),
            _ => None,
        })
        .collect();

    assert_eq!(vals.len(), N * N, "one mask value per position, got {vals:?}");

    // Row-major, so index = r*N + c.
    let mut expected = Vec::new();
    for r in 0..N {
        for c in 0..N {
            expected.push(if c <= r { 1.0f32 } else { 0.0 });
        }
    }
    assert_eq!(
        vals, expected,
        "expected a lower-triangular mask (keep c <= r), got {vals:?}"
    );

    // Spell out the property rather than trusting the vector compare: no
    // position may attend to a strictly future key.
    for r in 0..N {
        for c in 0..N {
            let keep = vals[r * N + c] == 1.0;
            assert_eq!(keep, c <= r, "position ({r},{c}) keep={keep}");
        }
    }
}

/// Builds the real FlashAttention line-9 cascade (three `Scan` loops via
/// `Select`, `rescale`/`exp_term`, `pv`, two `TakeLast`, final divide) over the
/// given score/value streams and returns the single normalized output.
///
/// Wiring mirrors `flash_attention_line9_cascade_computes_correct_numbers`
/// exactly, including its `st_from_input` conventions; it exists so masking can
/// be checked *through the recurrence* rather than only on the predicate.
fn run_fa_cascade(s_vals: Vec<f32>, v_vals: Vec<f32>) -> f32 {
    run_fa_cascade_opt_mask(s_vals, v_vals, None)
}

/// As `run_fa_cascade`, but when `mask_limit` is `Some(l)` the scores first pass
/// through the faithful 6-node mask chain (`Counter2D` -> `Leq` -> `Broadcast`
/// -> `Mul`/`SubConstant`/`MulConstant` -> `Add`), keeping positions `<= l`.
/// This is a rehearsal of Stage 3: the mask feeding the real recurrence in one
/// graph, so the stop-token interaction is exercised, not just the arithmetic.
fn run_fa_cascade_opt_mask(s_vals: Vec<f32>, v_vals: Vec<f32>, mask_limit: Option<u128>) -> f32 {
    let tc = s_vals.len();
    assert_eq!(tc, v_vals.len());

    let mut pb = ProgramBuilder::default();

    let (s_trig, r_trig) = pb.unbounded();
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    let (s_trig_o, r_trig_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(1), s_trig));
    pb.add_child(Broadcast::new(vec![true, true, true], r_trig, vec![s_trig_m, s_trig_l, s_trig_o]));

    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_expterm, r_s_expterm) = pb.unbounded();
    let sv = s_vals.clone();
    let n_pos = s_vals.len();
    match mask_limit {
        None => {
            pb.add_child(GeneratorContext::new(
                move || data_then_end(close_last_logical(sv.iter().map(|&v| tile_f32(v)).collect(), 1)),
                s_s,
            ));
        }
        Some(lim) => {
            // Raw scores, then the 6-node chain, then `s_s` as before -- the
            // chain is feed-forward and must be st-transparent, so everything
            // downstream is wired identically to the unmasked case.
            let (s_raw, r_raw) = pb.unbounded();
            let (s_row, r_row) = pb.unbounded();
            let (s_col, r_col) = pb.unbounded();
            let (s_lim, r_lim) = pb.unbounded();
            let (s_mask, r_mask) = pb.unbounded();
            let (s_mask_a, r_mask_a) = pb.unbounded();
            let (s_mask_b, r_mask_b) = pb.unbounded();
            let (s_prod, r_prod) = pb.unbounded();
            let (s_inv, r_inv) = pb.unbounded();
            let (s_pen, r_pen) = pb.unbounded();

            pb.add_child(GeneratorContext::new(
                move || data_then_end(close_last_logical(sv.iter().map(|&v| tile_f32(v)).collect(), 1)),
                s_raw,
            ));
            pb.add_child(Counter2D::new(1, n_pos, s_row, s_col));
            let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
            pb.add_child(Collector::new(r_row, sink));
            pb.add_child(GeneratorContext::new(
                move || {
                    Box::new(
                        (0..n_pos)
                            .map(move |_| Message::Tile(TaggedTile { tile: Tile { data: lim , ..Default::default() }, st: 0, t_st: 0 }))
                            .chain(std::iter::once(Message::End)),
                    ) as Box<dyn Iterator<Item = Message>>
                },
                s_lim,
            ));
            pb.add_child(BinaryMap::new_with_st_from_input(leq_mask_fn, None, Some(0), r_col, r_lim, s_mask));
            pb.add_child(Broadcast::new(vec![true, true], r_mask, vec![s_mask_a, s_mask_b]));
            pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_raw, r_mask_a, s_prod));
            pb.add_child(UnaryMap::new(sub_one_fn, r_mask_b, s_inv));
            pb.add_child(UnaryMap::new(mul_big_fn, r_inv, s_pen));
            pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(0), r_prod, r_pen, s_s));
        }
    }
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_expterm]));

    let (s_v, r_v) = pb.unbounded();
    let vv = v_vals.clone();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(close_last_logical(vv.iter().map(|&v| tile_f32(v)).collect(), 1)),
        s_v,
    ));

    // Scan A: running max.
    let (s_ctr_max_m, r_ctr_max_m) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_m));
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    pb.add_child(Select::new(
        r_ctr_max_m,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig_m, r_feedback_m, s_output_m,
    ));
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior]));
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next]));
    let (s_m_next_rescale, r_m_next_rescale) = pb.unbounded();
    let (s_m_next_expterm, r_m_next_expterm) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_m_next, vec![s_m_next_rescale, s_m_next_expterm]));

    let (s_rescale_sub, r_rescale_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_m_prior, r_m_next_rescale, s_rescale_sub));
    let (s_rescale, r_rescale) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_rescale_sub, s_rescale));
    let (s_rescale_l, r_rescale_l) = pb.unbounded();
    let (s_rescale_o, r_rescale_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_rescale, vec![s_rescale_l, s_rescale_o]));

    let (s_expterm_sub, r_expterm_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(1), r_s_expterm, r_m_next_expterm, s_expterm_sub));
    let (s_expterm, r_expterm) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_expterm_sub, s_expterm));
    let (s_expterm_l, r_expterm_l) = pb.unbounded();
    let (s_expterm_o, r_expterm_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_expterm, vec![s_expterm_l, s_expterm_o]));

    let (s_pv, r_pv) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_expterm_o, r_v, s_pv));

    // Scan B: denominator.
    let (s_ctr_max_l, r_ctr_max_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_l));
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_l, TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 }, r_trig_l, r_feedback_l, s_output_l));
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale_l, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm_l, s_loop_value_l));
    let (s_l_for_takelast, r_l_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_for_takelast]));
    let (s_l_final, r_l_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_final, 1));

    // Scan C: output accumulator.
    let (s_ctr_max_o, r_ctr_max_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc]), s_ctr_max_o));
    let (s_feedback_o, r_feedback_o) = pb.unbounded();
    let (s_output_o, r_output_o) = pb.unbounded();
    pb.add_child(Select::new(r_ctr_max_o, TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 }, r_trig_o, r_feedback_o, s_output_o));
    let (s_fold_o1, r_fold_o1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_o, r_rescale_o, s_fold_o1));
    let (s_loop_value_o, r_loop_value_o) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_o1, r_pv, s_loop_value_o));
    let (s_o_for_takelast, r_o_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_o, vec![s_feedback_o, s_o_for_takelast]));
    let (s_o_final, r_o_final) = pb.unbounded();
    pb.add_child(TakeLast::new(r_o_for_takelast, s_o_final, 1));

    let (s_output, r_output) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(div_fn, None, Some(0), r_o_final, r_l_final, s_output));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_output, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let collected = got.lock().unwrap().clone();
    assert!(!collected.is_empty(), "cascade produced nothing");
    match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    }
}

/// End-to-end masking property, through the real recurrence rather than on the
/// predicate alone: masking a position must make the cascade produce **exactly**
/// the answer it would give if that position did not exist.
///
/// The masked step is fed the composition's own output, `qkt*0 + (0-1)*BIG =
/// -BIG`, which is what `mask = Leq(colIdx, limit)` yields for a padding slot.
/// Its `v` is deliberately large and unlike the real values, so a leak would
/// change the result rather than hide in rounding.
///
/// Walking the recurrence at that step: `m_next = max(m_prior, -BIG) = m_prior`,
/// so `rescale = exp(0) = 1` and both accumulators carry through untouched;
/// `exp_term = exp(-BIG - m) = 0`, so `l` gains nothing and `pv = 0 * v = 0`.
#[test]
fn masked_position_leaves_the_cascade_result_unchanged() {
    let s = vec![1.0f32, 3.0, 2.0];
    let v = vec![2.0f32, 1.0, 0.5];

    let unmasked = run_fa_cascade(s.clone(), v.clone());

    let mut s_masked = s.clone();
    let mut v_masked = v.clone();
    s_masked.push(-MASK_BIG); // what qkt*mask + (mask-1)*BIG gives for mask=0
    v_masked.push(7.0); // would move the result a lot if it leaked
    let masked = run_fa_cascade(s_masked, v_masked);

    assert!(
        (masked - unmasked).abs() < 1e-6,
        "masked cascade {masked} should equal the 3-element cascade {unmasked}"
    );

    // Guard that the extra position is not inert for a trivial reason: an
    // UNmasked 4th position with that v really does change the answer.
    let mut s_leak = s.clone();
    let mut v_leak = v.clone();
    s_leak.push(2.5);
    v_leak.push(7.0);
    let leaked = run_fa_cascade(s_leak, v_leak);
    assert!(
        (leaked - unmasked).abs() > 0.1,
        "precondition: an unmasked 4th position must change the result \
         (got {leaked} vs {unmasked}), else this test proves nothing"
    );
}

// --- Faithful node decomposition of the mask application -------------------
// The fused `mask_apply_fn` above is convenient for checking the algebra, but
// the real graph must contain one node per real operation so the cycle count
// reflects the true op count and dataflow. These are the per-node functions of
// that chain, each corresponding to a proto op that already exists:
//
//   mask = Leq(colIdx, limit)      <- the only new proto op needed
//   Broadcast(mask, 2)
//   prod = Mul(qkt, mask)          <- mul
//   inv  = SubConstant(mask, 1)    <- sub_constant
//   pen  = MulConstant(inv, BIG)   <- mul_constant
//   qkt' = Add(prod, pen)          <- add
fn sub_one_fn(a: Tile) -> Tile { from_f32(to_f32(a) - 1.0) }
fn mul_big_fn(a: Tile) -> Tile { from_f32(to_f32(a) * MASK_BIG) }

/// The decomposed chain must be numerically identical to the fused form, or the
/// oracle above and the graph the compiler builds would be testing different
/// things.
///
/// Six nodes, matching what the fabric will actually place -- the point is
/// timing fidelity: two operations must cost two nodes, not one.
#[test]
fn decomposed_mask_chain_matches_the_fused_form() {
    let scores = [1.0f32, 2.0, 0.5, 8.0e29];
    let limit = 2u128;

    let mut pb = ProgramBuilder::default();
    let (s_row, r_row) = pb.unbounded();
    let (s_col, r_col) = pb.unbounded();
    let (s_lim, r_lim) = pb.unbounded();
    let (s_score, r_score) = pb.unbounded();
    let (s_mask, r_mask) = pb.unbounded();
    let (s_mask_a, r_mask_a) = pb.unbounded();
    let (s_mask_b, r_mask_b) = pb.unbounded();
    let (s_prod, r_prod) = pb.unbounded();
    let (s_inv, r_inv) = pb.unbounded();
    let (s_pen, r_pen) = pb.unbounded();
    let (s_out, r_out) = pb.unbounded();

    pb.add_child(Counter2D::new(1, scores.len(), s_row, s_col));
    let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_row, sink.clone()));

    pb.add_child(GeneratorContext::new(
        move || {
            Box::new(
                (0..4)
                    .map(move |_| Message::Tile(TaggedTile { tile: Tile { data: limit , ..Default::default() }, st: 0, t_st: 0 }))
                    .chain(std::iter::once(Message::End)),
            ) as Box<dyn Iterator<Item = Message>>
        },
        s_lim,
    ));
    pb.add_child(GeneratorContext::new(
        move || data_then_end(scores.iter().map(|v| tile_f32(*v)).collect()),
        s_score,
    ));

    // 1. mask = Leq(col, limit)
    pb.add_child(BinaryMap::new_with_st_from_input(leq_mask_fn, None, Some(1), r_col, r_lim, s_mask));
    // 2. mask fans out to the product and the penalty term
    pb.add_child(Broadcast::new(vec![true, true], r_mask, vec![s_mask_a, s_mask_b]));
    // 3. prod = qkt * mask
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_score, r_mask_a, s_prod));
    // 4. inv = mask - 1
    pb.add_child(UnaryMap::new(sub_one_fn, r_mask_b, s_inv));
    // 5. pen = inv * BIG
    pb.add_child(UnaryMap::new(mul_big_fn, r_inv, s_pen));
    // 6. qkt' = prod + pen
    pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(0), r_prod, r_pen, s_out));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_out, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let vals: Vec<f32> = got
        .lock()
        .unwrap()
        .iter()
        .filter_map(|m| match m {
            Message::Tile(t) => Some(to_f32(t.tile)),
            _ => None,
        })
        .collect();
    assert_eq!(vals.len(), 4, "one masked score per slot, got {vals:?}");

    // Identical to the fused form, element for element.
    let fused: Vec<f32> = scores
        .iter()
        .enumerate()
        .map(|(i, &s)| {
            let m = if (i as u128) <= limit { 1.0f32 } else { 0.0 };
            s * m + (m - 1.0) * MASK_BIG
        })
        .collect();
    for i in 0..4 {
        assert!(
            (vals[i] - fused[i]).abs() <= (fused[i].abs() * 1e-6).max(1e-6),
            "slot {i}: decomposed {} vs fused {}",
            vals[i], fused[i]
        );
    }

    // And still has the properties masking needs.
    for i in 0..3 {
        assert_eq!(vals[i], scores[i], "real slot {i} unchanged");
    }
    assert!(vals[3] < -1.0e29, "padding slot driven to ~-BIG, got {}", vals[3]);
}

/// **The invariant Stage 3 depends on: the mask chain must be `st`-transparent
/// to the data path.**
///
/// The chain joins `qkt` (real data, whose `st` closes the logical tile) to
/// index/limit streams that number their own `st` independently -- `Counter2D`
/// closes a row with `st=1` and the grid with `st=2`, a constant limit carries
/// `st=0`. Downstream, `RowWiseMax` -> Scan A keys off the *data* stream's
/// stop tokens, so whatever the metadata streams say must not leak through.
///
/// This is precisely the class of bug that cost five defects when the cascade
/// last changed shape (see `a202dd1`): a `BinaryMap` combining streams with
/// independently-numbered `st` needs the right `st_from_input`, or the
/// consumer's stop tokens are wrong in a way no numeric check would catch.
#[test]
fn mask_chain_is_st_transparent_to_the_data_path() {
    // qkt: 4 positions, the last closing the logical tile.
    let scores = [1.0f32, 2.0, 0.5, 8.0e29];
    let qkt_st = [0u8, 0, 0, 1];
    let limit = 2u128;

    let mut pb = ProgramBuilder::default();
    let (s_row, r_row) = pb.unbounded();
    let (s_col, r_col) = pb.unbounded();
    let (s_lim, r_lim) = pb.unbounded();
    let (s_score, r_score) = pb.unbounded();
    let (s_mask, r_mask) = pb.unbounded();
    let (s_mask_a, r_mask_a) = pb.unbounded();
    let (s_mask_b, r_mask_b) = pb.unbounded();
    let (s_prod, r_prod) = pb.unbounded();
    let (s_inv, r_inv) = pb.unbounded();
    let (s_pen, r_pen) = pb.unbounded();
    let (s_out, r_out) = pb.unbounded();

    // Counter2D carries its own st (1 closes a row, 2 the grid) -- deliberately
    // different from qkt_st, so a leak is visible.
    pb.add_child(Counter2D::new(1, scores.len(), s_row, s_col));
    let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_row, sink.clone()));

    pb.add_child(GeneratorContext::new(
        move || {
            Box::new(
                (0..4)
                    .map(move |_| Message::Tile(TaggedTile { tile: Tile { data: limit , ..Default::default() }, st: 0, t_st: 0 }))
                    .chain(std::iter::once(Message::End)),
            ) as Box<dyn Iterator<Item = Message>>
        },
        s_lim,
    ));
    pb.add_child(GeneratorContext::new(
        move || {
            data_then_end(
                scores
                    .iter()
                    .zip(qkt_st.iter())
                    .map(|(&v, &st)| Message::Tile(TaggedTile { tile: from_f32(v), st, t_st: 0 }))
                    .collect(),
            )
        },
        s_score,
    ));

    // The chain, with the st_from_input choices Stage 3 will need: the mask
    // follows the counter (input 0), and every join with real data designates
    // the DATA stream canonical (input 0 = qkt / prod).
    pb.add_child(BinaryMap::new_with_st_from_input(leq_mask_fn, None, Some(0), r_col, r_lim, s_mask));
    pb.add_child(Broadcast::new(vec![true, true], r_mask, vec![s_mask_a, s_mask_b]));
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_score, r_mask_a, s_prod));
    pb.add_child(UnaryMap::new(sub_one_fn, r_mask_b, s_inv));
    pb.add_child(UnaryMap::new(mul_big_fn, r_inv, s_pen));
    pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(0), r_prod, r_pen, s_out));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_out, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let out: Vec<(f32, u8)> = got
        .lock()
        .unwrap()
        .iter()
        .filter_map(|m| match m {
            Message::Tile(t) => Some((to_f32(t.tile), t.st)),
            _ => None,
        })
        .collect();
    assert_eq!(out.len(), 4, "one output per position, got {out:?}");

    // The whole point: qkt's stop tokens survive unchanged, and the counter's
    // st=1/st=2 do NOT appear.
    let got_st: Vec<u8> = out.iter().map(|x| x.1).collect();
    assert_eq!(
        got_st,
        qkt_st.to_vec(),
        "mask chain must pass qkt's st through untouched; a counter st leak \
         would show as 1/2 at the wrong positions"
    );

    // Values still correct, so st-transparency was not bought by breaking data.
    for i in 0..3 {
        assert_eq!(out[i].0, scores[i], "real slot {i} unchanged");
    }
    assert!(out[3].0 < -1.0e29, "padding slot driven to ~-BIG, got {}", out[3].0);
}

/// **Stage 3 rehearsal.** The faithful 6-node mask chain feeding the real
/// FlashAttention recurrence in one graph: `Counter2D` -> `Leq` -> `Broadcast`
/// -> `Mul`/`SubConstant`/`MulConstant` -> `Add` -> the three `Scan` loops.
///
/// The property is the one that matters for correctness *and* is the reason the
/// mask must reach `qkt` before `RowWiseMax`: masking the padding positions must
/// make the cascade produce exactly the answer for the real positions alone,
/// even when the padding slots hold values that would otherwise dominate the
/// running max and underflow every real term.
#[test]
fn masked_cascade_matches_the_real_positions_alone() {
    // 3 real positions, then 2 padding slots holding values large enough to
    // destroy the row if they reached the running max.
    let real_s = vec![1.0f32, 3.0, 2.0];
    let real_v = vec![2.0f32, 1.0, 0.5];

    let mut padded_s = real_s.clone();
    let mut padded_v = real_v.clone();
    padded_s.extend_from_slice(&[8.0e29, 9.0e29]);
    padded_v.extend_from_slice(&[7.0, -4.0]);

    let reference = run_fa_cascade(real_s.clone(), real_v.clone());
    // limit = 2 keeps positions 0..=2, masking the two padding slots.
    let masked = run_fa_cascade_opt_mask(padded_s.clone(), padded_v.clone(), Some(2));

    assert!(
        (masked - reference).abs() <= (reference.abs() * 1e-5).max(1e-6),
        "masked cascade {masked} should equal the real-positions-only cascade {reference}"
    );

    // Precondition: without the mask the padding really does destroy the row,
    // so the test is not passing for a trivial reason.
    let unmasked = run_fa_cascade(padded_s, padded_v);
    assert!(
        !((unmasked - reference).abs() <= (reference.abs() * 1e-5).max(1e-6)),
        "precondition: unmasked padding must change the result (got {unmasked} \
         vs {reference}), else masking proves nothing here"
    );
}
