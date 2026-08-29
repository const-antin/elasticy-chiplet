//! Numeric prototype of **flash-decoding**: the FlashAttention decode
//! cascade with the KV sequence split into `C` independent chunks, each
//! running its own online-softmax recurrence, followed by a
//! rescale-and-sum merge. This is the go/no-go prototype for replacing the
//! single sequential scan (whose 23-cycle loop-carried latency caps
//! utilization at ~1/23) with `C` interleaved recurrences that keep the
//! ring full.
//!
//! ## The key structural insight this file demonstrates
//! Chunks map onto `Select`'s **contexts** (the same `num_contexts`
//! machinery `scan_multi_subtile_numeric_test.rs` verifies for multi-
//! sub-tile states), with chunk `c` owning KV tiles `j ≡ c (mod C)`
//! (strided dealing). Under strided dealing the NATURAL stream order
//! `j = 0, 1, 2, ...` **is already** the `(step, context)`-interleaved
//! order the multi-context `Select` expects — so, unlike the
//! column-stacking ("in-tile SIMD") formulation, **no stream
//! restructuring, stacking, or unstacking operators are needed anywhere
//! in the loop body**. Every mid-loop stream (`rescale`, `exp_term`,
//! `pv`) stays per-KV-tile and stays naturally aligned with its chunk's
//! recurrence, because all three scans interleave their contexts in the
//! same round-robin order.
//!
//! The graph deltas relative to the existing cascade are exactly:
//!  1. `Select` runs with `num_contexts = C` (and trip count `T/C`);
//!  2. the m-scan's `next` tap gains a `TakeLast` (the merge needs each
//!     chunk's final running max, which the current graph never taps);
//!  3. a merge epilogue on the three `C`-long finals streams:
//!     `m_glob = max_c m_c`; `w_c = exp(m_c - m_glob)`;
//!     `l_glob = Σ_c w_c·l_c`; `O_glob = Σ_c w_c·O_c`; `out = O_glob/l_glob`
//!     — built entirely from existing operators (`Accum`, `RepeatStatic`,
//!     `BinaryMap`, `UnaryMap`).
//!
//! ## Ragged tails need no masking
//! When `T` is not a multiple of `C`, the tail is padded with the
//! recurrences' neutral elements: `s = -inf` (neutral for max; makes
//! `exp_term = exp(-inf - m) = 0`, so `rowsum` and `pv` contributions
//! vanish) and `v = 0`. `rescale = exp(m_prior - m_next) = exp(0) = 1` at
//! pad steps since a `-inf` score never changes the running max. The
//! second test proves the padded answer is EXACT, not approximate. (A
//! `-inf - -inf = NaN` hazard would require a context made entirely of
//! padding before its first real tile; strided dealing guarantees every
//! context's first tile is real whenever `C <= T`.)
//!
//! Same scalar-tile convention as `flash_attention_numeric_test.rs`: the
//! low 32 bits of `Tile.data` hold an `f32`'s bit pattern; one tile is one
//! scalar (row dimension R and head dimension d are elementwise-parallel
//! lanes that don't affect the recurrence structure being verified).
#![cfg(test)]

use dam::{
    channel::Receiver,
    context::Context,
    dam_macros::context_macro,
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    structures::ContextInfo,
    utility_contexts::GeneratorContext,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::{Accum, BinaryMap, Broadcast, RepeatStatic, Select, TakeLast, UnaryMap},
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

/// Closes the final logical tile (`t_st = 1` on the trailing `sub_tiles`
/// physical tiles — one per context here) AND the invocation's stream
/// level (`st = 1` on the very last tile), the way real `AR_Linear`
/// address walks do. `TakeLast` keys on the `t_st` close to keep every
/// context's final value; the merge's `Accum`s key on the `st` close to
/// know when the `C`-long finals stream is complete.
fn close_last_logical(mut msgs: Vec<Message>, sub_tiles: usize) -> Vec<Message> {
    let from = msgs.len().saturating_sub(sub_tiles);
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

fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
    Box::new((0..n).map(|_| tile_f32(0.0)).chain(std::iter::once(Message::End)))
}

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

/// Builds the full flash-decoding graph — the three-scan cascade with
/// `num_contexts = chunks` plus the merge epilogue — drives it with
/// `s_vals`/`v_vals` in natural order, and returns the single
/// `attention_output` scalar. `s_vals.len()` must be a multiple of
/// `chunks` (pad the tail with `(-inf, 0)` pairs first if it isn't;
/// see the ragged-tail test).
fn run_flash_decoding(s_vals: Vec<f32>, v_vals: Vec<f32>, chunks: usize) -> f32 {
    assert_eq!(s_vals.len(), v_vals.len());
    assert_eq!(
        s_vals.len() % chunks,
        0,
        "caller pads to a multiple of `chunks` (neutral elements)"
    );
    let tc = s_vals.len() / chunks; // per-context trip count
    let c = chunks;

    let mut pb = ProgramBuilder::default();

    // Triggers: one per context per Select (the downtiler's
    // compute_scan_invocations = outer(1) x contexts(c)).
    let (s_trig, r_trig) = pb.unbounded();
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    let (s_trig_o, r_trig_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(c), s_trig));
    pb.add_child(Broadcast::new(vec![true, true, true], r_trig, vec![s_trig_m, s_trig_l, s_trig_o]));

    // s, v in NATURAL order: under strided dealing (chunk = j mod C) this
    // already IS the (step, context)-interleaved order Select expects.
    let (s_s, r_s) = pb.unbounded();
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_expterm, r_s_expterm) = pb.unbounded();
    let s_msgs = close_last_logical(s_vals.iter().map(|&v| tile_f32(v)).collect(), c);
    pb.add_child(GeneratorContext::new(move || data_then_end(s_msgs.clone()), s_s));
    pb.add_child(Broadcast::new(vec![true, true], r_s, vec![s_s_fold, s_s_expterm]));

    let (s_v, r_v) = pb.unbounded();
    let v_msgs = close_last_logical(v_vals.iter().map(|&v| tile_f32(v)).collect(), c);
    pb.add_child(GeneratorContext::new(move || data_then_end(v_msgs.clone()), s_v));

    // ---- Scan A (x c contexts): m_j = max(m_{j-1}, s_j) ----
    let (s_ctr_max_m, r_ctr_max_m) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_m));
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_max_m,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig_m,
        r_feedback_m,
        s_output_m,
        c,
    ));
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior]));
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next]));

    // m_next fans out to rescale, exp_term, and (NEW vs the existing
    // graph) a TakeLast that hands each context's final running max to
    // the merge.
    let (s_m_next_rescale, r_m_next_rescale) = pb.unbounded();
    let (s_m_next_expterm, r_m_next_expterm) = pb.unbounded();
    let (s_m_next_takelast, r_m_next_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(
        vec![true, true, true],
        r_m_next,
        vec![s_m_next_rescale, s_m_next_expterm, s_m_next_takelast],
    ));
    let (s_m_finals, r_m_finals) = pb.unbounded();
    pb.add_child(TakeLast::new(r_m_next_takelast, s_m_finals, 1));

    // rescale_j = exp(m_prior_j - m_next_j); exp_term_j = exp(s_j - m_next_j).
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

    // pv_j = exp_term_j * v_j.
    let (s_pv, r_pv) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_expterm_o, r_v, s_pv));

    // ---- Scan B (x c contexts): l_j = l_{j-1} * rescale_j + exp_term_j ----
    let (s_ctr_max_l, r_ctr_max_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_l));
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_max_l,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_l,
        r_feedback_l,
        s_output_l,
        c,
    ));
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale_l, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm_l, s_loop_value_l));
    let (s_l_for_takelast, r_l_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_for_takelast]));
    let (s_l_finals, r_l_finals) = pb.unbounded();
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_finals, 1));

    // ---- Scan C (x c contexts): O_j = O_{j-1} * rescale_j + pv_j ----
    let (s_ctr_max_o, r_ctr_max_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_o));
    let (s_feedback_o, r_feedback_o) = pb.unbounded();
    let (s_output_o, r_output_o) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_max_o,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_o,
        r_feedback_o,
        s_output_o,
        c,
    ));
    let (s_fold_o1, r_fold_o1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_o, r_rescale_o, s_fold_o1));
    let (s_loop_value_o, r_loop_value_o) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_o1, r_pv, s_loop_value_o));
    let (s_o_for_takelast, r_o_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_o, vec![s_feedback_o, s_o_for_takelast]));
    let (s_o_finals, r_o_finals) = pb.unbounded();
    pb.add_child(TakeLast::new(r_o_for_takelast, s_o_finals, 1));

    // ---- Merge epilogue on the three C-long finals streams ----
    // m_glob = max over the C chunk maxima.
    let (s_m_finals_acc, r_m_finals_acc) = pb.unbounded();
    let (s_m_finals_w, r_m_finals_w) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_m_finals, vec![s_m_finals_acc, s_m_finals_w]));
    let (s_m_glob, r_m_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, max_fn, r_m_finals_acc, s_m_glob));

    // w_c = exp(m_c - m_glob): m_glob repeated C times against the
    // buffered m_finals stream. Unbounded channels absorb the pipeline
    // bubble between the Accum's drain and the Sub's consumption; on the
    // fabric this is the same barrier pattern every phase boundary uses.
    let (s_m_glob_rep, r_m_glob_rep) = pb.unbounded();
    pb.add_child(RepeatStatic::new(c as u8, r_m_glob, s_m_glob_rep));
    let (s_w_sub, r_w_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(0), r_m_finals_w, r_m_glob_rep, s_w_sub));
    let (s_w, r_w) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_w_sub, s_w));
    let (s_w_l, r_w_l) = pb.unbounded();
    let (s_w_o, r_w_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_w, vec![s_w_l, s_w_o]));

    // l_glob = sum_c w_c * l_c;  O_glob = sum_c w_c * O_c.
    let (s_lw, r_lw) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_l_finals, r_w_l, s_lw));
    let (s_l_glob, r_l_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, add_fn, r_lw, s_l_glob));

    let (s_ow, r_ow) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_o_finals, r_w_o, s_ow));
    let (s_o_glob, r_o_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, add_fn, r_ow, s_o_glob));

    // Final normalization: out = O_glob / l_glob.
    let (s_output, r_output) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(div_fn, None, Some(0), r_o_glob, r_l_glob, s_output));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_output, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let collected = got.lock().unwrap().clone();
    assert_eq!(collected.len(), 2, "expected [attention_output, End], got {collected:?}");
    assert!(matches!(collected[1], Message::End));
    match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    }
}

/// Independent reference: direct closed-form softmax attention over the
/// REAL (unpadded) elements — not the chunked recurrence being tested.
fn reference_attention(s_vals: &[f32], v_vals: &[f32]) -> f32 {
    let m_ref = s_vals.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
    let weights: Vec<f32> = s_vals.iter().map(|&s| (s - m_ref).exp()).collect();
    let l_ref: f32 = weights.iter().sum();
    let o_ref: f32 = weights.iter().zip(v_vals.iter()).map(|(&w, &v)| w * v).sum();
    o_ref / l_ref
}

/// C=4 chunks over T=12 KV tiles, values chosen so every chunk's running
/// max evolves differently and the global max lives in chunk 2 (so the
/// merge's rescale is exercised non-trivially on every chunk).
#[test]
fn flash_decoding_c4_chunked_cascade_computes_correct_numbers() {
    let s_vals = vec![1.0f32, 3.0, 2.0, 0.5, 4.0, 1.5, 6.0, 2.5, 0.0, 5.0, 3.5, 1.0];
    let v_vals = vec![2.0f32, 1.0, 0.5, 3.0, 1.5, 2.5, 0.25, 4.0, 1.0, 0.75, 2.0, 3.5];
    let got = run_flash_decoding(s_vals.clone(), v_vals.clone(), 4);
    let want = reference_attention(&s_vals, &v_vals);
    eprintln!("flash-decoding C=4 output = {got}, reference = {want}");
    assert!(
        (got - want).abs() < 1e-4,
        "flash-decoding output {got} does not match reference {want}"
    );
}

/// Degenerate C=1 must reproduce the plain (unchunked) cascade exactly —
/// the chunked graph is a strict generalization.
#[test]
fn flash_decoding_c1_degenerates_to_plain_cascade() {
    let s_vals = vec![1.0f32, 3.0, 2.0];
    let v_vals = vec![2.0f32, 1.0, 0.5];
    let got = run_flash_decoding(s_vals.clone(), v_vals.clone(), 1);
    let want = reference_attention(&s_vals, &v_vals);
    assert!(
        (got - want).abs() < 1e-4,
        "C=1 flash-decoding output {got} does not match reference {want}"
    );
}

/// T=10 is NOT a multiple of C=4: pad the tail with the recurrences'
/// neutral elements (s=-inf, v=0) up to T'=12 and check the answer is
/// EXACT against the reference over the 10 real elements. This is the
/// empirical backing for "flash-decoding needs no masking support":
/// chunk-remainder raggedness is absorbed by neutral padding alone.
#[test]
fn flash_decoding_ragged_tail_neutral_padding_is_exact() {
    let s_real = vec![1.0f32, 3.0, 2.0, 0.5, 4.0, 1.5, 6.0, 2.5, 0.0, 5.0];
    let v_real = vec![2.0f32, 1.0, 0.5, 3.0, 1.5, 2.5, 0.25, 4.0, 1.0, 0.75];
    let c = 4usize;
    let pad = (c - s_real.len() % c) % c;
    let mut s_padded = s_real.clone();
    let mut v_padded = v_real.clone();
    s_padded.extend(std::iter::repeat(f32::NEG_INFINITY).take(pad));
    v_padded.extend(std::iter::repeat(0.0f32).take(pad));

    let got = run_flash_decoding(s_padded, v_padded, c);
    let want = reference_attention(&s_real, &v_real);
    eprintln!("flash-decoding ragged T=10 C=4 output = {got}, reference = {want}");
    assert!(
        (got - want).abs() < 1e-4,
        "neutral-padded flash-decoding output {got} does not match reference {want} \
         computed over the real (unpadded) elements"
    );
}
