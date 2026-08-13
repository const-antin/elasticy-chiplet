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

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::{
        BinaryMap, Broadcast, Select, TakeLast, UnaryMap,
    },
};

fn to_f32(t: Tile) -> f32 {
    f32::from_bits(t.data as u32)
}
fn from_f32(v: f32) -> Tile {
    Tile { data: v.to_bits() as u128 }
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
            .map(|c| Message::Tile(TaggedTile { tile: Tile { data: c as u128 }, st: 0, t_st: 0 }))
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
        move || data_then_end(s_vals.iter().map(|&v| tile_f32(v)).collect()),
        s_s,
    ));
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_expterm]));

    let (s_v, r_v) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(v_vals.iter().map(|&v| tile_f32(v)).collect()),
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
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_final));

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
    pb.add_child(TakeLast::new(r_o_for_takelast, s_o_final));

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
    use crate::hwsim::hwsim_df::operators::{scan_tuple_predicate, Filter};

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
        move || data_then_end((0..tc as u128).map(|i| Message::Tile(TaggedTile { tile: Tile { data: i }, st: 0, t_st: 0 })).collect()),
        s_ctr,
    ));
    pb.add_child(Broadcast::new(vec![true, true, true], r_ctr, vec![s_ctr_prior, s_ctr_next, s_ctr_s]));

    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_rescale_raw, r_s_rescale_raw) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(s_vals.iter().map(|&v| tile_f32(v)).collect()),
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
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_final));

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
