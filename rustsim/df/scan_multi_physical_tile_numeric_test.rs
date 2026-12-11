//! Numeric oracle for a `Scan` whose carried state spans MULTIPLE hardware
//! physical tiles -- the regime where the single-context `Select` chaining bug
//! lives (`docs/scan-multi-physical-tile-state-design.md` §5). This is the
//! smallest test that can distinguish correct from broken chaining: one
//! scan, S=2 physical tiles, 3 steps, hand-computable values.
//!
//! The wiring mirrors `Downtiler::visit_scan`'s lowered topology exactly
//! (`Select` -> `Broadcast(map_input, prior)` -> fold `BinaryMap` ->
//! `Broadcast(feedback, next)`), with the post-downtile stream layout the
//! real compiler produces: the state's fold axes are appended *inside*
//! the scanned axis, so physical tiles arrive interleaved per step
//! (`step0: subA subB, step1: subA subB, ...`) and each physical tile is an
//! independent recurrence.
//!
//! Two tests, same wiring, differing only in `Select`'s `num_contexts`:
//!
//! * S=2 -> per-physical-tile running max comes out RIGHT (checked against a
//!   plainly-computed reference).
//! * S=1 (the pre-fix behaviour) -> the same stream comes out WRONG
//!   (asserted wrong on purpose, same spirit as
//!   `flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer`)
//!   -- empirical proof the bug is real and this oracle can see it.
//!
//! Like `flash_attention_numeric_test`, tiles here are scalar stand-ins:
//! the low 32 bits of `Tile.data` hold an `f32`'s bit pattern (a private
//! convention of these tests, not a general `hwsim-df` capability). A
//! "physical tile" is therefore represented by one scalar, which is exactly
//! enough to detect cross-physical tile chaining.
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
    operators::{BinaryMap, Broadcast, Select},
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
fn max_fn(a: Tile, b: Tile) -> Tile {
    from_f32(to_f32(a).max(to_f32(b)))
}

fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
    Box::new(data.into_iter().chain(std::iter::once(Message::End)))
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

/// Per-step, per-physical-tile inputs. Values are chosen so the two physical tiles'
/// running maxima evolve DIFFERENTLY (a stays at 5, b climbs to 20) --
/// any cross-physical tile chaining visibly corrupts the sequences.
const SUB_A: [f32; 3] = [5.0, 1.0, 3.0];
const SUB_B: [f32; 3] = [10.0, 2.0, 20.0];

/// The interleaved `(step, sub)` stream the downtiler actually produces.
fn interleaved_input() -> Vec<f32> {
    (0..SUB_A.len()).flat_map(|j| [SUB_A[j], SUB_B[j]]).collect()
}

/// Independently-computed reference: each physical tile's inclusive running max,
/// re-interleaved into the same `(step, sub)` layout.
fn reference_next() -> Vec<f32> {
    let run_max = |xs: &[f32]| -> Vec<f32> {
        xs.iter()
            .scan(f32::NEG_INFINITY, |m, &x| {
                *m = m.max(x);
                Some(*m)
            })
            .collect()
    };
    let a = run_max(&SUB_A);
    let b = run_max(&SUB_B);
    (0..SUB_A.len()).flat_map(|j| [a[j], b[j]]).collect()
}

/// `prior[k]` is the running value BEFORE step k's fold: init at each
/// physical tile's step 0, then the previous step's max.
fn reference_prior() -> Vec<f32> {
    let next = reference_next();
    let s = 2;
    (0..next.len())
        .map(|k| if k < s { f32::NEG_INFINITY } else { next[k - s] })
        .collect()
}

/// Builds the exact `visit_scan` loop topology around a `Select` with
/// `num_contexts` contexts, drives it with the interleaved stream, and
/// returns `(prior, next)` payloads (trailing `End`s asserted+stripped).
fn run_scan_loop(num_contexts: usize) -> (Vec<f32>, Vec<f32>) {
    let tc = SUB_A.len();
    let s = 2usize; // physical tiles in the stream, regardless of num_contexts
    let mut pb = ProgramBuilder::default();

    // One trigger + one ctr_max tile per invocation; the downtiler's
    // `compute_scan_invocations` = outer(1) x tile_fold(2) = 2 either way.
    let (s_trig, r_trig) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || triggers_then_end(s), s_trig));
    let (s_ctr, r_ctr) = pb.unbounded();
    pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![tc; s]), s_ctr));

    let (s_in1, r_in1) = pb.unbounded();
    pb.add_child(GeneratorContext::new(
        move || data_then_end(interleaved_input().into_iter().map(tile_f32).collect()),
        s_in1,
    ));

    let (s_fb, r_fb) = pb.unbounded();
    let (s_sel_out, r_sel_out) = pb.unbounded();
    pb.add_child(Select::new_with_contexts(
        r_ctr,
        TaggedTile { tile: from_f32(f32::NEG_INFINITY), st: 1, t_st: 0 },
        r_trig,
        r_fb,
        s_sel_out,
        num_contexts,
    ));

    // Broadcast(select_out) -> [map_input, prior tap], as in visit_scan.
    let (s_map_in, r_map_in) = pb.unbounded();
    let (s_prior, r_prior) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_sel_out, vec![s_map_in, s_prior]));

    // fold: next = max(state, input1); st_from_input=1 (the real operand
    // drives stop tokens), mirroring visit_scan's first-fold convention.
    let (s_next_raw, r_next_raw) = pb.unbounded();
    pb.add_child(BinaryMap::new_with_st_from_input(max_fn, None, Some(1), r_map_in, r_in1, s_next_raw));

    // Broadcast(loop_value) -> [feedback, next tap], as in visit_scan.
    let (s_next, r_next) = pb.unbounded();
    pb.add_child(Broadcast::new(vec![true, true], r_next_raw, vec![s_fb, s_next]));

    let got_prior = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let got_next = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    pb.add_child(Collector::new(r_prior, got_prior.clone()));
    pb.add_child(Collector::new(r_next, got_next.clone()));

    let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
    let _ = initialized.run(RunOptions::default());

    let unpack = |v: Vec<Message>| -> Vec<f32> {
        assert!(matches!(v.last(), Some(Message::End)), "expected trailing End, got {v:?}");
        v[..v.len() - 1]
            .iter()
            .map(|m| match m {
                Message::Tile(t) => to_f32(t.tile),
                other => panic!("expected Tile, got {other:?}"),
            })
            .collect()
    };
    let prior = unpack(got_prior.lock().unwrap().clone());
    let next = unpack(got_next.lock().unwrap().clone());
    (prior, next)
}

/// S=2 contexts on the interleaved 2-physical tile stream: both taps match the
/// per-physical-tile reference exactly. This is the minimal numeric oracle for
/// the multi-physical tile `Scan` fix.
#[test]
fn multi_physical_tile_scan_with_contexts_computes_correct_numbers() {
    let (prior, next) = run_scan_loop(2);
    let want_next = reference_next();
    let want_prior = reference_prior();
    assert_eq!(next.len(), want_next.len(), "next: {next:?}");
    assert_eq!(prior.len(), want_prior.len(), "prior: {prior:?}");
    for (i, (&g, &w)) in next.iter().zip(want_next.iter()).enumerate() {
        assert!((g - w).abs() < 1e-6, "next[{i}] = {g}, want {w}; full: {next:?}");
    }
    for (i, (&g, &w)) in prior.iter().zip(want_prior.iter()).enumerate() {
        assert!(
            (g - w).abs() < 1e-6 || (g.is_infinite() && w.is_infinite() && g.signum() == w.signum()),
            "prior[{i}] = {g}, want {w}; full: {prior:?}"
        );
    }
}

/// Same stream through a SINGLE-context `Select` (the pre-fix behaviour):
/// the output drains fully -- same message count -- but the values are
/// WRONG, because consecutive arrivals belong to different physical tiles and
/// the single chain feeds physical tile A's accumulator into physical tile B's
/// recurrence. Asserted wrong on purpose: empirical proof that (a) the §5
/// bug is real and (b) this oracle can detect it. If this test ever FAILS,
/// single-context chaining somehow produced the right numbers and the
/// design doc's premise needs re-examining.
#[test]
fn multi_physical_tile_scan_single_context_drains_but_computes_wrong_numbers() {
    let (_prior, next) = run_scan_loop(1);
    let want_next = reference_next();
    assert_eq!(
        next.len(),
        want_next.len(),
        "the bug does NOT change message counts -- it must drain fully; got {next:?}"
    );
    let all_match = next
        .iter()
        .zip(want_next.iter())
        .all(|(&g, &w)| (g - w).abs() < 1e-6);
    assert!(
        !all_match,
        "single-context Select unexpectedly produced the correct per-physical-tile \
         numbers on an interleaved stream: got {next:?}"
    );
}
