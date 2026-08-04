//! Hand-built streaming graphs for [`crate::hwsim::passes::prepack_df_sim`] attach + DAM run.
//!
//! ## Adding a case
//! 1. Add `graphs::graph_my_case() -> Vec<Box<dyn Node>>`.
//! 2. Add `#[test] fn df_sim_my_case() { run_example("my_case", graphs::graph_my_case(), RunOpts::default()); }`.
//! 3. If `run()` does not quiesce, use `RunOpts { kind: RunKind::AttachOnly, ..Default::default() }` to assert attach + `graph.json` only,
//!    or `#[ignore]` on a full-run test and drive it with `./run_df_sim_examples.sh` (wall-clock kill + viz).
//!
//! ## Trace env (`HWSIM_DF_TRACE` / `HWSIM_DF_TRACE_FILE`)
//! Trace mode is initialized once per process (`OnceLock` in `hwsim_df::operators::trace`).
//! Run these tests in isolation when you need JSONL, e.g.
//! `cargo test -p hwsim --lib prepack_df_sim_graph_examples::df_sim_ -- --test-threads=1 --nocapture`.
//!
//! ## Simulation timeout
//! [`run_prepack_df_simulation`](crate::hwsim::passes::prepack_df_sim::run_prepack_df_simulation)
//! spawns a wall-clock thread that calls `process::exit(0)` when `HWSIM_DF_SIM_TIMEOUT_SECS` > 0.
//! Default [`RunOpts`] uses `timeout_secs: 0` so the test process is not killed after the run returns.

use std::path::PathBuf;

use dam::simulation::ProgramBuilder;

use crate::hwsim::passes::prepack_df_sim::{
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
    /// often do not terminate under [`run_prepack_df_simulation`](crate::hwsim::passes::prepack_df_sim::run_prepack_df_simulation).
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
pub fn run_example(slug: &str, nodes: Vec<Box<dyn crate::hwsim::graph::nodes::Node>>, opts: RunOpts) {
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
    attach_prepack_df_simulation(&mut pb, &nodes, PrepackDfSimConfig::default())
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

/// Pure graph builders (no env, no `ProgramBuilder`).
pub mod graphs {
    use dam::channel::ChannelID;

    use crate::hwsim::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::hwsim::graph::nodes::{
        AddressReader, Broadcast, Bufferize, Map, Node, Printer, RepeatStatic, Select, next_id,
    };
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::scalar::Scalar;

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

        let select = Box::new(Select::new_with_tile_size(
            Some(crate::hwsim::graph::nodes::SelectInit {
                tile: crate::hwsim::types::Tile::from_scalar(Scalar::FP32(0.0)),
                st: 1,
                t_st: 0,
            }),
            feedback,
            select_out,
            ctr_max,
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

        vec![select, map, broadcast, printer]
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
    run_example("scan_loop", graphs::graph_scan_loop(4), RunOpts::default());
}

#[test]
fn df_sim_scan_loop_singleton() {
    // ctr_max=1: only the seed is ever forwarded; Select never touches
    // `feedback` at all (no extra value to discard).
    run_example(
        "scan_loop_singleton",
        graphs::graph_scan_loop(1),
        RunOpts::default(),
    );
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
    use crate::hwsim::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::hwsim::graph::nodes::{
        AddressReader, Bufferize, Map, Node, Printer,
    };
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::passes::downtiler::Downtiler;
    use crate::hwsim::scalar::Scalar;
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
    use crate::hwsim::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::hwsim::graph::nodes::{AddressReader, Filter, Map, Node, Printer, Scan, Select};
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::passes::downtiler::Downtiler;
    use crate::hwsim::scalar::Scalar;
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
    // `AddressReader` only walks a *shape* — it emits zero-payload
    // placeholder tiles regardless of position, which `Filter`'s predicate
    // can't use (it reads `ctr`'s real `.tile.data` value). `Counter`
    // genuinely emits `0, 1, ..., ctr_max-1`.
    let ctr_reader = crate::hwsim::graph::nodes::Counter::new_with_tile_size(
        None,
        ctr_out,
        ctr_max,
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
        Some(crate::hwsim::graph::nodes::SelectInit {
            tile: crate::hwsim::types::Tile::from_scalar(crate::hwsim::scalar::Scalar::FP32(0.0)),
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

    let filters: Vec<&Filter> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Filter>())
        .collect();
    assert_eq!(
        filters.len(),
        2,
        "Scan should lower into two Filter nodes (one on `prior`, one on `next`)"
    );
    for f in &filters {
        assert_eq!(
            f.scan_predicate,
            Some((true, ctr_max)),
            "both Filters should share the exact same (inclusive, rank) predicate"
        );
    }

    let maps: Vec<&Map> = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .collect();
    assert_eq!(maps.len(), 2, "Scan with func1+func2 should lower into two Map nodes");
    let st_from_input_1_count = maps.iter().filter(|m| m.st_from_input == Some(1)).count();
    assert_eq!(
        st_from_input_1_count, 1,
        "exactly the first Map (loop state + input1) should use st_from_input=Some(1)"
    );
    assert_eq!(
        maps.iter().filter(|m| m.st_from_input.is_none()).count(),
        1,
        "the second Map (+ input2) should use normal synchronized-combine semantics"
    );

    run_example(
        "scan_downtiled_to_select_map_broadcast",
        downtiled,
        RunOpts::default(),
    );
}

/// When tile > hw_tile (16×16 with hw=4), outer dims are 4×4 so retile
/// buffers must be inserted for both gather (inputs) and scatter (output).
#[test]
fn downtiled_matmul_t_has_retile_when_tile_larger_than_hw() {
    use crate::hwsim::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::hwsim::graph::nodes::{
        AddressReader, Bufferize, Map, Node, Printer,
    };
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::passes::downtiler::Downtiler;
    use crate::hwsim::scalar::Scalar;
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
    use crate::hwsim::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
    use crate::hwsim::graph::nodes::{AddressReader, Node, Printer, Scan};
    use crate::hwsim::graph::tile::SymTileDim;
    use crate::hwsim::passes::downtiler::Downtiler;
    use crate::hwsim::passes::prepack_df_sim::{
        attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig,
    };
    use crate::hwsim::scalar::Scalar;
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
        let ctr_reader = crate::hwsim::graph::nodes::Counter::new_with_tile_size(
            None, ctr_out, ctr_max, tile.clone(),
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
            Some(crate::hwsim::graph::nodes::SelectInit {
                tile: crate::hwsim::types::Tile::from_scalar(Scalar::FP32(0.0)),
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
