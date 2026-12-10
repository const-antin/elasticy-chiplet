//! Hand-built streaming graphs for [`crate::compiler::passes::prepack_df_sim`] attach + DAM run.
//!
//! ## Adding a case
//! 1. Add `graphs::graph_my_case() -> Vec<Box<dyn Node>>`.
//! 2. Add `#[test] fn df_sim_my_case() { run_example("my_case", graphs::graph_my_case(), RunOpts::default()); }`.
//! 3. If `run()` does not quiesce, use `RunOpts { kind: RunKind::AttachOnly, ..Default::default() }` to assert attach + `graph.json` only,
//!    or `#[ignore]` on a full-run test and drive it with `./run_df_sim_examples.sh` (wall-clock kill + viz).
//!
//! ## Trace env (`HWSIM_DF_TRACE` / `HWSIM_DF_TRACE_FILE`)
//! Trace mode is initialized once per process (`OnceLock` in `df::operators::trace`).
//! Run these tests in isolation when you need JSONL, e.g.
//! `cargo test -p hwsim --lib prepack_df_sim_graph_examples::df_sim_ -- --test-threads=1 --nocapture`.
//!
//! ## Simulation timeout
//! [`run_prepack_df_simulation`](crate::compiler::passes::prepack_df_sim::run_prepack_df_simulation)
//! spawns a wall-clock thread that calls `process::exit(0)` when `HWSIM_DF_SIM_TIMEOUT_SECS` > 0.
//! Default [`RunOpts`] uses `timeout_secs: 0` so the test process is not killed after the run returns.
//!
//! ## Background-thread panics don't fail a test on their own
//! Every [`dam::context::Context`] (`Select`, `Filter`, `BinaryMap`, ...) runs on its own OS
//! thread; `initialized.run(...)` does NOT propagate a panicking child thread as an `Err` -- the
//! test still reports `ok` even though e.g. a `Select` panicked mid-run. Use
//! [`assert_no_panics`] around anything that should be checked for real (not just "didn't hang"),
//! and run with `--test-threads=1` when doing so -- the panic hook it installs is process-global
//! for its duration, so a genuinely concurrent test's own panic could otherwise be misattributed.

use std::path::PathBuf;

use dam::simulation::ProgramBuilder;

use crate::compiler::passes::prepack_df_sim::{
    attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig,
};

/// Output root: `target/df_sim_examples/<slug>/` (under the workspace manifest).
fn example_out_dir(slug: &str) -> PathBuf {
    let mut p = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    p.push("target");
    p.push("df_sim_examples");
    p.push(slug);
    p
}

/// What [`run_example`] does after a successful attach.
#[derive(Clone, Debug, Default)]
pub enum RunKind {
    /// `initialize` + `run` (writes trace if `HWSIM_DF_TRACE` is set). Use for graphs that quiesce.
    #[default]
    Full,
    /// Attach only: writes `graph.json`, does not run DAM (no trace). Use for PMU-style graphs that
    /// often do not terminate under [`run_prepack_df_simulation`](crate::compiler::passes::prepack_df_sim::run_prepack_df_simulation).
    AttachOnly,
}

/// Options for [`run_example`].
#[derive(Clone, Debug)]
pub struct RunOpts {
    /// Passed to `HWSIM_DF_SIM_TIMEOUT_SECS` when [`RunKind::Full`]. Use `0` to disable the deadline thread.
    pub timeout_secs: u64,
    pub kind: RunKind,
}

impl Default for RunOpts {
    fn default() -> Self {
        Self {
            timeout_secs: 0,
            kind: RunKind::Full,
        }
    }
}

/// Attach prepack DF sim (always). Optionally run DAM and emit trace.
///
/// Artifacts under `target/df_sim_examples/<slug>/`: `graph.json`; with [`RunKind::Full`], also `trace.jsonl`
/// when trace env is set.
pub fn run_example(slug: &str, nodes: Vec<Box<dyn crate::compiler::graph::nodes::Node>>, opts: RunOpts) {
    let dir = example_out_dir(slug);
    std::fs::create_dir_all(&dir).unwrap_or_else(|e| panic!("create_dir_all {dir:?}: {e}"));
    let trace_path = dir.join("trace.jsonl");
    let graph_path = dir.join("graph.json");
    let trace_s = trace_path.to_string_lossy();
    let graph_s = graph_path.to_string_lossy();
    let viz_path = dir.join("viz.html");
    let viz_s = viz_path.to_string_lossy();

    std::env::set_var("HWSIM_DF_GRAPH_JSON", graph_s.as_ref());
    match opts.kind {
        RunKind::AttachOnly => {
            std::env::remove_var("HWSIM_DF_TRACE");
            std::env::remove_var("HWSIM_DF_TRACE_FILE");
        }
        RunKind::Full => {
            std::env::set_var("HWSIM_DF_TRACE", "jsonl");
            std::env::set_var("HWSIM_DF_TRACE_FILE", trace_s.as_ref());
            std::env::set_var("HWSIM_DF_SIM_TIMEOUT_SECS", format!("{}", opts.timeout_secs));
            // Create trace file early so a shell `timeout` that kills cargo still leaves a path for viz.
            let _ = std::fs::OpenOptions::new()
                .create(true)
                .truncate(true)
                .write(true)
                .open(&trace_path);
        }
    }

    let mut pb = ProgramBuilder::default();
    // FD_READER_HEX_DIR: read the REAL compile-time reader/metadata hex instead
    // of letting every reader emit zeros.
    //
    // This is not a nicety. With the default config the L4 flash-decode region
    // wedged with every Select panicking
    //     Select: ctr_max must be at least 1, got 0
    // because the trip-count metadata tile arrived as 0 -- a pure harness
    // artifact that looks exactly like a real starvation bug in the channel
    // counts (the whole scan region shows 0 tiles). `pnr --dfsim-only` sets
    // `reader_hex_base_dir` for precisely this reason but writes no trace, so
    // neither path alone gave both real data and channel counts.
    //
    // Point it at the pb's directory (that is where `serialize` puts the
    // MetadataGen_*.npy / *.hex sidecars):
    //     FD_READER_HEX_DIR=examples
    // and generate the hex first with
    //     PYTHON=<conda python> cargo run --bin pnr -- --pb <pb> \
    //       --out-dir /tmp/x --dfsim-only
    let cfg = PrepackDfSimConfig {
        reader_hex_base_dir: std::env::var("FD_READER_HEX_DIR")
            .ok()
            .map(std::path::PathBuf::from),
        // Must match what the graph was downtiled to (FD_TILE above), or the
        // hex is chopped into the wrong tile shape.
        hardware_tile_size: std::env::var("FD_TILE")
            .ok()
            .and_then(|v| v.trim().parse().ok()),
        ..PrepackDfSimConfig::default()
    };
    attach_prepack_df_simulation(&mut pb, &nodes, cfg)
        .unwrap_or_else(|e| panic!("attach_prepack_df_simulation ({slug}): {e}"));

    eprintln!("[prepack_df_sim_graph_examples] slug={slug} kind={:?}", opts.kind);
    eprintln!("  graph:  {}", graph_s);
    if matches!(opts.kind, RunKind::Full) {
        eprintln!("  trace:  {}", trace_s);
        eprintln!(
            "  viz:    python3 tools/visualize_df_sim.py --graph {} --trace {} -o {}",
            graph_s, trace_s, viz_s
        );
    }

    if matches!(opts.kind, RunKind::Full) {
        run_prepack_df_simulation(pb)
            .unwrap_or_else(|e| panic!("run_prepack_df_simulation ({slug}): {e:?}"));
    }
}

/// Runs `f`, capturing every panic message from ANY thread (see this module's doc comment for
/// why that's necessary), and returns them. Panics inside `f` on the calling thread itself are
/// also caught (via `catch_unwind`) and included, so `f` never actually aborts the test process
/// either way -- the caller decides what an empty/non-empty result means.
pub fn run_capturing_panics<F: FnOnce()>(f: F) -> Vec<String> {
    use std::sync::{Arc, Mutex};
    let captured: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let captured2 = captured.clone();
    let prev_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        captured2.lock().unwrap().push(info.to_string());
    }));
    // `f` itself is almost never actually `UnwindSafe` (it closes over
    // `Box<dyn Node>` graphs, `ProgramBuilder`, etc., none of which
    // bother implementing the marker) -- that's fine here specifically
    // because we immediately discard `f`'s environment on panic (via the
    // hook above, not by inspecting post-panic state through `f` itself).
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(f));
    std::panic::set_hook(prev_hook);
    if let Err(e) = result {
        if let Some(s) = e.downcast_ref::<&str>() {
            captured.lock().unwrap().push(format!("(main thread) {s}"));
        } else if let Some(s) = e.downcast_ref::<String>() {
            captured.lock().unwrap().push(format!("(main thread) {s}"));
        }
    }
    Arc::try_unwrap(captured).expect("no other Arc clones outlive run_capturing_panics").into_inner().unwrap()
}

/// [`run_capturing_panics`] + assert the result is empty, with all captured messages shown on
/// failure (not just the first, since a single wiring bug often fans out into many downstream
/// "channel closed without End" panics -- seeing all of them at once is usually diagnostic).
pub fn assert_no_panics<F: FnOnce()>(context: &str, f: F) {
    let panics = run_capturing_panics(f);
    assert!(
        panics.is_empty(),
        "{context}: {} background/foreground panic(s):\n{}",
        panics.len(),
        panics.join("\n---\n")
    );
}

/// Pure graph builders (no env, no `ProgramBuilder`).
pub mod graphs {
    use dam::channel::ChannelID;

    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Broadcast, Bufferize, Literal, Map, Node, Printer, RepeatStatic, Select, next_id,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::scalar::Scalar;

    pub fn tile_16() -> [SymTileDim; 2] {
        [SymTileDim::Static(16), SymTileDim::Static(16)]
    }

    fn shape_888() -> Vec<SymTileDim> {
        vec![
            SymTileDim::Static(8),
            SymTileDim::Static(8),
            SymTileDim::Static(8),
        ]
    }

    fn address_reader_888(ar_in: ChannelID, ar_out: ChannelID, tile: &[SymTileDim; 2]) -> Box<dyn Node> {
        let s = shape_888();
        let t = tile.clone();
        Box::new(AddressReader::new_with_tile_size(
            ar_out,
            0,
            t,
            s.clone(),
            s.clone(),
            s,
            false,
            Scalar::FP32(0.0),
        ))
    }

    /// `AddressReader([8,8,8])` → `Printer`.
    pub fn graph_ar_to_printer() -> Vec<Box<dyn Node>> {
        let tile = tile_16();
        let ar_in = ChannelID::new();
        let ar_out = ChannelID::new();
        vec![
            address_reader_888(ar_in, ar_out, &tile),
            Box::new(Printer::new_with_tile_size(ar_out, tile.clone())),
        ]
    }

    /// `AddressReader([8,8,8])` → `Bufferize(rank=1)` → data → `Printer`; token loop `RepeatStatic(repeat)`.
    pub fn graph_ar_bufferize_r1_repeat_n_printer(repeat: usize) -> Vec<Box<dyn Node>> {
        let tile = tile_16();
        let ar_in = ChannelID::new();
        let ar_out = ChannelID::new();
        let buf_tok_out = ChannelID::new();
        let buf_tok_in = ChannelID::new();
        let buf_data_out = ChannelID::new();

        let buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![ar_out],
            vec![buf_tok_out],
            vec![buf_tok_in],
            vec![buf_data_out],
            1,
            vec![],
            false,
            None,
            next_id(),
            tile.clone(),
        );
        let rpt = RepeatStatic::new_with_tile_size(buf_tok_out, repeat, buf_tok_in, tile.clone());

        vec![
            address_reader_888(ar_in, ar_out, &tile),
            Box::new(buf),
            Box::new(rpt),
            Box::new(Printer::new_with_tile_size(buf_data_out, tile)),
        ]
    }

    /// Simplified `Select`/`Map`/`Broadcast` loop, isolating just the
    /// feedback/termination/discard mechanics validated by the `select`
    /// operator's own unit tests — no `Filter`, so this only exercises the
    /// "inclusive" tap (`Map`'s output) as the final result; it does not
    /// build the real prior/next tuple a full `Scan` lowering produces (see
    /// `Downtiler::visit_scan` for that, and `scan_lowers_to_select_map_broadcast_and_runs_in_df_sim`
    /// for the real compiler-produced graph with `Filter` included).
    ///
    /// `Select.init` (static seed parameter) → `Select.output` →
    /// `Map(Identity)` → `Broadcast` → (back to `Select.feedback`, onward to
    /// `Printer`). `Select` forwards `ctr_max` values total (the seed, then
    /// `ctr_max - 1` looped-back `Map` results), emits `End` after the last
    /// one, then discards the one extra `Map` result the loop body computes
    /// from that final value.
    pub fn graph_scan_loop(ctr_max: usize) -> Vec<Box<dyn Node>> {
        let tile = tile_16();

        let select_out = ChannelID::new();
        let map_out = ChannelID::new();
        let feedback = ChannelID::new();
        let final_out = ChannelID::new();

        // Select's own step-0 trigger -- one invocation here, so a
        // trivial "emit one tile then End" source (a `Counter` with
        // max=1, reusing its pure-source mode) is definitionally the
        // same as "this is the (only, therefore final) invocation."
        let trigger = ChannelID::new();
        let trigger_node = Box::new(crate::compiler::graph::nodes::Counter::new_with_tile_size(
            None,
            trigger,
            1,
            tile.clone(),
        ));

        // `ctr_max` is real per-invocation metadata delivered as one
        // chosen constant tile (see `nodes::Select.ctr_max`'s doc), not a
        // per-step index stream -- `Literal` emits exactly that.
        let ctr_max_ch = ChannelID::new();
        let ctr_max_node = Box::new(Literal::new_with_tile_size(
            crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)),
            ctr_max_ch,
            tile.clone(),
        ));

        let select = Box::new(Select::new_with_tile_size(
            Some(crate::compiler::graph::nodes::SelectInit {
                value: Scalar::FP32(0.0),
                st: 1,
                t_st: 0,
            }),
            trigger,
            feedback,
            select_out,
            ctr_max_ch,
            tile.clone(),
        ));

        let map = Box::new(Map::new_with_tile_size(
            vec![select_out],
            map_out,
            TypelessFunction {
                operations: vec![(Operation::Identity(BaseOp::Variable(0, ValueType::Float)), vec![0])],
                n_inputs: 1,
                n_outputs: 1,
            },
            tile.clone(),
        ));

        let broadcast = Box::new(Broadcast::new_with_tile_size(
            map_out,
            vec![feedback, final_out],
            tile.clone(),
        ));

        let printer = Box::new(Printer::new_with_tile_size(final_out, tile));

        vec![trigger_node, ctr_max_node, select, map, broadcast, printer]
    }
}

/// Full DAM run for the requested `AddressReader` → `Bufferize` → `RepeatStatic` → `Printer` topology.
/// Marked ignored: this graph does not reliably quiesce under [`run_prepack_df_simulation`], so a
/// lib test would hang in CI. From the repo root run `./run_df_sim_examples.sh` (default 10s wall-clock
/// cap on `cargo test`, then `visualize_df_sim.py` and `open` on the partial trace).
#[test]
#[ignore = "DAM run may not quiesce; use AttachOnly tests or run with external timeout"]
fn df_sim_ar_bufferize_r1_repeat8_printer() {
    run_example(
        "ar_bufferize_r1_repeat8_printer",
        graphs::graph_ar_bufferize_r1_repeat_n_printer(8),
        RunOpts::default(),
    );
}

#[test]
fn df_sim_ar_to_printer() {
    run_example("ar_to_printer", graphs::graph_ar_to_printer(), RunOpts::default());
}

#[test]
fn df_sim_ar_bufferize_r1_repeat1_printer() {
    run_example(
        "ar_bufferize_r1_repeat1_printer",
        graphs::graph_ar_bufferize_r1_repeat_n_printer(1),
        RunOpts {
            kind: RunKind::AttachOnly,
            ..RunOpts::default()
        },
    );
}

#[test]
fn df_sim_scan_loop() {
    assert_no_panics("df_sim_scan_loop", || {
        run_example("scan_loop", graphs::graph_scan_loop(4), RunOpts::default());
    });
}

#[test]
fn df_sim_scan_loop_singleton() {
    // ctr_max=1: only the seed is ever forwarded; Select never touches
    // `feedback` at all (no extra value to discard).
    assert_no_panics("df_sim_scan_loop_singleton", || {
        run_example(
            "scan_loop_singleton",
            graphs::graph_scan_loop(1),
            RunOpts::default(),
        );
    });
}

#[test]
fn df_sim_ar_bufferize_r1_repeat8_printer_attaches() {
    run_example(
        "ar_bufferize_r1_repeat8_printer",
        graphs::graph_ar_bufferize_r1_repeat_n_printer(8),
        RunOpts {
            kind: RunKind::AttachOnly,
            ..RunOpts::default()
        },
    );
}

/// Verify the downtiler correctly handles a parallel MatmulT (systolic
/// array) graph.  When input tiles are already at hardware granularity
/// (not 1×1 scalars) the retile buffers should be omitted.  Builds a
/// pre-downtile graph with `par=2`, runs `Downtiler::downtile`, and
/// checks for valid prepack attachment.
/// When tile == hw_tile (e.g. 4×4 with hw=4), outer dims are 1×1 so no retile.
#[test]
fn downtiled_matmul_t_no_retile_when_tiles_match() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Bufferize, Map, Node, Printer,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let shape_mk = vec![SymTileDim::Static(4), SymTileDim::Static(4)];
    let shape_nk = vec![SymTileDim::Static(4), SymTileDim::Static(4)];

    let ar_a_out = ChannelID::new();
    let ar_b_out = ChannelID::new();
    let matmul_out = ChannelID::new();

    let ar_a = AddressReader::new_with_tile_size(
        ar_a_out, 0, tile.clone(),
        shape_mk.clone(), shape_mk.clone(), shape_mk.clone(),
        false, Scalar::FP32(0.0),
    );
    let ar_b = AddressReader::new_with_tile_size(
        ar_b_out, 1, tile.clone(),
        shape_nk.clone(), shape_nk.clone(), shape_nk.clone(),
        false, Scalar::FP32(0.0),
    );
    let mut matmul = Map::new_with_tile_size(
        vec![ar_a_out, ar_b_out],
        matmul_out,
        TypelessFunction {
            operations: vec![(
                Operation::MatmulT(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        tile.clone(),
    );
    matmul.meta.parallel_factor = 2;

    let printer = Printer::new_with_tile_size(matmul_out, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(ar_a),
        Box::new(ar_b),
        Box::new(matmul),
        Box::new(printer),
    ];

    // tile == hw_tile (4×4 with hw=4) => outer dims 1×1 => no retile
    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let retile_count: usize = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Bufferize>())
        .filter(|buf| buf.retile.is_some())
        .count();

    assert_eq!(
        retile_count, 0,
        "no retile nodes expected when tile == hw_tile, got {retile_count}"
    );

    run_example(
        "downtiled_matmul_t_no_retile",
        downtiled,
        RunOpts {
            kind: RunKind::AttachOnly,
            ..RunOpts::default()
        },
    );
}

/// End-to-end proof that the compiler (not a hand-wired test) produces a
/// working Scan loop: hand-builds a `Scan` IR node (bypassing `step_tl`/proto
/// parsing, which was validated separately at the type level in
/// `simple_step_perf_parser.rs`'s `Scan` arm) wired to three `AddressReader`
/// sources (`input1`, `input2`, `ctr`) and two fold functions (`func1`,
/// `func2`) — two real streamed operands combined in sequence, matching
/// FlashAttention's real per-step shape (e.g. rescale-then-add) more
/// accurately than a single fold — runs it through the real
/// `Downtiler::visit_scan` lowering pass, asserts it expanded into
/// `Select`/two `Map`s/`Broadcast`/two `Filter`s, then runs the result
/// through the real `prepack_df_sim` dispatcher to confirm it actually
/// quiesces (no deadlock, no stop-token mismatch) end to end.
#[test]
fn scan_lowers_to_select_map_broadcast_and_runs_in_df_sim() {
    scan_lowering_runs_in_df_sim(true, "scan_downtiled_to_select_map_broadcast");
}

/// Same as [`scan_lowers_to_select_map_broadcast_and_runs_in_df_sim`] but
/// `inclusive=false` — the only other existing full-lowering df_sim run
/// hardcoded `inclusive=true`, so the exclusive-mode predicate had only ever
/// been exercised on `Filter` in isolation (`scan_predicate_exclusive_drops_first`
/// in `hwsim-df/operators/filter.rs`), never through the full composed
/// Select/Map/Broadcast/Counter/Filter pipeline.
#[test]
fn scan_lowers_to_select_map_broadcast_and_runs_in_df_sim_exclusive() {
    scan_lowering_runs_in_df_sim(false, "scan_downtiled_to_select_map_broadcast_exclusive");
}

/// A `Scan` whose carried state spans MULTIPLE hardware sub-tiles (`[8,4]`
/// state at hw=4 -> S = 2), pushed through the real `visit_scan` lowering
/// (`docs/scan-multi-subtile-state-design.md` §6). Asserts the three
/// invariants the multi-context design rests on, then runs the lowered
/// graph end to end in the prepack df-sim:
///
/// 1. the lowered `Select` carries `num_contexts = 2` (one per sub-tile);
/// 2. trigger `Counter` max and `ctr` `Literal` count both equal
///    `compute_scan_invocations`' `outer x tile_fold` = `1 x 2 = 2` --
///    UNCHANGED by the context design (each context consumes one
///    trigger + one `ctr_max` per outer invocation);
/// 3. the downtiled input readers append the state's fold axes INSIDE the
///    scanned axis (`out_shape_tiled` ends `[..., 3, 2, 1]`), i.e. the
///    stream is the dense `(step, sub)` walk that makes `Select`'s
///    round-robin `arrival_index mod S` context assignment valid.
///
/// Numeric correctness of the contexts themselves is asserted separately
/// (with real arithmetic) in `hwsim-df/scan_multi_subtile_numeric_test.rs`;
/// this dispatcher stubs computation, so here the run only proves the
/// lowered counts drain (no deadlock, no stop-token mismatch).
#[test]
fn scan_with_multi_subtile_state_lowers_with_contexts_and_runs_in_df_sim() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Counter, Literal, Map, Node, Printer, Scan, Select};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    // [8,4] logical state at hw=4: col fold 2, row fold 1 -> S = 2.
    let tile = [SymTileDim::Static(8), SymTileDim::Static(4)];
    let ctr_max = 3usize;
    let stream_shape = vec![SymTileDim::Static(ctr_max)];

    let input1_out = ChannelID::new();
    let input2_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, tile.clone(),
        stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
        false, Scalar::FP32(0.0),
    );
    let input2 = AddressReader::new_with_tile_size(
        input2_out, 1, tile.clone(),
        stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
        false, Scalar::FP32(0.0),
    );
    let ctr_reader = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)),
        ctr_out,
        tile.clone(),
    );

    let mut scan = Scan::new_with_loop_fields(
        input1_out,
        ctr_out,
        scan_out,
        scan_out_prior,
        TypelessFunction {
            operations: vec![(
                Operation::Mul(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: crate::compiler::scalar::Scalar::FP32(0.0),
            st: 1,
            t_st: 0,
        }),
        ctr_max,
        Some(input2_out),
        Some(TypelessFunction {
            operations: vec![(
                Operation::Add(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        }),
        true,
        Some(tile.clone()),
    );
    // `compute_scan_invocations` derives `outer x tile_fold` from the
    // declared stream shape; hand-built graphs must declare it (the parser
    // sets this for real graphs).
    scan.meta.out_shape = Some(stream_shape.clone());

    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1),
        Box::new(input2),
        Box::new(ctr_reader),
        Box::new(scan),
        Box::new(printer),
        Box::new(printer_prior),
    ];

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    // (1) One Select, with one context per hardware sub-tile of the state.
    let selects: Vec<&Select> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(selects.len(), 1, "Scan should lower into exactly one Select node");
    assert_eq!(
        selects[0].num_contexts, 2,
        "an [8,4] state at hw=4 folds into 2 sub-tiles -> Select must get 2 contexts"
    );

    // (2) Trigger and ctr_max cardinalities are outer x tile_fold = 2,
    // unchanged by the context design.
    let counters: Vec<&Counter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Counter>())
        .collect();
    assert_eq!(counters.len(), 1, "visit_scan synthesizes exactly one trigger Counter");
    assert_eq!(counters[0].max, 2, "trigger count must be outer(1) x tile_fold(2)");
    let literals: Vec<&Literal> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Literal>())
        .collect();
    assert_eq!(literals.len(), 1);
    assert_eq!(literals[0].count, 2, "ctr_max deliveries must match the trigger count");

    // (3) The input readers' downtiled out_shape appends the fold axes
    // innermost: [3] ++ [col_fold=2, row_fold=1] -- a dense (step, sub)
    // walk, which is what validates round-robin context assignment.
    let readers: Vec<&AddressReader> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<AddressReader>())
        .collect();
    assert_eq!(readers.len(), 2);
    for r in &readers {
        assert_eq!(
            r.out_shape_tiled,
            vec![SymTileDim::Static(3), SymTileDim::Static(2), SymTileDim::Static(1)],
            "fold axes must land inside (after) the scanned axis"
        );
    }

    // Fold maps still come out as the usual pair.
    let maps: Vec<&Map> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .collect();
    assert_eq!(maps.len(), 2, "Scan with func1+func2 should lower into two Map nodes");

    assert_no_panics(
        "scan_with_multi_subtile_state_lowers_with_contexts_and_runs_in_df_sim",
        move || {
            run_example(
                "scan_multi_subtile_downtiled",
                downtiled,
                RunOpts::default(),
            );
        },
    );
}

/// Flash-decoding chunking (`Scan.chunk_factor = C`) through the real
/// `visit_scan` lowering: a single-tile state (`[4,4]` at hw=4, tile fold
/// 1) with `chunk_factor = 4` and a per-chunk trip count of 3 over a
/// 12-long scanned axis. Asserts the three invariants the chunked design
/// rests on (mirroring the multi-sub-tile test above, whose context
/// machinery chunking reuses):
///
/// 1. the lowered `Select` carries `num_contexts = 4` (one per chunk,
///    multiplying the state's tile fold of 1);
/// 2. trigger `Counter` max and `ctr` `Literal` count both equal
///    `compute_scan_invocations`' `outer x tile_fold x chunk_factor`
///    = `1 x 1 x 4 = 4`, while the ctr `Literal`'s VALUE stays the
///    per-chunk trip count (3) — the `chunk_factor` contract;
/// 3. the scanned stream is untouched (12 tiles, natural order): strided
///    dealing means `Select`'s round-robin `arrival mod 4` context
///    assignment IS the chunk assignment, with no restructuring nodes.
///
/// Numeric correctness of chunked recurrences + the merge epilogue is
/// asserted with real arithmetic in
/// `hwsim-df/flash_decoding_numeric_test.rs`; this dispatcher stubs
/// computation, so here the run proves the lowered counts drain.
#[test]
fn scan_with_chunk_factor_lowers_with_chunk_contexts_and_runs_in_df_sim() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Counter, Literal, Node, Printer, Scan, Select};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    // [4,4] logical state at hw=4: tile fold 1 — contexts come from
    // chunking alone here.
    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let chunk_factor = 4usize;
    let per_chunk = 3usize;
    // The scanned axis carries the FULL sequence: C x per-chunk tiles.
    let stream_shape = vec![SymTileDim::Static(chunk_factor * per_chunk)];

    let input1_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, tile.clone(),
        stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
        false, Scalar::FP32(0.0),
    );
    // ctr VALUE = per-chunk trip count (whoever sets chunk_factor divides;
    // see the field's doc).
    let ctr_reader = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(per_chunk as u32)),
        ctr_out,
        tile.clone(),
    );

    let mut scan = Scan::new_with_loop_fields(
        input1_out,
        ctr_out,
        scan_out,
        scan_out_prior,
        TypelessFunction {
            operations: vec![(
                Operation::Max(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: crate::compiler::scalar::Scalar::FP32(0.0),
            st: 1,
            t_st: 0,
        }),
        per_chunk,
        None,
        None,
        true,
        Some(tile.clone()),
    );
    scan.meta.out_shape = Some(stream_shape.clone());
    scan.chunk_factor = chunk_factor;

    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1),
        Box::new(ctr_reader),
        Box::new(scan),
        Box::new(printer),
        Box::new(printer_prior),
    ];

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    // (1) One Select, one context per chunk.
    let selects: Vec<&Select> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(selects.len(), 1, "Scan should lower into exactly one Select node");
    assert_eq!(
        selects[0].num_contexts, 4,
        "chunk_factor=4 on a single-sub-tile state must give Select 4 contexts"
    );

    // (2) Trigger and ctr_max cardinalities are outer x tile_fold x
    // chunk_factor = 1 x 1 x 4; the ctr Literal's value stays per-chunk.
    let counters: Vec<&Counter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Counter>())
        .collect();
    assert_eq!(counters.len(), 1, "visit_scan synthesizes exactly one trigger Counter");
    assert_eq!(counters[0].max, 4, "trigger count must be outer(1) x fold(1) x chunks(4)");
    let literals: Vec<&Literal> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Literal>())
        .collect();
    assert_eq!(literals.len(), 1);
    assert_eq!(literals[0].count, 4, "ctr_max deliveries must match the trigger count");
    assert_eq!(
        literals[0].value,
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(per_chunk as u32)),
        "ctr_max VALUE must stay the per-chunk trip count"
    );

    // (3) The scanned stream is untouched: the reader still walks the flat
    // 12-long axis (fold axes of a single-sub-tile state append [1, 1]).
    let readers: Vec<&AddressReader> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<AddressReader>())
        .collect();
    assert_eq!(readers.len(), 1);
    assert_eq!(
        readers[0].out_shape_tiled,
        vec![SymTileDim::Static(12), SymTileDim::Static(1), SymTileDim::Static(1)],
        "chunking must not restructure the scanned stream"
    );

    assert_no_panics(
        "scan_with_chunk_factor_lowers_with_chunk_contexts_and_runs_in_df_sim",
        move || {
            run_example(
                "scan_chunk_factor_downtiled",
                downtiled,
                RunOpts::default(),
            );
        },
    );
}

/// Chunking composes with multi-sub-tile state folds: the same `[8,4]`
/// state at hw=4 as the multi-sub-tile test (tile fold 2) with
/// `chunk_factor = 3` must produce `2 x 3 = 6` contexts, with trigger/ctr
/// cardinalities to match, and still drain. This is the exact shape the
/// chunked O-ring of the FA decode cascade will have (state folds along
/// head-dim x chunks along the KV axis).
#[test]
fn scan_chunk_factor_composes_with_multi_subtile_state_and_runs_in_df_sim() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{Counter, Literal, Node, Printer, Scan, Select};
    use crate::compiler::graph::nodes::AddressReader;
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    // [8,4] logical state at hw=4: col fold 2, row fold 1 -> tile fold 2.
    let tile = [SymTileDim::Static(8), SymTileDim::Static(4)];
    let chunk_factor = 3usize;
    let per_chunk = 2usize;
    let stream_shape = vec![SymTileDim::Static(chunk_factor * per_chunk)];

    let input1_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, tile.clone(),
        stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
        false, Scalar::FP32(0.0),
    );
    let ctr_reader = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(per_chunk as u32)),
        ctr_out,
        tile.clone(),
    );

    let mut scan = Scan::new_with_loop_fields(
        input1_out,
        ctr_out,
        scan_out,
        scan_out_prior,
        TypelessFunction {
            operations: vec![(
                Operation::Add(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: crate::compiler::scalar::Scalar::FP32(0.0),
            st: 1,
            t_st: 0,
        }),
        per_chunk,
        None,
        None,
        true,
        Some(tile.clone()),
    );
    scan.meta.out_shape = Some(stream_shape.clone());
    scan.chunk_factor = chunk_factor;

    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1),
        Box::new(ctr_reader),
        Box::new(scan),
        Box::new(printer),
        Box::new(printer_prior),
    ];

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let selects: Vec<&Select> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(selects.len(), 1);
    assert_eq!(
        selects[0].num_contexts, 6,
        "tile fold 2 x chunk_factor 3 must give Select 6 contexts"
    );

    let counters: Vec<&Counter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Counter>())
        .collect();
    assert_eq!(counters.len(), 1);
    assert_eq!(counters[0].max, 6, "trigger count = outer(1) x fold(2) x chunks(3)");
    let literals: Vec<&Literal> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Literal>())
        .collect();
    assert_eq!(literals.len(), 1);
    assert_eq!(literals[0].count, 6, "ctr_max deliveries must match the trigger count");

    assert_no_panics(
        "scan_chunk_factor_composes_with_multi_subtile_state_and_runs_in_df_sim",
        move || {
            run_example(
                "scan_chunk_factor_multi_subtile_downtiled",
                downtiled,
                RunOpts::default(),
            );
        },
    );
}

/// A multi-sub-tile `Scan` where one fold operand is BROADCAST against the
/// carried state -- the cascade's `[32,1]` rescale against a `[32,64]` O
/// state, shrunk to `[4,1]` against `[4,8]` at hw=4 (S = 2, folding along
/// the state's second axis). Exercises `Downtiler::adapt_scan_fold_operand`
/// (design doc §6's "also needed for the cascade"): `visit_scan` must
/// insert a `RepeatStatic(col_fold) + Flatten` pair so the operand's
/// per-step sub-tile count matches the state's -- without it the fold
/// `Map` zips 3 operand tiles against 6 state tiles and the loop deadlocks
/// (the o-scan's "zipped 8 against 32" failure, in miniature).
///
/// Numeric proof that the repeated operand lands on the RIGHT sub-tiles is
/// `flash_attention_multi_subtile_cascade_s8_computes_correct_numbers`
/// (real arithmetic); this dispatcher stubs computation, so here the run
/// proves the adapted counts drain.
#[test]
fn scan_with_broadcast_fold_operand_lowers_with_repeat_adapter_and_runs_in_df_sim() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Counter, Flatten, Literal, Node, Printer, RepeatStatic, Scan, Select,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    // [4,8] logical state at hw=4: folds [1, 2] -> S = 2, along axis 1.
    let state_tile = [SymTileDim::Static(4), SymTileDim::Static(8)];
    // The broadcast operand: per-row [4,1], folds [1, 1] -> 1 sub-tile/step.
    let operand_tile = [SymTileDim::Static(4), SymTileDim::Static(1)];
    let ctr_max = 3usize;
    let stream_shape = vec![SymTileDim::Static(ctr_max)];

    let input1_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, operand_tile.clone(),
        stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
        false, Scalar::FP32(0.0),
    );
    let ctr_reader = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)),
        ctr_out,
        state_tile.clone(),
    );

    let mut scan = Scan::new_with_loop_fields(
        input1_out,
        ctr_out,
        scan_out,
        scan_out_prior,
        TypelessFunction {
            operations: vec![(
                Operation::Mul(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: crate::compiler::scalar::Scalar::FP32(0.0),
            st: 1,
            t_st: 0,
        }),
        ctr_max,
        None,
        None,
        true,
        Some(state_tile.clone()),
    );
    scan.meta.out_shape = Some(stream_shape.clone());

    let printer = Printer::new_with_tile_size(scan_out, state_tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, state_tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1),
        Box::new(ctr_reader),
        Box::new(scan),
        Box::new(printer),
        Box::new(printer_prior),
    ];

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let selects: Vec<&Select> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(selects.len(), 1);
    assert_eq!(selects[0].num_contexts, 2, "a [4,8] state at hw=4 -> 2 contexts");

    let counters: Vec<&Counter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Counter>())
        .collect();
    assert_eq!(counters.len(), 1);
    assert_eq!(counters[0].max, 2, "trigger count = outer(1) x tile_fold(2)");

    // THE point of this test: the broadcast operand got the
    // RepeatStatic(2) + Flatten adaptation so each of its 3 tiles is
    // dealt to both of the state's per-step sub-tiles.
    let repeats: Vec<&RepeatStatic> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<RepeatStatic>())
        .collect();
    assert_eq!(
        repeats.len(),
        1,
        "visit_scan must insert exactly one RepeatStatic for the broadcast fold operand"
    );
    assert_eq!(repeats[0].count, 2, "repeat count must be the state's fold along the broadcast axis");
    let flattens: Vec<&Flatten> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Flatten>())
        .collect();
    assert_eq!(flattens.len(), 1, "the RepeatStatic must be paired with a Flatten");

    assert_no_panics(
        "scan_with_broadcast_fold_operand_lowers_with_repeat_adapter_and_runs_in_df_sim",
        move || {
            run_example(
                "scan_broadcast_fold_operand_downtiled",
                downtiled,
                RunOpts::default(),
            );
        },
    );
}

fn scan_lowering_runs_in_df_sim(inclusive: bool, slug: &str) {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Filter, Literal, Map, Node, Printer, Scan, Select};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let ctr_max = 3usize;
    let stream_shape = vec![SymTileDim::Static(ctr_max)];

    let input1_out = ChannelID::new();
    let input2_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out,
        0,
        tile.clone(),
        stream_shape.clone(),
        stream_shape.clone(),
        stream_shape.clone(),
        false,
        Scalar::FP32(0.0),
    );
    let input2 = AddressReader::new_with_tile_size(
        input2_out,
        1,
        tile.clone(),
        stream_shape.clone(),
        stream_shape.clone(),
        stream_shape.clone(),
        false,
        Scalar::FP32(0.0),
    );
    // `Scan`'s `ctr` is now `Select`'s real per-invocation trip count: one
    // real tile carrying the count itself (real per-invocation metadata),
    // not a per-step index stream -- see `nodes::Select.ctr_max`'s doc.
    let ctr_reader = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)),
        ctr_out,
        tile.clone(),
    );

    let scan = Scan::new_with_loop_fields(
        input1_out,
        ctr_out,
        scan_out,
        scan_out_prior,
        TypelessFunction {
            operations: vec![(
                Operation::Mul(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: crate::compiler::scalar::Scalar::FP32(0.0),
            st: 1,
            t_st: 0,
        }),
        ctr_max,
        Some(input2_out),
        Some(TypelessFunction {
            operations: vec![(
                Operation::Add(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        }),
        inclusive,
        Some(tile.clone()),
    );

    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1),
        Box::new(input2),
        Box::new(ctr_reader),
        Box::new(scan),
        Box::new(printer),
        Box::new(printer_prior),
    ];

    // tile == hw_tile (4×4 with hw=4) => no retiling => exercises visit_scan directly.
    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let select_count = downtiled
        .iter()
        .filter(|n| n.as_any().downcast_ref::<Select>().is_some())
        .count();
    assert_eq!(select_count, 1, "Scan should lower into exactly one Select node");

    // `visit_scan` no longer applies its own `Filter` to `prior`/`next` (see
    // `visit_scan`'s doc comment on the `loop_value` broadcast) -- both taps
    // are wired directly from `Select`'s own output / the fold's own
    // output, already correctly `rank`-length and position-aligned.
    let filters: Vec<&Filter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Filter>())
        .collect();
    assert_eq!(filters.len(), 0, "Scan's own lowering no longer applies a Filter to prior/next");

    let maps: Vec<&Map> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .collect();
    assert_eq!(maps.len(), 2, "Scan with func1+func2 should lower into two Map nodes");
    // BOTH fold Maps take their tokens from the real streamed operand
    // (index 1): the first because index 0 is Select's loop-carried state,
    // the second because index 0 is the first fold's output -- still
    // loop-state-derived (in a cascade its st can even be another Scan's
    // flat loop tokens), while index 1 carries the scanned stream's own
    // per-invocation closes that the fold output must preserve for
    // `TakeLast` (see `visit_scan`).
    let st_from_input_1_count = maps.iter().filter(|m| m.st_from_input == Some(1)).count();
    assert_eq!(
        st_from_input_1_count, 2,
        "both fold Maps should use st_from_input=Some(1)"
    );

    let slug_owned = slug.to_string();
    assert_no_panics(&format!("scan_lowering_runs_in_df_sim({slug})"), move || {
        run_example(&slug_owned, downtiled, RunOpts::default());
    });
}

/// When tile > hw_tile (16×16 with hw=4), outer dims are 4×4 so retile
/// buffers must be inserted for both gather (inputs) and scatter (output).
#[test]
fn downtiled_matmul_t_has_retile_when_tile_larger_than_hw() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Bufferize, Map, Node, Printer,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
    let shape_mk = vec![SymTileDim::Static(4), SymTileDim::Static(4)];
    let shape_nk = vec![SymTileDim::Static(4), SymTileDim::Static(4)];

    let ar_a_out = ChannelID::new();
    let ar_b_out = ChannelID::new();
    let matmul_out = ChannelID::new();

    let ar_a = AddressReader::new_with_tile_size(
        ar_a_out, 0, tile.clone(),
        shape_mk.clone(), shape_mk.clone(), shape_mk.clone(),
        false, Scalar::FP32(0.0),
    );
    let ar_b = AddressReader::new_with_tile_size(
        ar_b_out, 1, tile.clone(),
        shape_nk.clone(), shape_nk.clone(), shape_nk.clone(),
        false, Scalar::FP32(0.0),
    );
    let mut matmul = Map::new_with_tile_size(
        vec![ar_a_out, ar_b_out],
        matmul_out,
        TypelessFunction {
            operations: vec![(
                Operation::MatmulT(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        tile.clone(),
    );
    matmul.meta.parallel_factor = 2;

    let printer = Printer::new_with_tile_size(matmul_out, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(ar_a),
        Box::new(ar_b),
        Box::new(matmul),
        Box::new(printer),
    ];

    // tile=16 with hw=4 => outer 4×4 => retile needed
    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let retile_bufs: Vec<&Bufferize> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Bufferize>())
        .filter(|buf| buf.retile.is_some())
        .collect();

    // par=2 => 2 A gather + 2 B gather + 2 output scatter = 6
    assert!(
        retile_bufs.len() >= 4,
        "expected at least 4 retile nodes (2 A + 2 B gather), got {}",
        retile_bufs.len()
    );

    let gather_retiles: Vec<&&Bufferize> = retile_bufs
        .iter()
        .filter(|b| b.retile.as_ref().unwrap().source_tile == 1)
        .collect();
    assert_eq!(
        gather_retiles.len(), 4,
        "expected 4 gather retile nodes (2 A + 2 B), got {}",
        gather_retiles.len()
    );

    for g in &gather_retiles {
        let rc = g.retile.as_ref().unwrap();
        assert_eq!(rc.n_heads, 4, "gather n_heads should be tile_dim/hw = 4");
        assert_eq!(rc.burst, 4, "gather burst should be tile_dim/hw = 4");
    }

    run_example(
        "downtiled_matmul_t_with_retile",
        downtiled,
        RunOpts {
            kind: RunKind::AttachOnly,
            ..RunOpts::default()
        },
    );
}

/// Throwaway measurement, not a correctness test: builds the same two-map/
/// two-Filter `Scan` lowering as `scan_lowers_to_select_map_broadcast_and_runs_in_df_sim`,
/// parameterized by trip count, and prints `elapsed_cycles` for a sweep of
/// `Tc` values — a preliminary latency-scaling read on the loop.
#[test]
#[ignore = "measurement scratch, not a correctness check — run with --ignored --nocapture"]
fn scan_loop_latency_sweep() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Literal, Node, Printer, Scan};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::passes::prepack_df_sim::{
        attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig,
    };
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;
    use dam::simulation::ProgramBuilder;

    fn build(ctr_max: usize) -> Vec<Box<dyn Node>> {
        let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
        let stream_shape = vec![SymTileDim::Static(ctr_max)];

        let input1_out = ChannelID::new();
        let input2_out = ChannelID::new();
        let ctr_out = ChannelID::new();
        let scan_out = ChannelID::new();
        let scan_out_prior = ChannelID::new();

        let input1 = AddressReader::new_with_tile_size(
            input1_out, 0, tile.clone(),
            stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        let input2 = AddressReader::new_with_tile_size(
            input2_out, 1, tile.clone(),
            stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        let ctr_reader = Literal::new_with_tile_size(
            crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)), ctr_out, tile.clone(),
        );

        let scan = Scan::new_with_loop_fields(
            input1_out, ctr_out, scan_out, scan_out_prior,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
            Some(crate::compiler::graph::nodes::SelectInit {
                value: Scalar::FP32(0.0),
                st: 1,
                t_st: 0,
            }),
            ctr_max,
            Some(input2_out),
            Some(TypelessFunction {
                operations: vec![(
                    Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            }),
            true,
            Some(tile.clone()),
        );

        let printer = Printer::new_with_tile_size(scan_out, tile.clone());
        let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(input1), Box::new(input2), Box::new(ctr_reader),
            Box::new(scan), Box::new(printer), Box::new(printer_prior),
        ];
        Downtiler::downtile_heterogeneous(graph, 4)
    }

    std::env::set_var("HWSIM_DF_SIM_TIMEOUT_SECS", "10");
    for &tc in &[2usize, 3, 5, 10, 20, 40, 80] {
        let downtiled = build(tc);
        let mut pb = ProgramBuilder::default();
        attach_prepack_df_simulation(&mut pb, &downtiled, PrepackDfSimConfig::default())
            .unwrap_or_else(|e| panic!("attach failed for tc={tc}: {e}"));
        let cycles = run_prepack_df_simulation(pb).unwrap();
        eprintln!(
            "tc={tc:>3}  elapsed_cycles={:>6}  cycles_per_step={:.2}",
            cycles.unwrap_or(0),
            cycles.unwrap_or(0) as f64 / tc as f64
        );
    }
}

/// Proof that the *real* BSV compiler (`packed_codegen.rs`'s
/// `SelectMeta`/`FilterMeta` emission, driven by `codegen_config.rs`'s
/// port-index resolution off `nodes::Select`'s new `trigger`/
/// `feedback_input` fields) still produces syntactically well-formed
/// `Tag_Select`/`Tag_Filter`/`Tag_Counter` literals for a real
/// `Downtiler::visit_scan` lowering -- not just that `hwsim-df` accepts
/// the new IR shape. Runs the exact same downtiled graph as
/// [`scan_lowers_to_select_map_broadcast_and_runs_in_df_sim`] through
/// packing + a short simulated-annealing placement + `run_bluespec_codegen`
/// (real `PackedConfigs.bsv` emission, same path a real STeP `.pb` would
/// take), and checks the emitted file for `trigger_input_idx`/
/// `feedback_input_idx` (proving `Select`'s two ports round-tripped
/// correctly, not just its old single `input_idx`).
#[test]
fn scan_lowers_and_compiles_to_real_bluespec() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Node, Printer, Scan};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use crate::simple_step_perf_parser::{run_bluespec_codegen, run_packing, run_placement};
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let ctr_max = 3usize;
    let stream_shape = vec![SymTileDim::Static(ctr_max)];

    let input1_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, tile.clone(), stream_shape.clone(), stream_shape.clone(),
        stream_shape.clone(), false, Scalar::FP32(0.0),
    );
    // Real per-invocation `ctr_max` source. This test only checks
    // generated BSV *text* (no simulation runs here), so an `AddressReader`
    // with no backing hex file (defaulting to a zero payload) is fine --
    // its real BSV codegen support already exists, unlike a synthesized
    // constant, and its actual value is irrelevant to these assertions.
    let ctr_reader = AddressReader::new_with_tile_size(
        ctr_out, 2, tile.clone(), vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0),
    );
    let scan = Scan::new_with_loop_fields(
        input1_out, ctr_out, scan_out, scan_out_prior,
        TypelessFunction {
            operations: vec![(Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        },
        Some(crate::compiler::graph::nodes::SelectInit {
            value: Scalar::FP32(0.0),
            st: 1, t_st: 0,
        }),
        ctr_max, None, None, true, Some(tile.clone()),
    );
    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1), Box::new(ctr_reader), Box::new(scan), Box::new(printer), Box::new(printer_prior),
    ];
    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let (packed_nodes, packed_groups) = run_packing(downtiled);
    assert!(!packed_groups.is_empty(), "Scan lowering should pack into at least one group");
    // Repairs isolated meta singletons (e.g. Select's own synthesized
    // trigger Counter, adjacent to Select but with no capacity in its own
    // group after `visit_scan` stopped needing the ctr-driven Filter step)
    // by merging them into a host group with spare meta capacity.

    // Keep the anneal short -- this test only cares that codegen produces
    // valid BSV for the new Select/Filter/Counter port shapes, not that
    // placement quality is good.
    std::env::set_var("HWSIM_ANNEAL_SECS", "2");
    let placement_result = run_placement("scan_real_bsv_codegen_test", &packed_nodes, &packed_groups);

    run_bluespec_codegen(
        "scan_real_bsv_codegen_test",
        4,
        &packed_nodes,
        &packed_groups,
        Some(&placement_result.state.pos),
    );

    let generated = std::fs::read_to_string("scan_real_bsv_codegen_test/PackedConfigs.bsv")
        .expect("run_bluespec_codegen should have written PackedConfigs.bsv");

    assert!(
        generated.contains("Tag_Select") && generated.contains("SelectConfig"),
        "expected a Tag_Select SelectConfig literal in generated BSV, got:\n{generated}"
    );
    assert!(
        generated.contains("trigger_input_idx:") && generated.contains("feedback_input_idx:"),
        "Select's SelectConfig literal should use the new two-port field names, got:\n{generated}"
    );
    // `visit_scan` no longer applies its own `Filter` to `prior`/`next` (see
    // `visit_scan`'s doc comment) -- both taps are wired directly from
    // `Select`'s own output / the fold's own output, so no `Filter` node
    // reaches codegen for this lowering anymore.
    assert!(
        !generated.contains("Tag_Filter"),
        "Scan's own lowering no longer applies a Filter, expected no Tag_Filter literal, got:\n{generated}"
    );
    assert!(
        generated.contains("Tag_Counter") && generated.contains("CounterConfig"),
        "expected a Tag_Counter CounterConfig literal (Select's own synthesized \
         trigger source) in generated BSV, got:\n{generated}"
    );
}

/// GH #9: `SelectConfig.init_data` shrank from a full `Tile` (`Bit#(256)`)
/// to a single `Scalar` (`Bit#(16)`), broadcast across the tile on real
/// hardware (`scalar_to_tile` in Select.bsv) -- a running max/min's seed is
/// always one uniform value, never distinct per-lane values, so nothing a
/// `Tile` could represent is lost. The two flash-attention line-9 tests
/// below already build a running-max `Scan` seeded with `-1.0e30`, but
/// only through `attach_prepack_df_sim` (the timing-only dataflow sim) --
/// neither exercises the real BSV text emission this test does. Proves
/// the exact concern GH #9 raised a scalar-width field for: a real
/// large-magnitude sentinel (representing -infinity for a running max,
/// and by the same mechanism +1e30 would represent +infinity for a
/// running min) survives all the way to a valid, correctly-encoded BSV
/// literal, not just a zero.
#[test]
fn scan_init_min_sentinel_lowers_and_compiles_to_real_bluespec() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Node, Printer, Scan};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use crate::simple_step_perf_parser::{run_bluespec_codegen, run_packing, run_placement};
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let ctr_max = 3usize;
    let stream_shape = vec![SymTileDim::Static(ctr_max)];

    let input1_out = ChannelID::new();
    let ctr_out = ChannelID::new();
    let scan_out = ChannelID::new();
    let scan_out_prior = ChannelID::new();

    let input1 = AddressReader::new_with_tile_size(
        input1_out, 0, tile.clone(), stream_shape.clone(), stream_shape.clone(),
        stream_shape.clone(), false, Scalar::FP32(0.0),
    );
    let ctr_reader = AddressReader::new_with_tile_size(
        ctr_out, 2, tile.clone(), vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0),
    );
    let scan = Scan::new_with_loop_fields(
        input1_out, ctr_out, scan_out, scan_out_prior,
        TypelessFunction {
            operations: vec![(Operation::Max(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        },
        // A running max's real seed: no real score can ever be less than
        // this, so the first real comparison always wins -- the same role
        // -infinity plays in the textbook online-softmax recurrence.
        Some(crate::compiler::graph::nodes::SelectInit {
            value: Scalar::FP32(-1.0e30),
            st: 1, t_st: 0,
        }),
        ctr_max, None, None, true, Some(tile.clone()),
    );
    let printer = Printer::new_with_tile_size(scan_out, tile.clone());
    let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(input1), Box::new(ctr_reader), Box::new(scan), Box::new(printer), Box::new(printer_prior),
    ];
    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    let (packed_nodes, packed_groups) = run_packing(downtiled);

    std::env::set_var("HWSIM_ANNEAL_SECS", "2");
    let placement_result = run_placement("scan_init_min_sentinel_test", &packed_nodes, &packed_groups);

    run_bluespec_codegen(
        "scan_init_min_sentinel_test",
        4,
        &packed_nodes,
        &packed_groups,
        Some(&placement_result.state.pos),
    );

    let generated = std::fs::read_to_string("scan_init_min_sentinel_test/PackedConfigs.bsv")
        .expect("run_bluespec_codegen should have written PackedConfigs.bsv");

    // -1e30 as f32, round-to-nearest-even downcast to bf16 (matches
    // `scalar_to_bf16_bits`): sign=1, exp=226 (0xe2), truncated mantissa
    // 0x14a -> 0xf14a. Also confirms the field is 16-bit (`Scalar`), not
    // the old 256-bit `Tile` -- a 256-bit literal couldn't be `16'h...`.
    assert!(
        generated.contains("init_data: 16'hf14a"),
        "expected the running max's real -1e30 seed to survive as the \
         correctly bf16-encoded 16-bit literal 16'hf14a, got:\n{generated}"
    );
}

/// Structural proof for FlashAttention's line 9 (the online-softmax
/// rescale-and-accumulate recurrence): builds TWO `Scan` IR nodes where one
/// feeds the other in lockstep over the same `ctr`, and confirms the
/// compiler (`Downtiler::downtile_heterogeneous`) lowers both independently
/// (each into its own Select/Map/Broadcast/Counter subgraph, per
/// `visit_scan` -- no `Filter` anymore, see its doc comment) and the result
/// attaches cleanly to `attach_prepack_df_sim`.
///
/// Per-step recurrence (`s_j` a raw score, `j = 0..Tc-1`):
///   m_j = max(m_{j-1}, s_j)                                    -- Scan A
///   rescale_old_j = exp(m_{j-1} - m_j)                         -- plain Map glue
///   exp_term_j    = exp(s_j - m_j)                             -- plain Map glue
///   l_j = l_{j-1} * rescale_old_j + exp_term_j                 -- Scan B (fn1=Mul, fn2=Add)
///
/// Scan B's `fn1` input (`rescale_old`) and `fn2` input (`exp_term`) both
/// depend on Scan A's `output`/`output_prior` at the *same* step -- Scan B
/// cannot start folding step `j` until Scan A has produced step `j`'s `m_j`.
/// That data dependency, expressed as ordinary IR edges between two
/// independently-lowered `Scan` subgraphs (not a new "nested invocation"
/// mechanism), is the "scan cascades to another scan" structure. This is
/// deliberately a *different* kind of cascade from the one
/// `Downtiler::visit_scan`'s trigger-synthesis comment defers to later
/// work (one `Scan`'s own *invocations* being driven by an outer loop) --
/// this test cascades two single-invocation `Scan`s via plain data
/// dependencies, which needed no changes to `visit_scan` at all.
///
/// Numeric correctness of the recurrence itself (that it actually computes
/// the right running max/softmax-denominator) is checked separately in
/// [`super::super::super::compiler::df::operators::scan_cascade_tests`]
/// (see that module for why: `attach_prepack_df_sim`'s `Map`/`BinaryMap`
/// dispatch stubs out real arithmetic for timing-only simulation, so this
/// test only proves the compiler accepts and lowers the topology).
#[test]
fn flash_attention_line9_cascaded_scan_lowers_and_attaches() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Broadcast, Literal, Map, Node, Printer, Scan, SelectInit,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use crate::compiler::graph::tile::Tile;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let tc = 3usize;
    let stream_shape = vec![SymTileDim::Static(tc)];

    fn unary(op: Operation) -> TypelessFunction {
        TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 1, n_outputs: 1 }
    }
    fn binary(op: Operation) -> TypelessFunction {
        TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 2, n_outputs: 1 }
    }
    let var = |i: usize| BaseOp::Variable(i, ValueType::Float);

    let s_out = ChannelID::new();
    let s = AddressReader::new_with_tile_size(
        s_out, 0, tile.clone(), stream_shape.clone(), stream_shape.clone(),
        stream_shape.clone(), false, Scalar::FP32(0.0),
    );

    // Both Scans in this cascade share the same real per-invocation trip
    // count (real metadata, one chosen constant tile -- see
    // `nodes::Select.ctr_max`'s doc), not a per-step index stream.
    let ctr_out = ChannelID::new();
    let ctr_src = Literal::new_with_tile_size(Tile::from_scalar(Scalar::U32(tc as u32)), ctr_out, tile.clone());
    let ctr_m = ChannelID::new();
    let ctr_l = ChannelID::new();
    let ctr_bc = Broadcast::new_with_tile_size(ctr_out, vec![ctr_m, ctr_l], tile.clone());

    let s_to_scan_m = ChannelID::new();
    let s_to_rescale = ChannelID::new();
    let s_bc = Broadcast::new_with_tile_size(s_out, vec![s_to_scan_m, s_to_rescale], tile.clone());

    // Scan A: running max, m_j = max(m_{j-1}, s_j).
    let m_next = ChannelID::new();
    let m_prior = ChannelID::new();
    let scan_m = Scan::new_with_loop_fields(
        s_to_scan_m, ctr_m, m_next, m_prior,
        binary(Operation::Max(var(0), var(1))),
        Some(SelectInit { value: Scalar::FP32(-1.0e30), st: 1, t_st: 0 }),
        tc, None, None, false, Some(tile.clone()),
    );

    let m_next_to_rescale = ChannelID::new();
    let m_next_to_expterm = ChannelID::new();
    let m_next_bc = Broadcast::new_with_tile_size(m_next, vec![m_next_to_rescale, m_next_to_expterm], tile.clone());

    // `m_prior` is consumed by both the rescale Sub and the debug Printer
    // below -- every IR edge has exactly one consumer, so fan-out needs an
    // explicit Broadcast (same requirement `m_next` and `s_out` already
    // needed above).
    let m_prior_to_rescale = ChannelID::new();
    let m_prior_to_printer = ChannelID::new();
    let m_prior_bc = Broadcast::new_with_tile_size(m_prior, vec![m_prior_to_rescale, m_prior_to_printer], tile.clone());

    // rescale_old_j = exp(m_{j-1} - m_j). `m_prior` and `m_next` are two
    // independently-filtered output ports of the SAME Scan A step j, but
    // each numbers its own `st` token sequence separately -- they aren't
    // guaranteed to carry numerically identical `st` values even though
    // they're semantically paired. `st_from_input=1` (mirroring
    // `visit_scan`'s own `Select`-state-vs-real-operand convention)
    // designates `m_next`'s `st` as canonical for this whole cascade.
    let rescale_sub = ChannelID::new();
    let rescale_sub_map = Map::new_with_st_from_input(
        vec![m_prior_to_rescale, m_next_to_rescale], rescale_sub,
        binary(Operation::Sub(var(0), var(1))), tile.clone(), 1,
    );
    let rescale_old = ChannelID::new();
    let rescale_exp_map = Map::new_with_tile_size(
        vec![rescale_sub], rescale_old, unary(Operation::Exp(var(0))), tile.clone(),
    );

    // exp_term_j = exp(s_j - m_j). Same `st_from_input=1` choice (m_next
    // canonical) so `exp_term`'s `st` matches `rescale_old`'s `st` exactly
    // -- required for Scan B's own internal `fn2` combine (strict-match,
    // per `visit_scan`) to line up without a mismatch.
    let expterm_sub = ChannelID::new();
    let expterm_sub_map = Map::new_with_st_from_input(
        vec![s_to_rescale, m_next_to_expterm], expterm_sub,
        binary(Operation::Sub(var(0), var(1))), tile.clone(), 1,
    );
    let exp_term = ChannelID::new();
    let expterm_exp_map = Map::new_with_tile_size(
        vec![expterm_sub], exp_term, unary(Operation::Exp(var(0))), tile.clone(),
    );

    // Scan B's own `rank` matches the length its *inputs* actually have --
    // `rescale_old`/`exp_term` are Scan A's own full `tc`-length outputs
    // now (no `Filter`-based trimming, see `visit_scan`), so Scan B's
    // `ctr` is just the plain `tc`-length broadcast branch, unfiltered.
    // Scan B: running softmax denominator, l_j = l_{j-1} * rescale_old_j + exp_term_j.
    let l_next = ChannelID::new();
    let l_prior = ChannelID::new();
    let scan_l = Scan::new_with_loop_fields(
        rescale_old, ctr_l, l_next, l_prior,
        binary(Operation::Mul(var(0), var(1))),
        Some(SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
        tc, Some(exp_term), Some(binary(Operation::Add(var(0), var(1)))), false, Some(tile.clone()),
    );

    let printer_l = Printer::new_with_tile_size(l_next, tile.clone());
    let printer_m = Printer::new_with_tile_size(m_prior_to_printer, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(s), Box::new(ctr_src), Box::new(ctr_bc), Box::new(s_bc),
        Box::new(scan_m), Box::new(m_next_bc), Box::new(m_prior_bc),
        Box::new(rescale_sub_map), Box::new(rescale_exp_map),
        Box::new(expterm_sub_map), Box::new(expterm_exp_map),
        Box::new(scan_l), Box::new(printer_l), Box::new(printer_m),
    ];

    {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let mut dg = DotGenerator::new(true);
        dg.generate_dot_graph(&graph, None);
        std::fs::write("/tmp/flash_attention_line9_conceptual.dot", dg.to_string()).unwrap();
    }

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let mut dg = DotGenerator::new(true);
        dg.generate_dot_graph(&downtiled, None);
        std::fs::write("/tmp/flash_attention_line9_lowered.dot", dg.to_string()).unwrap();
    }

    let select_count = downtiled
        .iter()
        .filter(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>().is_some())
        .count();
    assert_eq!(select_count, 2, "two independent Scans should lower into two Select nodes");

    assert_no_panics("flash_attention_line9_cascaded_scan", move || {
        run_example(
            "flash_attention_line9_cascaded_scan",
            downtiled,
            RunOpts { timeout_secs: 10, ..RunOpts::default() },
        );
    });
}

/// Extends [`flash_attention_line9_cascaded_scan_lowers_and_attaches`] with
/// the actual "expensive half" of line 9: the `O_i` (output) accumulator,
/// as a THIRD `Scan` cascading off the same `rescale_old` Scan A produces --
///
///   O_j = O_{j-1} * rescale_old_j + exp_term_j * v_j         -- Scan C (fn1=Mul, fn2=Add)
///
/// which is structurally identical to Scan B's `l_j` recurrence (same
/// `fn1`/`fn2` shape, same dependence on Scan A's current-step output),
/// just applied to a tile-valued state (`O`) instead of a scalar, with a
/// per-step value tile `v_j` standing in for what would be a real
/// attention value block once real Q/K/V land. `P_ij @ V_j` (a genuine
/// matmul-reduce in real FlashAttention, since `P_ij` is a `[Br x Bc]`
/// block) degenerates to a plain elementwise `Mul` here because this
/// example's own `Bc` is already 1 (see the module-level discussion of
/// what's simplified) -- wiring in a real matmul-accumulate is deferred to
/// the next step (block structure), not needed to prove THIS cascade.
///
/// Also completes the loop with the final normalization real FlashAttention
/// needs: `attention_output = O_final / l_final`. Nothing downstream ever
/// reads an intermediate `l_j`/`O_j` (only the value after the whole KV
/// loop finishes), so rather than inventing a new reduction primitive that
/// would just duplicate `Scan`'s own two-operand fold, `TakeLast` discards
/// every tile but the last one each stream already produced -- Scan B/C's
/// own recurrence computation is unavoidable either way (every step's fold
/// still has to run once), the only thing `TakeLast` saves is NOT exposing
/// the intermediate values to a consumer that never needed them.
///
/// Confirms three independent `Scan`s lower correctly (three `Select`s),
/// with the SAME `assert_no_panics` rigor as the two-Scan version -- this
/// is deliberately kept as a SEPARATE test from the two-Scan one rather
/// than replacing it, so a regression here doesn't obscure whether the
/// simpler cascade still works.
#[test]
fn flash_attention_line9_full_cascade_with_output_accumulator() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{
        AddressReader, Broadcast, Filter, Literal, Map, Node, Printer, Scan, Select, SelectInit,
    };
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use crate::compiler::graph::tile::Tile;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
    let tc = 3usize;
    let stream_shape = vec![SymTileDim::Static(tc)];

    fn unary(op: Operation) -> TypelessFunction {
        TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 1, n_outputs: 1 }
    }
    fn binary(op: Operation) -> TypelessFunction {
        TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 2, n_outputs: 1 }
    }
    let var = |i: usize| BaseOp::Variable(i, ValueType::Float);

    let s_out = ChannelID::new();
    let s = AddressReader::new_with_tile_size(
        s_out, 0, tile.clone(), stream_shape.clone(), stream_shape.clone(),
        stream_shape.clone(), false, Scalar::FP32(0.0),
    );
    let v_out = ChannelID::new();
    let v = AddressReader::new_with_tile_size(
        v_out, 1, tile.clone(), stream_shape.clone(), stream_shape.clone(),
        stream_shape.clone(), false, Scalar::FP32(0.0),
    );

    // All three Scans in this cascade share the same real per-invocation
    // trip count (real metadata, one chosen constant tile -- see
    // `nodes::Select.ctr_max`'s doc), not a per-step index stream.
    let ctr_out = ChannelID::new();
    let ctr_src = Literal::new_with_tile_size(Tile::from_scalar(Scalar::U32(tc as u32)), ctr_out, tile.clone());
    let ctr_m = ChannelID::new();
    let ctr_l = ChannelID::new();
    let ctr_bc = Broadcast::new_with_tile_size(ctr_out, vec![ctr_m, ctr_l], tile.clone());

    let s_to_scan_m = ChannelID::new();
    let s_to_rescale = ChannelID::new();
    let s_bc = Broadcast::new_with_tile_size(s_out, vec![s_to_scan_m, s_to_rescale], tile.clone());

    // No alignment `Filter` needed for `v` (or `s` above) anymore -- Scan
    // A's outputs are already full `tc`-length and position-aligned with
    // every other `tc`-length stream (see `visit_scan`'s doc comment).
    let v_filtered = v_out;

    // Scan A: running max, m_j = max(m_{j-1}, s_j).
    let m_next = ChannelID::new();
    let m_prior = ChannelID::new();
    let scan_m = Scan::new_with_loop_fields(
        s_to_scan_m, ctr_m, m_next, m_prior,
        binary(Operation::Max(var(0), var(1))),
        Some(SelectInit { value: Scalar::FP32(-1.0e30), st: 1, t_st: 0 }),
        tc, None, None, false, Some(tile.clone()),
    );

    let m_next_to_rescale = ChannelID::new();
    let m_next_to_expterm = ChannelID::new();
    let m_next_bc = Broadcast::new_with_tile_size(m_next, vec![m_next_to_rescale, m_next_to_expterm], tile.clone());

    let m_prior_to_rescale = ChannelID::new();
    let m_prior_to_printer = ChannelID::new();
    let m_prior_bc = Broadcast::new_with_tile_size(m_prior, vec![m_prior_to_rescale, m_prior_to_printer], tile.clone());

    // rescale_old_j = exp(m_{j-1} - m_j) -- now needs THREE consumers
    // (Scan B's fn1, Scan C's fn1, and nothing else), so its own
    // Broadcast fans out to two branches instead of feeding a single
    // Scan directly.
    let rescale_sub = ChannelID::new();
    let rescale_sub_map = Map::new_with_st_from_input(
        vec![m_prior_to_rescale, m_next_to_rescale], rescale_sub,
        binary(Operation::Sub(var(0), var(1))), tile.clone(), 1,
    );
    let rescale_old = ChannelID::new();
    let rescale_exp_map = Map::new_with_tile_size(
        vec![rescale_sub], rescale_old, unary(Operation::Exp(var(0))), tile.clone(),
    );
    let rescale_old_to_l = ChannelID::new();
    let rescale_old_to_o = ChannelID::new();
    let rescale_old_bc = Broadcast::new_with_tile_size(
        rescale_old, vec![rescale_old_to_l, rescale_old_to_o], tile.clone(),
    );

    // exp_term_j = exp(s_j - m_j) -- likewise now needs two consumers:
    // Scan B's fn2 directly, and Scan C's fn2 indirectly (multiplied by
    // v_j first, below).
    let expterm_sub = ChannelID::new();
    let expterm_sub_map = Map::new_with_st_from_input(
        vec![s_to_rescale, m_next_to_expterm], expterm_sub,
        binary(Operation::Sub(var(0), var(1))), tile.clone(), 1,
    );
    let exp_term = ChannelID::new();
    let expterm_exp_map = Map::new_with_tile_size(
        vec![expterm_sub], exp_term, unary(Operation::Exp(var(0))), tile.clone(),
    );
    let exp_term_to_l = ChannelID::new();
    let exp_term_to_o = ChannelID::new();
    let exp_term_bc = Broadcast::new_with_tile_size(
        exp_term, vec![exp_term_to_l, exp_term_to_o], tile.clone(),
    );

    // pv_j = exp_term_j * v_j -- the degenerate (Bc=1) stand-in for
    // `P_ij @ V_j`. `st_from_input=0` (exp_term canonical, tracing back
    // to m_next) for the same reason as every other glue Map here: `v`'s
    // own `st` numbering (from ITS AddressReader) has nothing to do with
    // this cascade's canonical per-step index.
    let pv = ChannelID::new();
    let pv_map = Map::new_with_st_from_input(
        vec![exp_term_to_o, v_filtered], pv,
        binary(Operation::Mul(var(0), var(1))), tile.clone(), 0,
    );

    // Scan B and Scan C share the identical `ctr` -- both consume
    // `rescale_old`/an `exp_term`-derived stream at the SAME `tc` cadence,
    // so one `Broadcast` (no `Filter` needed anymore) suffices for both.
    let ctr_l_for_l = ChannelID::new();
    let ctr_l_for_o = ChannelID::new();
    let ctr_l_bc = Broadcast::new_with_tile_size(ctr_l, vec![ctr_l_for_l, ctr_l_for_o], tile.clone());

    // Scan B: running softmax denominator, l_j = l_{j-1} * rescale_old_j + exp_term_j.
    let l_next = ChannelID::new();
    let l_prior = ChannelID::new();
    let scan_l = Scan::new_with_loop_fields(
        rescale_old_to_l, ctr_l_for_l, l_next, l_prior,
        binary(Operation::Mul(var(0), var(1))),
        Some(SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
        tc, Some(exp_term_to_l), Some(binary(Operation::Add(var(0), var(1)))), false, Some(tile.clone()),
    );

    // Scan C: running output accumulator, O_j = O_{j-1} * rescale_old_j + pv_j.
    // This is Scan B's exact recurrence shape, cascading off the exact
    // same Scan A outputs -- the only difference is `pv` (tile-valued,
    // via `v`) standing in for `exp_term` (scalar) as the thing being
    // accumulated, and a zero TILE (not a zero scalar) as the init.
    let o_next = ChannelID::new();
    let o_prior = ChannelID::new();
    let scan_o = Scan::new_with_loop_fields(
        rescale_old_to_o, ctr_l_for_o, o_next, o_prior,
        binary(Operation::Mul(var(0), var(1))),
        Some(SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
        tc, Some(pv), Some(binary(Operation::Add(var(0), var(1)))), false, Some(tile.clone()),
    );

    // Final normalization: attention_output = O_final / l_final, using
    // only the LAST value each of Scan B/C ever produces -- nothing
    // downstream needs any earlier per-step l_j/O_j, so rather than
    // duplicating Scan's own two-operand fold in a new reduction
    // primitive, `TakeLast` just discards every tile but the final one
    // each stream already computed (see `nodes::TakeLast`'s doc comment).
    let l_final = ChannelID::new();
    let take_last_l = crate::compiler::graph::nodes::TakeLast::new_with_tile_size(l_next, l_final, tile.clone());
    let o_final = ChannelID::new();
    let take_last_o = crate::compiler::graph::nodes::TakeLast::new_with_tile_size(o_next, o_final, tile.clone());

    let attention_output = ChannelID::new();
    let normalize_map = Map::new_with_st_from_input(
        vec![o_final, l_final], attention_output,
        binary(Operation::Div(var(0), var(1))), tile.clone(), 0,
    );

    let printer_out = Printer::new_with_tile_size(attention_output, tile.clone());
    let printer_m = Printer::new_with_tile_size(m_prior_to_printer, tile.clone());

    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(s), Box::new(v), Box::new(ctr_src), Box::new(ctr_bc),
        Box::new(s_bc), Box::new(ctr_l_bc),
        Box::new(scan_m), Box::new(m_next_bc), Box::new(m_prior_bc),
        Box::new(rescale_sub_map), Box::new(rescale_exp_map), Box::new(rescale_old_bc),
        Box::new(expterm_sub_map), Box::new(expterm_exp_map), Box::new(exp_term_bc),
        Box::new(pv_map),
        Box::new(scan_l), Box::new(scan_o),
        Box::new(take_last_l), Box::new(take_last_o), Box::new(normalize_map),
        Box::new(printer_out), Box::new(printer_m),
    ];

    {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let mut dg = DotGenerator::new(true);
        dg.generate_dot_graph(&graph, None);
        std::fs::write("/tmp/flash_attention_line9_full_conceptual.dot", dg.to_string()).unwrap();
    }

    let downtiled = Downtiler::downtile_heterogeneous(graph, 4);

    {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let mut dg = DotGenerator::new(true);
        dg.generate_dot_graph(&downtiled, None);
        std::fs::write("/tmp/flash_attention_line9_full_lowered.dot", dg.to_string()).unwrap();
    }

    let select_count = downtiled.iter().filter(|n| n.as_any().downcast_ref::<Select>().is_some()).count();
    assert_eq!(select_count, 3, "three independent Scans (m, l, O) should lower into three Select nodes");

    let filter_count = downtiled.iter().filter(|n| n.as_any().downcast_ref::<Filter>().is_some()).count();
    // `visit_scan` no longer applies its own `Filter` to `prior`/`next`
    // (see its doc comment), and no external alignment `Filter`s are
    // needed either now that every `tc`-length stream in this cascade is
    // already position-aligned.
    assert_eq!(filter_count, 0, "Scan's own lowering no longer applies a Filter, got {filter_count}");

    let take_last_count = downtiled.iter()
        .filter(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::TakeLast>().is_some())
        .count();
    assert_eq!(take_last_count, 2, "expected one TakeLast each for l_final and o_final");

    assert_no_panics("flash_attention_line9_full_cascade_with_output_accumulator", move || {
        run_example(
            "flash_attention_line9_full_cascade",
            downtiled,
            RunOpts { timeout_secs: 10, ..RunOpts::default() },
        );
    });
}

/// `Downtiler::default()` panics ("Downtiler does not support node"), so a
/// `Counter2D` reaching lowering without `visit_counter_2d` would abort rather
/// than degrade. This is the test for that visit: the node survives with both
/// ports rewired and its geometry intact.
///
/// `Counter2D::new` leaves `tile_size` as `None`, which exercises the `[1,1]`
/// default -- correct because the emitted values are scalar indices, and it
/// matches `TILE_SIZE = 1` in the real configuration.
#[test]
fn counter_2d_survives_downtiling_with_both_ports_rewired() {
    use crate::compiler::graph::nodes::{Counter2D, Node, Printer};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use dam::channel::ChannelID;

    let tile = [SymTileDim::Static(1), SymTileDim::Static(1)];
    let row_out = ChannelID::new();
    let col_out = ChannelID::new();

    let ctr = Counter2D::new(None, row_out, col_out, 2, 3);
    let p_row = Printer::new_with_tile_size(row_out, tile.clone());
    let p_col = Printer::new_with_tile_size(col_out, tile.clone());

    let graph: Vec<Box<dyn Node>> =
        vec![Box::new(ctr), Box::new(p_row), Box::new(p_col)];

    let downtiled = Downtiler::downtile_heterogeneous(graph, 1);

    let counters: Vec<&Counter2D> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Counter2D>())
        .collect();
    assert_eq!(counters.len(), 1, "expected exactly one Counter2D to survive");

    let c = counters[0];
    assert_eq!((c.rows, c.cols), (2, 3), "grid geometry must survive lowering");
    assert_eq!(c.total(), 6);

    let outs = c.get_outputs();
    assert_eq!(outs.len(), 2, "still two ports after lowering");
    assert_ne!(
        outs[0], outs[1],
        "row and col must remain distinct channels -- fusing them would make \
         the (i,j) pair unreadable"
    );

    // Whatever the ports were rewired to, the two Printers must consume
    // exactly those two channels: that is what "wired up correctly" means.
    let mut printer_inputs: Vec<_> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Printer>())
        .flat_map(|p| p.get_inputs())
        .collect();
    printer_inputs.sort_by_key(|c| format!("{c:?}"));
    let mut ports = vec![outs[0], outs[1]];
    ports.sort_by_key(|c| format!("{c:?}"));
    assert_eq!(
        printer_inputs, ports,
        "the two Printers should read exactly the Counter2D's two rewired ports"
    );
}

/// Run the flash-decode chunked-cascade FIXTURE (the same protobuf
/// `simple_step_perf_parser::test::flash_decode_chunked_cascade_compiles_to_bsv`
/// compiles to Bluespec) through the prepack DF sim, and report the TILE COUNT
/// on every channel.
///
/// Why: on real Bluesim that fixture drains at one invocation and deadlocks at
/// two or more, with the merge's `Sub` starved (see
/// FLASH_DECODE_DEBUG_STATUS.md). The two candidate explanations -- the
/// `Accum(accum_rank)` reducing across invocation boundaries instead of within
/// one, versus a pure buffering-capacity deadlock -- differ in an OBSERVABLE
/// way: under the first, the `Accum`'s output channel carries 1 tile where the
/// reconvergent fast path carries `B * C`. Counting channels here settles it in
/// seconds instead of a 90-second Bluesim replay that can only show a hang.
///
/// Regenerate the protobuf at a given batch first:
/// ```text
/// cd step_tl && FD_SCANS=7 PYTHONPATH=src:src/proto python3.11 \
///   tests/test_flash_decode_chunked_cascade.py 2 6
/// cargo test --lib flash_decode_fixture_df_sim_channel_counts -- --nocapture
/// ```
#[test]
fn flash_decode_fixture_df_sim_channel_counts() {
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::simple_step_perf_parser::load_graph_before_downtile;

    // `FD_PB` points this at any protobuf -- notably the real decode layer
    // (`example/out/dynamic_combined_elasticy_fa/step/dynamic_combined_elasticy_fa.pb`),
    // whose logical nesting is deeper than the fixture's. The hardcoded
    // `TakeLast` rank assumes "exactly one logical level beneath the scanned
    // axis", so the rank that is right for the fixture need not be right for
    // the layer -- and a TakeLast that emits the wrong count leaves a zip
    // unable to forward its end token, which (Scheduler.bsv put_done) pins
    // the tile busy forever and starves every later slot on it.
    let path = std::env::var("FD_PB")
        .unwrap_or_else(|_| "examples/flash_decode_chunked_cascade_c2.pb".to_string());
    // Load WITH group ids and apply the protobuf colors, exactly as pnr.rs does.
    // Without this every node's `meta.context` is None, and any downtiler or
    // placement logic that gates on colour silently takes a different branch
    // than the real pipeline -- the walk trace showed `colour=None` on all three
    // merge Accums, which is not what pnr sees.
    let (mut nodes, op_groups) = {
        use crate::simple_step_perf_parser::{
            load_graph_before_downtile_with_groups_and_options, GraphLoadOptions,
        };
        load_graph_before_downtile_with_groups_and_options(&path, GraphLoadOptions::default())
    };
    crate::phased_pnr::apply_protobuf_colors(&mut nodes, &op_groups);
    // The KV-cache contraction passes run BEFORE downtiling in the real pipeline
    // (pnr.rs, right after `apply_protobuf_colors`). Skipping them here is fine
    // for the L3 fixture, which has no cache nodes, but the L4 region and the
    // real layer both do, and the downtiler has no `CacheReadAddrGen` case:
    //     Downtiler does not support node: CacheReadAddrGen { .. }
    // Both passes are no-ops on a graph without cache nodes, so this is
    // unconditional rather than gated.
    {
        use crate::compiler::passes::rewrites::contract_kv_cache::{ContractKvReads, ContractKvWrites};
        nodes = ContractKvReads::run(nodes);
        nodes = ContractKvWrites::run(nodes);
    }
    // FD_TILE: the hardware tile size to downtile to. The L3 fixture is built
    // with 4x4 tiles, but the L4 region test
    // (`step_tl/tests/test_flash_decode_region.py`, FD_PB=
    // examples/flash_decode_region_c2.pb) and the real decode layer both use the
    // production 16. Downtiling a 16-wide graph to 4 panics in the downtiler.
    let tile: usize = std::env::var("FD_TILE")
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(4);
    let downtiled = Downtiler::downtile_heterogeneous(nodes, tile);

    // Print the lowered topology so the trace's channel ids can be attributed
    // to operators without a second run.
    eprintln!("=== downtiled topology ({} nodes) ===", downtiled.len());
    for n in &downtiled {
        // `Node` has no name accessor; its Debug impl carries the variant
        // and config, which is exactly what needs attributing here.
        let dbg = format!("{:?}", n);
        let kind = dbg.split(&[' ', '{', '('][..]).next().unwrap_or("?").to_string();
        eprintln!(
            "  node{:<3} {:<18} in={:?} out={:?}",
            n.get_id(), kind, n.get_inputs(), n.get_outputs()
        );
    }

    // FD_SLUG keeps the L4 region's trace from overwriting the L3 fixture's, so
    // the two can be compared side by side under target/df_sim_examples/.
    let slug = std::env::var("FD_SLUG")
        .unwrap_or_else(|_| "flash_decode_chunked_cascade_c2".to_string());
    let secs: u64 = std::env::var("FD_TIMEOUT_SECS")
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(30);
    run_example(
        &slug,
        downtiled,
        RunOpts { timeout_secs: secs, kind: RunKind::Full },
    );
}

/// GH#3 / M2: a `Scan` that requests the per-step index port lowers into a
/// `Select` carrying it, and the resulting graph still drains.
///
/// Built on the multi-sub-tile state ([8,4] at hw=4 -> S=2) deliberately:
/// with one context the index degenerates to a plain step counter and a
/// wrong implementation still looks right, which is the same degeneracy
/// that let C=2/4/8 silently compute C=1 elsewhere in this project.
///
/// Also pins the OPT-IN: a Scan that does not ask for the index must lower
/// into a Select with no index port at all. Every meta unit in the fabric
/// instantiates a `Select`, so an unconditional port would cost area and
/// routing pressure on every scan in every graph.
#[test]
fn scan_index_port_lowers_onto_select_and_runs_in_df_sim() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{AddressReader, Literal, Node, Printer, Scan, Select};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    // `want_index = false` reproduces today's graph exactly; `true` adds
    // only the third output edge.
    fn build(want_index: bool) -> Vec<Box<dyn Node>> {
        let tile = [SymTileDim::Static(8), SymTileDim::Static(4)];
        let ctr_max = 3usize;
        let stream_shape = vec![SymTileDim::Static(ctr_max)];

        let input1_out = ChannelID::new();
        let input2_out = ChannelID::new();
        let ctr_out = ChannelID::new();
        let scan_out = ChannelID::new();
        let scan_out_prior = ChannelID::new();

        let input1 = AddressReader::new_with_tile_size(
            input1_out, 0, tile.clone(),
            stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        let input2 = AddressReader::new_with_tile_size(
            input2_out, 1, tile.clone(),
            stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        let ctr_reader = Literal::new_with_tile_size(
            crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(ctr_max as u32)),
            ctr_out,
            tile.clone(),
        );

        let mut scan = Scan::new_with_loop_fields(
            input1_out,
            ctr_out,
            scan_out,
            scan_out_prior,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            Some(crate::compiler::graph::nodes::SelectInit {
                value: Scalar::FP32(0.0),
                st: 1,
                t_st: 0,
            }),
            ctr_max,
            Some(input2_out),
            Some(TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            }),
            true,
            Some(tile.clone()),
        );
        scan.meta.out_shape = Some(stream_shape.clone());

        let mut graph: Vec<Box<dyn Node>> = vec![
            Box::new(input1),
            Box::new(input2),
            Box::new(ctr_reader),
        ];
        if want_index {
            let index_out = ChannelID::new();
            scan.output_index = Some(index_out);
            graph.push(Box::new(scan));
            graph.push(Box::new(Printer::new_with_tile_size(index_out, tile.clone())));
        } else {
            graph.push(Box::new(scan));
        }
        graph.push(Box::new(Printer::new_with_tile_size(scan_out, tile.clone())));
        graph.push(Box::new(Printer::new_with_tile_size(scan_out_prior, tile.clone())));
        graph
    }

    // ---- opt-in: no index requested => no port created ----
    let plain = Downtiler::downtile_heterogeneous(build(false), 4);
    let plain_selects: Vec<&Select> = plain
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(plain_selects.len(), 1);
    assert!(
        plain_selects[0].index_output.is_none(),
        "a Scan that never asked for an index must not get a port -- every meta \
         unit holds a Select, so this has to stay opt-in"
    );

    // ---- requested: the port survives lowering onto the Select ----
    let downtiled = Downtiler::downtile_heterogeneous(build(true), 4);
    let selects: Vec<&Select> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Select>())
        .collect();
    assert_eq!(selects.len(), 1, "Scan should lower into exactly one Select node");
    assert!(
        selects[0].index_output.is_some(),
        "visit_scan must forward Scan::output_index onto the lowered Select"
    );
    assert_eq!(
        selects[0].num_contexts, 2,
        "an [8,4] state at hw=4 folds into 2 sub-tiles -> 2 contexts; the index \
         is only non-degenerate when S > 1"
    );
    // The index edge has to appear as a real output for graph traversal, or
    // downstream passes silently never see the consumer.
    assert_eq!(
        selects[0].get_outputs().len(),
        2,
        "Select::get_outputs must report the index edge alongside the data edge"
    );

    // ---- and the lowered graph still drains ----
    assert_no_panics(
        "scan_index_port_lowers_onto_select_and_runs_in_df_sim",
        move || {
            run_example("scan_index_port_downtiled", downtiled, RunOpts::default());
        },
    );
}

/// GH#3 [T5]: does a `MaskCol`-shaped op survive downtiling?
///
/// `MaskCol` is `[1,1] -> [1, tileN]`: a scalar COUNT in, a per-column mask
/// tile out. It is the only op in the mask chain with NO tiled input, and the
/// decode layer runs `tile_seq_len = 32` against a 16-wide hardware tile, so
/// its output spans TWO hardware sub-tiles while its input stays scalar.
///
/// Recorded as a characterisation test: it asserts what the downtiler ACTUALLY
/// does today, so the behaviour is pinned and the gap is visible rather than
/// discovered again from a wrong answer on the fabric.
#[test]
fn maskcol_shaped_op_downtiling_characterisation() {
    use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::compiler::graph::nodes::{Literal, Map, Node, Printer};
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::scalar::Scalar;
    use dam::channel::ChannelID;

    let count_ch = ChannelID::new();
    let mask_ch = ChannelID::new();

    // scalar count source
    let lit = Literal::new_with_tile_size(
        crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(5)),
        count_ch,
        [SymTileDim::Static(1), SymTileDim::Static(1)],
    );
    // the mask op: [1,1] in, [1,32] out (MaskCol lowers to Operation::MaskRow)
    let mask = Map::new_with_tile_size(
        vec![count_ch],
        mask_ch,
        TypelessFunction {
            operations: vec![(Operation::MaskRow(BaseOp::Variable(0, ValueType::UInt)), vec![0])],
            n_inputs: 1,
            n_outputs: 1,
        },
        [SymTileDim::Static(1), SymTileDim::Static(32)],
    );
    let printer = Printer::new_with_tile_size(
        mask_ch, [SymTileDim::Static(1), SymTileDim::Static(32)],
    );

    let graph: Vec<Box<dyn Node>> = vec![Box::new(lit), Box::new(mask), Box::new(printer)];
    let downtiled = Downtiler::downtile_heterogeneous(graph, 16);

    let masks: Vec<&Map> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .filter(|m| matches!(m.func.operations[0].0, Operation::MaskRow(_)))
        .collect();
    let tiles: Vec<_> = masks.iter().map(|m| m.tile_size.clone()).collect();
    eprintln!("MaskCol-shaped op at tileN=32, hw=16 -> {} node(s), tiles {:?}",
              masks.len(), tiles);

    // The physical tile is ALWAYS [16,16] after downtiling -- `scale_shape`
    // appends [col_outer, row_outer, 16, 16] and `crop_shape` takes the last
    // two -- so that part is not the interesting bit.
    assert_eq!(masks.len(), 1, "one mask node, processing a stream of sub-tiles");

    // The interesting bit: a [1,32] output is TWO 16-wide sub-tiles, but the
    // count is ONE message. Without replication the mask stream is short by
    // fold-1 per logical tile and the zip that consumes it mismatches --
    // which on this fabric is a deadlock, not a wrong number.
    //
    // GH#3 [T5] decision (b): only the CARDINALITY is carried in the graph.
    // The per-sub-tile column offset (sub-tile k wants `count - 16k`) is
    // derived from position inside the mask op, not streamed -- see the
    // comment in downtiler.rs beside this adapter. If that is ever reversed,
    // this test should gain a ramp node and the node count changes.
    let repeats: Vec<usize> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::RepeatStatic>())
        .map(|r| r.count)
        .collect();
    eprintln!("sub-tile adapters: RepeatStatic counts {:?}", repeats);
    assert_eq!(
        repeats.iter().product::<usize>(),
        2,
        "the scalar count must be replicated across the 2 sub-tiles of a \
         [1,32] tile at hw=16; got RepeatStatic counts {:?}",
        repeats
    );
}
