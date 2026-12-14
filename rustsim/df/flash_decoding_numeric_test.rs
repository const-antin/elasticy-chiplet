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
//! machinery `scan_multi_physical_tile_numeric_test.rs` verifies for multi-
//! physical tile states), with chunk `c` owning KV tiles `j ≡ c (mod C)`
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

use crate::compiler::df::{
    data::{Message, TaggedTile, Tile},
    operators::{Accum, BinaryMap, Broadcast, RepeatStatic, Select, TakeLast, UnaryMap},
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

/// Closes the final logical tile (`t_st = 1` on the trailing `physical_tiles`
/// physical tiles — one per context here) AND the invocation's stream
/// level (`st = 1` on the very last tile), the way real `AR_Linear`
/// address walks do. `TakeLast` keys on the `t_st` close to keep every
/// context's final value; the merge's `Accum`s key on the `st` close to
/// know when the `C`-long finals stream is complete.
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

fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
    Box::new((0..n).map(|_| tile_f32(0.0)).chain(std::iter::once(Message::End)))
}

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
fn run_flash_decoding(s_vals: Vec<f32>, v_vals: Vec<f32>, chunks: usize) -> (f32, u64) {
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
    pb.add_child(RepeatStatic::new(c as u16, r_m_glob, s_m_glob_rep));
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
    let summary = initialized.run(RunOptions::default());
    let cycles = summary.elapsed_cycles().unwrap_or(0);

    let collected = got.lock().unwrap().clone();
    assert_eq!(collected.len(), 2, "expected [attention_output, End], got {collected:?}");
    assert!(matches!(collected[1], Message::End));
    let out = match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    };
    (out, cycles)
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
    let (got, _cyc) = run_flash_decoding(s_vals.clone(), v_vals.clone(), 4);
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
    let (got, _cyc) = run_flash_decoding(s_vals.clone(), v_vals.clone(), 1);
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

    let (got, _cyc) = run_flash_decoding(s_padded, v_padded, c);
    let want = reference_attention(&s_real, &v_real);
    eprintln!("flash-decoding ragged T=10 C=4 output = {got}, reference = {want}");
    assert!(
        (got - want).abs() < 1e-4,
        "neutral-padded flash-decoding output {got} does not match reference {want} \
         computed over the real (unpadded) elements"
    );
}

// ===================================================================
// GH#3 / M2: the ragged-padding mask, driven by `Select`'s index port
// ===================================================================
//
// The tests above pad the tail with the recurrences' NEUTRAL elements
// (`s = -inf`, `v = 0`) and show the padded answer is exact. That is a
// property of those tests, which synthesize the score stream directly --
// it is NOT what the real graph does. The real KV cache is
// `torch.zeros(...)` with only `[:num_tokens]` filled
// (`dynamic_combined_elasticy.py`), so a pad position scores `q . 0 = 0`,
// NOT `-inf`. Zero is not neutral for softmax: it contributes
// `exp(0 - m)` to the denominator while contributing nothing to the
// numerator, so the output comes out attenuated.
//
// These tests reproduce that with ZERO padding, then show the index-driven
// mask converts zero padding back into neutral padding and restores
// exactness.
//
// Why the index has to come from `Select`: `mask_wip/README.md` records
// five attempts that generated a correct index from a SEPARATE operator
// (`FlatMapCounter`, `FilterLastTile`+`FlatPartition`) and deadlocked
// around CC 9,000-10,120, because nothing kept the index advancing in
// lockstep with `qkt`. Sourcing it from the scan's own `Select` makes that
// alignment structural. Note the consequence, which is real: the mask
// chain then sits INSIDE the m-recurrence ring.

const MASK_BIG: f32 = 1.0e30;

/// The mask predicate. Both operands carry RAW INTEGERS in `Tile.data`
/// (the index port's convention, same as `ctr_max`), and the result is an
/// f32-bit-pattern 1.0/0.0 so it can drive the arithmetic below. Mirrors
/// `LEQ_BF16` / `Opcode::LeqBf16`, which is already plumbed end to end.
fn leq_fn(idx: Tile, limit: Tile) -> Tile {
    from_f32(if idx.data < limit.data { 1.0 } else { 0.0 })
}
fn sub1_fn(a: Tile) -> Tile { from_f32(to_f32(a) - 1.0) }
fn mul_big_fn(a: Tile) -> Tile { from_f32(to_f32(a) * MASK_BIG) }

/// The per-request valid-token count, one tile per KV step. Constant
/// across steps -- this is the `RepeatRef` half of the predicate, which
/// `mask_wip` confirms already runs. Only the INDEX half needed new
/// hardware.
fn limit_stream(n_valid: usize, count: usize, physical_tiles: usize) -> Vec<Message> {
    let msgs: Vec<Message> = (0..count)
        .map(|_| Message::Tile(TaggedTile {
            tile: Tile { data: n_valid as u128 , ..Default::default() }, st: 0, t_st: 0,
        }))
        .collect();
    close_last_logical(msgs, physical_tiles)
}

/// Same cascade as `run_flash_decoding`, but `s` is masked by a predicate
/// derived from the m-scan `Select`'s index port before it reaches either
/// the running max or `exp_term`.
///
/// `s_vals`/`v_vals` are ZERO-padded (what the real cache delivers);
/// `n_valid` is the count of real leading positions. Under strided dealing
/// the stream is in natural order, so the global index IS the position and
/// the predicate is `index < n_valid`.
fn run_flash_decoding_masked(
    s_vals: Vec<f32>,
    v_vals: Vec<f32>,
    chunks: usize,
    n_valid: usize,
    index_from_select: bool,
    mask_scores: bool,
) -> (f32, u64) {
    assert_eq!(s_vals.len(), v_vals.len());
    assert_eq!(s_vals.len() % chunks, 0, "caller pads to a multiple of `chunks`");
    assert!(
        n_valid >= chunks,
        "strided dealing gives chunk c its first tile at position c, so every \
         chunk needs a real element: n_valid ({n_valid}) must be >= C ({chunks})"
    );
    let t_total = s_vals.len();
    let tc = t_total / chunks;
    let c = chunks;

    let mut pb = ProgramBuilder::default();

    let (s_trig, r_trig) = pb.unbounded();
    let (s_trig_m, r_trig_m) = pb.unbounded();
    let (s_trig_l, r_trig_l) = pb.unbounded();
    let (s_trig_o, r_trig_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(c), s_trig));
    pb.add_child(Broadcast::new(vec![true, true, true], r_trig, vec![s_trig_m, s_trig_l, s_trig_o]));

    let (s_s_raw, r_s_raw) = pb.unbounded();
    let s_msgs = close_last_logical(s_vals.iter().map(|&v| tile_f32(v)).collect(), c);
    pb.add_child(GeneratorContext::new(move || data_then_end(s_msgs.clone()), s_s_raw));

    let (s_v, r_v) = pb.unbounded();
    let v_msgs = close_last_logical(v_vals.iter().map(|&v| tile_f32(v)).collect(), c);
    pb.add_child(GeneratorContext::new(move || data_then_end(v_msgs.clone()), s_v));

    // ---- Scan A, now also emitting its per-step index ----
    let (s_ctr_max_m, r_ctr_max_m) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_m));
    let (s_feedback_m, r_feedback_m) = pb.unbounded();
    let (s_output_m, r_output_m) = pb.unbounded();
    // `index_from_select = true` is M2: the index comes from the scan's own
    // `Select`, which makes alignment structural but puts the mask chain
    // INSIDE the m-recurrence ring (Select -> mask -> fold -> Select).
    //
    // `false` builds the identical graph with identical numerics, but sources
    // the index from a free-running generator instead. That is NOT a viable
    // design -- it is exactly the uncoupled shape that deadlocked five times
    // in `mask_wip` -- but as a measurement it isolates one variable: the
    // mask chain becomes feed-forward rather than loop-carried, so the cycle
    // delta between the two is the RING COST of M2 and nothing else.
    let (s_index, r_index) = pb.unbounded();
    if index_from_select {
        pb.add_child(Select::new_with_contexts_and_index(
            r_ctr_max_m,
            TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
            r_trig_m,
            r_feedback_m,
            s_output_m,
            c,
            s_index,
        ));
    } else {
        pb.add_child(Select::new_with_contexts(
            r_ctr_max_m,
            TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
            r_trig_m,
            r_feedback_m,
            s_output_m,
            c,
        ));
        let ix_msgs = close_last_logical(
            (0..t_total)
                .map(|i| Message::Tile(TaggedTile {
                    tile: Tile { data: i as u128 , ..Default::default() }, st: 0, t_st: 0,
                }))
                .collect(),
            c,
        );
        pb.add_child(GeneratorContext::new(move || data_then_end(ix_msgs.clone()), s_index));
    }

    // ---- mask = Leq(index, n_valid);  s' = s*mask + (mask-1)*BIG ----
    let (s_lim, r_lim) = pb.unbounded();
    let lim_msgs = limit_stream(n_valid, t_total, c);
    pb.add_child(GeneratorContext::new(move || data_then_end(lim_msgs.clone()), s_lim));
    let (s_mask, r_mask) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(leq_fn, None, Some(0), r_index, r_lim, s_mask));
    // `mask_scores = true` applies the mask to `s` BEFORE the running max --
    // `s' = s*mask + (mask-1)*BIG`, four nodes, because a score must be driven
    // below every real one so it cannot win the max.
    //
    // That form CANNOT BE BUILT in a real STeP graph: the index comes from
    // scan_m's own Select, so feeding scan_m's input from it closes the cycle
    //     scan_m -> mask -> rowmax -> scan_m
    // It is kept here only as the algebraic reference.
    //
    // `mask_scores = false` is the BUILDABLE form: leave `s` alone and zero
    // `exp_term` instead. A WEIGHT only needs zeroing, so it is a single
    // multiply, and it sits downstream of scan_m -- acyclic, and outside the
    // m-recurrence entirely. The running max is then inflated by the unmasked
    // pad zeros, which is harmless for correctness because `O` and `l` scale
    // identically with `m` (docs/flashdecode/MASKING_EVALUATION.md 3.1a); it costs float RANGE,
    // not accuracy.
    let (s_s_fold, r_s_fold) = pb.unbounded();
    let (s_s_expterm, r_s_expterm) = pb.unbounded();
    // `Some(rx)` in the buildable form: the mask is still unconsumed here and
    // gets applied to `exp_term` below. `None` in the scores form, where the
    // four-node chain above already consumed it.
    let mask_for_expterm = if mask_scores {
        let (s_mask_a, r_mask_a) = pb.unbounded();
        let (s_mask_b, r_mask_b) = pb.unbounded();
        pb.add_child(Broadcast::new(vec![true, true], r_mask, vec![s_mask_a, s_mask_b]));

        let (s_prod, r_prod) = pb.unbounded();
        pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_s_raw, r_mask_a, s_prod));
        let (s_inv, r_inv) = pb.unbounded();
        pb.add_child(UnaryMap::new(sub1_fn, r_mask_b, s_inv));
        let (s_pen, r_pen) = pb.unbounded();
        pb.add_child(UnaryMap::new(mul_big_fn, r_inv, s_pen));
        let (s_masked, r_masked) = pb.unbounded();
        pb.add_child(BinaryMap::new_with_st_from_input(add_fn, None, Some(0), r_prod, r_pen, s_masked));
        pb.add_child(Broadcast::new(vec![true, true], r_masked, vec![s_s_fold, s_s_expterm]));
        None
    } else {
        pb.add_child(Broadcast::new(vec![true, true], r_s_raw, vec![s_s_fold, s_s_expterm]));
        Some(r_mask)
    };

    // ---- the rest is identical to `run_flash_decoding` ----
    let (s_map_input_m, r_map_input_m) = pb.unbounded();
    let (s_m_prior, r_m_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_output_m, vec![s_map_input_m, s_m_prior]));
    let (s_loop_value_m, r_loop_value_m) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_input_m, r_s_fold, s_loop_value_m));
    let (s_m_next, r_m_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_m, vec![s_feedback_m, s_m_next]));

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
    // One multiply zeroes a pad step's weight, removing its contribution from
    // BOTH `l` (via rowsum) and `O` (via pv) at once.
    let (s_expterm_use, r_expterm_use) = pb.unbounded();
    match mask_for_expterm {
        None => {
            pb.add_child(Broadcast::new(vec![true], r_expterm, vec![s_expterm_use]));
        }
        Some(r_mask_here) => {
            pb.add_child(BinaryMap::new_with_st_from_input(
                mul_fn, None, Some(0), r_expterm, r_mask_here, s_expterm_use));
        }
    }
    let (s_expterm_l, r_expterm_l) = pb.unbounded();
    let (s_expterm_o, r_expterm_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_expterm_use, vec![s_expterm_l, s_expterm_o]));

    let (s_pv, r_pv) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_expterm_o, r_v, s_pv));

    let (s_ctr_max_l, r_ctr_max_l) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_l));
    let (s_feedback_l, r_feedback_l) = pb.unbounded();
    let (s_output_l, r_output_l) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_max_l,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_l, r_feedback_l, s_output_l, c,
    ));
    let (s_fold_l1, r_fold_l1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_l, r_rescale_l, s_fold_l1));
    let (s_loop_value_l, r_loop_value_l) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_l1, r_expterm_l, s_loop_value_l));
    let (s_l_for_takelast, r_l_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_l, vec![s_feedback_l, s_l_for_takelast]));
    let (s_l_finals, r_l_finals) = pb.unbounded();
    pb.add_child(TakeLast::new(r_l_for_takelast, s_l_finals, 1));

    let (s_ctr_max_o, r_ctr_max_o) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; c]), s_ctr_max_o));
    let (s_feedback_o, r_feedback_o) = pb.unbounded();
    let (s_output_o, r_output_o) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr_max_o,
        TaggedTile { tile: from_f32(0.0), st: 1, t_st: 0 },
        r_trig_o, r_feedback_o, s_output_o, c,
    ));
    let (s_fold_o1, r_fold_o1) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(1), r_output_o, r_rescale_o, s_fold_o1));
    let (s_loop_value_o, r_loop_value_o) = pb.unbounded();
    pb.add_child(BinaryMap::new(add_fn, None, r_fold_o1, r_pv, s_loop_value_o));
    let (s_o_for_takelast, r_o_for_takelast) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_loop_value_o, vec![s_feedback_o, s_o_for_takelast]));
    let (s_o_finals, r_o_finals) = pb.unbounded();
    pb.add_child(TakeLast::new(r_o_for_takelast, s_o_finals, 1));

    let (s_m_finals_acc, r_m_finals_acc) = pb.unbounded();
    let (s_m_finals_w, r_m_finals_w) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_m_finals, vec![s_m_finals_acc, s_m_finals_w]));
    let (s_m_glob, r_m_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, max_fn, r_m_finals_acc, s_m_glob));

    let (s_m_glob_rep, r_m_glob_rep) = pb.unbounded();
    pb.add_child(RepeatStatic::new(c as u16, r_m_glob, s_m_glob_rep));
    let (s_w_sub, r_w_sub) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(sub_fn, None, Some(0), r_m_finals_w, r_m_glob_rep, s_w_sub));
    let (s_w, r_w) = pb.unbounded();
    pb.add_child(UnaryMap::new(exp_fn, r_w_sub, s_w));
    let (s_w_l, r_w_l) = pb.unbounded();
    let (s_w_o, r_w_o) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_w, vec![s_w_l, s_w_o]));

    let (s_lw, r_lw) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_l_finals, r_w_l, s_lw));
    let (s_l_glob, r_l_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, add_fn, r_lw, s_l_glob));

    let (s_ow, r_ow) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(mul_fn, None, Some(0), r_o_finals, r_w_o, s_ow));
    let (s_o_glob, r_o_glob) = pb.unbounded();
    pb.add_child(Accum::new(1, add_fn, r_ow, s_o_glob));

    let (s_output, r_output) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(div_fn, None, Some(0), r_o_glob, r_l_glob, s_output));

    let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_output, got.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let summary = initialized.run(RunOptions::default());
    let cycles = summary.elapsed_cycles().unwrap_or(0);

    let collected = got.lock().unwrap().clone();
    assert_eq!(collected.len(), 2, "expected [attention_output, End], got {collected:?}");
    assert!(matches!(collected[1], Message::End));
    let out = match &collected[0] {
        Message::Tile(t) => to_f32(t.tile),
        other => panic!("expected Tile, got {other:?}"),
    };
    (out, cycles)
}

/// Zero-pads `s`/`v` up to a multiple of `c`, the way the real cache does.
fn zero_pad(s_real: &[f32], v_real: &[f32], c: usize) -> (Vec<f32>, Vec<f32>) {
    let pad = (c - s_real.len() % c) % c;
    let mut s = s_real.to_vec();
    let mut v = v_real.to_vec();
    s.extend(std::iter::repeat(0.0f32).take(pad));
    v.extend(std::iter::repeat(0.0f32).take(pad));
    (s, v)
}

/// The BUG, reproduced in this harness: zero padding (what the real cache
/// delivers) is NOT neutral, so the unmasked cascade is measurably wrong.
/// Guards against "fixing" a problem that was never demonstrated here.
#[test]
fn flash_decoding_zero_padded_tail_is_wrong_without_a_mask() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5, 1.5, 0.75, -2.0, 1.0, 0.0];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0];
    let c = 4;
    let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
    assert_eq!(s_p.len(), 12, "10 real + 2 pad");

    let (got, _cyc) = run_flash_decoding(s_p, v_p, c);
    let want = reference_attention(&s_real, &v_real);
    let rel = ((got - want) / want).abs();
    assert!(
        rel > 1e-3,
        "expected zero padding to visibly corrupt the result (that is the bug \
         this mask exists to fix), but got={got} want={want} rel={rel:.3e}. If \
         this ever passes, the padding is no longer reaching the denominator \
         and the mask may be unnecessary."
    );
}

/// The FIX: the same zero-padded streams, with the mask driven by
/// `Select`'s index port, reproduce the reference exactly.
#[test]
fn flash_decoding_select_index_mask_restores_exactness_on_zero_padding() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5, 1.5, 0.75, -2.0, 1.0, 0.0];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0];
    let c = 4;
    let n_valid = s_real.len();
    let (s_p, v_p) = zero_pad(&s_real, &v_real, c);

    let (got, _cyc) = run_flash_decoding_masked(s_p, v_p, c, n_valid, true, true);
    let want = reference_attention(&s_real, &v_real);
    let rel = ((got - want) / want).abs();
    assert!(
        rel < 1e-6,
        "masked zero-padded flash-decoding {got} != reference {want} (rel {rel:.3e})"
    );
}

/// C=1 control. Per the recorded trap, C=1 is degenerate -- a broken
/// multi-context index still looks right there -- so this pins the
/// single-context path WITHOUT being the evidence for the chunked one.
#[test]
fn flash_decoding_masked_c1_control() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5, 1.5, 0.75];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0];
    let (got, _cyc) = run_flash_decoding_masked(s_real.clone(), v_real.clone(), 1, s_real.len(), true, true);
    let want = reference_attention(&s_real, &v_real);
    assert!(((got - want) / want).abs() < 1e-6, "C=1: got {got} want {want}");
}

/// WHOLE pad TILES, not just a ragged tail. At C>1 `seq_len` is padded up
/// to a multiple of C (a HARDWARE requirement -- `Select` shares one
/// replicated trip count across concurrently-active contexts), so a short
/// request can acquire far more junk than one tile's worth. This is the
/// regime the C-sweep in docs/flashdecode/BASELINE_STATS.md §1 actually runs in, and where
/// the measured output error reaches 79%.
#[test]
fn flash_decoding_masked_handles_whole_pad_tiles_at_high_c() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0];
    let c = 4;
    let n_valid = s_real.len();
    // 5 real -> padded to 8: chunks 1,2,3 each get a pad element, and
    // chunk 0 gets two real. Every chunk still starts real (n_valid >= C).
    let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
    assert_eq!(s_p.len(), 8, "5 real + 3 pad");

    let (got, _cyc) = run_flash_decoding_masked(s_p, v_p, c, n_valid, true, true);
    let want = reference_attention(&s_real, &v_real);
    assert!(
        ((got - want) / want).abs() < 1e-6,
        "whole-pad-tile case: got {got} want {want}"
    );
}


/// Measures what M2 actually costs in latency. The mask chain has to sit
/// inside the m-recurrence ring, because the only operator that can supply
/// an index coupled to the data is the scan's own `Select` -- and `Select`
/// is upstream of the fold that closes the ring. That is a real
/// consequence, and `docs/flashdecode/BASELINE_STATS.md` §2 says FA is latency-bound on this
/// exact recurrence (demand 0.87/cycle), so it is the number that decides
/// whether M2 needs a run-ahead index port or not.
///
/// Reports rather than asserts a threshold: dfsim's absolute cycles are not
/// the fabric's, so a hard bound here would be a fake guarantee. The RATIO
/// is the meaningful part, and it is checked loosely for a regression.
#[test]
fn flash_decoding_mask_ring_cost() {
    let s_real: Vec<f32> = (0..40).map(|i| ((i * 7 % 13) as f32 - 6.0) / 4.0).collect();
    let v_real: Vec<f32> = (0..40).map(|i| (i as f32) * 0.25).collect();
    let n_valid = s_real.len();

    for &c in &[1usize, 2, 4, 8] {
        let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
        let (_o0, cyc_plain) = run_flash_decoding(s_p.clone(), v_p.clone(), c);
        let (o_ff, cyc_feedfwd) = run_flash_decoding_masked(s_p.clone(), v_p.clone(), c, n_valid, false, true);
        let (o_ring, cyc_ring) = run_flash_decoding_masked(s_p, v_p, c, n_valid, true, true);

        // Both mask variants must agree to the bit: they differ only in
        // where the index comes from, never in what it is.
        assert_eq!(
            o_ff, o_ring,
            "C={c}: feed-forward and ring-sourced masks must compute the same value"
        );

        let ring_over_ff = cyc_ring as f64 / cyc_feedfwd.max(1) as f64;
        eprintln!(
            "C={c:>2}  no-mask={cyc_plain:>5}  mask-feedfwd={cyc_feedfwd:>5}  \
             mask-in-ring={cyc_ring:>5}   ring cost {:+.1}%   total vs no-mask {:+.1}%",
            (ring_over_ff - 1.0) * 100.0,
            (cyc_ring as f64 / cyc_plain.max(1) as f64 - 1.0) * 100.0,
        );

        assert!(
            ring_over_ff < 3.0,
            "C={c}: putting the mask in the ring cost {ring_over_ff:.2}x, far more \
             than expected -- a run-ahead index port would be required"
        );
    }
}

/// The BUILDABLE mask: zero `exp_term` instead of the scores.
///
/// This is the form a real STeP graph can express. Masking `s` before the
/// running max would need scan_m's index to feed scan_m's own input, closing
/// the cycle `scan_m -> mask -> rowmax -> scan_m`; `exp_term` is downstream of
/// scan_m, so the same index reaches it acyclically.
///
/// The running max is left inflated by the unmasked pad zeros. That is exactly
/// the objection `flashattn.py` raises against masking only `exp_term`, and
/// it is wrong about CORRECTNESS: `O` and `l` scale identically with `m`, so
/// `out = O/l` is invariant. This test is the evidence.
#[test]
fn flash_decoding_expterm_mask_restores_exactness_on_zero_padding() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5, 1.5, 0.75, -2.0, 1.0, 0.0];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0];
    let c = 4;
    let n_valid = s_real.len();
    let (s_p, v_p) = zero_pad(&s_real, &v_real, c);

    let (got, _cyc) = run_flash_decoding_masked(s_p, v_p, c, n_valid, true, false);
    let want = reference_attention(&s_real, &v_real);
    let rel = ((got - want) / want).abs();
    assert!(
        rel < 1e-6,
        "exp_term-masked flash-decoding {got} != reference {want} (rel {rel:.3e})"
    );
}

/// ...and it agrees with the score-masked form, which is the algebraic
/// reference. If these ever diverge, the inflated running max has stopped
/// cancelling and the whole "mask the weight, not the score" argument is
/// wrong.
#[test]
fn flash_decoding_expterm_mask_agrees_with_score_mask() {
    let s_real: Vec<f32> = (0..23).map(|i| ((i * 11 % 17) as f32 - 8.0) / 3.0).collect();
    let v_real: Vec<f32> = (0..23).map(|i| (i as f32) * 0.5 - 4.0).collect();
    let n_valid = s_real.len();
    for &c in &[1usize, 2, 4, 8] {
        let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
        let (score_masked, _) =
            run_flash_decoding_masked(s_p.clone(), v_p.clone(), c, n_valid, true, true);
        let (expterm_masked, _) =
            run_flash_decoding_masked(s_p, v_p, c, n_valid, true, false);
        let rel = ((expterm_masked - score_masked) / score_masked).abs();
        assert!(
            rel < 1e-6,
            "C={c}: exp_term mask {expterm_masked} != score mask {score_masked} (rel {rel:.3e})"
        );
    }
}

/// Whole pad TILES at high C, on the buildable form -- the regime where the
/// measured output error reaches 79%.
#[test]
fn flash_decoding_expterm_mask_handles_whole_pad_tiles() {
    let s_real = vec![0.5, -1.0, 2.0, 0.25, -0.5];
    let v_real = vec![1.0, 2.0, 3.0, 4.0, 5.0];
    let c = 4;
    let n_valid = s_real.len();
    let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
    let (got, _cyc) = run_flash_decoding_masked(s_p, v_p, c, n_valid, true, false);
    let want = reference_attention(&s_real, &v_real);
    assert!(
        ((got - want) / want).abs() < 1e-6,
        "whole-pad-tile case (exp_term mask): got {got} want {want}"
    );
}

/// Latency of the BUILDABLE mask. Supersedes `flash_decoding_mask_ring_cost`,
/// which measured the score-masked form -- correct algebra, but a graph that
/// cannot be built. Masking `exp_term` puts the mask outside the
/// m-recurrence, so the ring is untouched and the cost should be roughly the
/// two added nodes, NOT the 1.7-2.1x that form showed.
#[test]
fn flash_decoding_expterm_mask_cost() {
    let s_real: Vec<f32> = (0..40).map(|i| ((i * 7 % 13) as f32 - 6.0) / 4.0).collect();
    let v_real: Vec<f32> = (0..40).map(|i| (i as f32) * 0.25).collect();
    let n_valid = s_real.len();

    for &c in &[1usize, 2, 4, 8] {
        let (s_p, v_p) = zero_pad(&s_real, &v_real, c);
        let (_o0, cyc_plain) = run_flash_decoding(s_p.clone(), v_p.clone(), c);
        let (_o1, cyc_ring) =
            run_flash_decoding_masked(s_p.clone(), v_p.clone(), c, n_valid, true, true);
        let (_o2, cyc_expterm) =
            run_flash_decoding_masked(s_p, v_p, c, n_valid, true, false);
        eprintln!(
            "C={c:>2}  no-mask={cyc_plain:>5}  score-mask(in ring)={cyc_ring:>5}  \
             expterm-mask(buildable)={cyc_expterm:>5}   buildable vs no-mask {:+.1}%",
            (cyc_expterm as f64 / cyc_plain.max(1) as f64 - 1.0) * 100.0,
        );
        assert!(
            cyc_expterm <= cyc_ring,
            "C={c}: the buildable form ({cyc_expterm}) should not cost more than the \
             in-ring form ({cyc_ring})"
        );
    }
}
