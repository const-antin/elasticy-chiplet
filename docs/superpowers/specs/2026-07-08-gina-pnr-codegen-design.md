# Gina graphs through the real pb_pnr flow, to Bluespec codegen

## Problem

`hwsim/src/test/parse_updated_graphs_from_gina.rs` parses Gina-exported `.pb`
graphs and runs them through `load → PushTranspose → Downtiler::downtile →
prepack dataflow simulation → viz.html`. It never exercises packing,
placement, or Bluespec codegen, so it gives no signal on whether these graphs
can actually reach `PackedConfigs.bsv` — the real deliverable of the
`pb_pnr` flow (`hwsim/src/bin/pnr.rs`).

## Goal

Get one Gina graph through the full pipeline as far as `run_bluespec_codegen`
writing `PackedConfigs.bsv` to disk. Success is Rust-side only: the codegen
call completes without panicking and the file exists and looks like real BSV.
No `bsc` compilation, no wiring into the `elasticy-*` hardware repos — that is
explicitly out of scope for this pass.

Placement in the real design relies on folding multiple graph phases onto
the same physical tiles over time (via `order_idx` per phase) to keep the
fabric small. That folding logic doesn't exist yet. For this pass we run the
whole graph as a single, unfolded phase and accept an oversized fabric as a
result — this is a known, temporary simplification to unblock pipe-cleaning
the flow end to end; phase folding is future work, not part of this change.

## Non-goals

- Phase folding / `order_idx` assignment.
- Compiling the emitted `.bsv` with `bsc`.
- Running this for all 12 existing `dfsim_test!` examples (start with one).
- Changing dfsim/visualization behavior in any way.

## Design

### 1. Promote two helpers to shared, public functions

Two pieces of logic needed for packing/placement currently exist as private,
diverging copies:

- `ensure_port_safe` — a simple version private to `bin/pnr.rs`, and a more
  thorough version (handles meta-singleton repair and post-trim
  elementwise consolidation) private to `pb_pnr.rs`'s test module.
- `build_fabric` — private to `bin/pnr.rs`, auto-sizes a `CgraFabric` to fit
  a `HashMap<TileType, usize>` demand. Because it computes demand by giving
  every packed group its own tile (no context/phase sharing), it already
  produces the "unfolded, oversized" fabric this pass needs — no separate
  oversizing hack required.

Action: move the thorough `ensure_port_safe` and the existing `build_fabric`
into `hwsim/src/simple_step_perf_parser.rs` as `pub fn`s, alongside
`run_packing` / `run_placement_with_fabric` / `run_bluespec_codegen`. Update
`bin/pnr.rs` to call the shared versions and delete its private copies. This
ends the copy-drift between the two `ensure_port_safe` implementations.

### 2. New test entry point

Add to `hwsim/src/test/parse_updated_graphs_from_gina.rs`:

```
fn pnr_codegen_example_pb(pb_path: &str) {
    // load → PushTranspose → downtile (mirrors parse_downtile_dfsim_and_emit_viz)
    let nodes = load_graph_before_downtile(pb_path);
    let nodes = PushTranspose::push_transpose(nodes);
    let graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

    // cleanup / tree passes (matches bin/pnr.rs::run_pipeline)
    let graph = SiluToExpPass::run(graph);
    let graph = ExpToTaylorPass::run(graph);
    let graph = PartitionToTreePass::run(graph, max_fan);
    let graph = ReassembleToTreePass::run(graph, max_fan);
    let graph = EagerMergeToTreePass::run(graph, 2);
    let graph = BroadcastToTreePass::run(graph, max_fan);

    // pack
    let (nodes, packed_groups) = run_packing(graph, "packing_sweep_results_multi_detailed.csv");
    let safe_packed = ensure_port_safe(&nodes, packed_groups);

    // fabric + placement — unguarded, matching bin/pnr.rs and
    // run_pb_pnr_with_options (only codegen is treated as best-effort there,
    // never placement); see "Error handling" below
    let (groups, _) = placer::extract_problem(&nodes, &safe_packed);
    let mut demand: HashMap<TileType, usize> = HashMap::new();
    for g in &groups {
        *demand.entry(g.tile_type).or_insert(0) += 1;
    }
    let fabric = build_fabric(&demand);
    let placement = run_placement_with_fabric(&output_name, &nodes, &safe_packed, Some(fabric));

    // codegen — also unguarded: this test's whole point is verifying codegen
    // succeeds, so a panic here should fail the test directly
    run_bluespec_codegen(&output_name, hardware_tile_size, &nodes, &safe_packed, Some(&placement.state.pos));

    let bsv_path = out_dir.join("PackedConfigs.bsv");
    assert!(std::path::Path::new(&bsv_path).exists(), "...");
    let contents = std::fs::read_to_string(&bsv_path).unwrap();
    assert!(contents.contains("package PackedConfigs;"), "...");
}
```

This runs in-process — unlike the dfsim path, none of `run_packing`,
`ensure_port_safe`, `run_placement_with_fabric`, or `run_bluespec_codegen`
call `process::exit`, so no subprocess isolation is needed here.

### 3. One test, one example

```
#[test]
#[ignore]
fn parse_pnr_codegen_full_decode_stitched_tile_d_32() {
    pnr_codegen_example_pb("../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb");
}
```

Same `#[ignore]` convention as the existing `dfsim_test!` entries (run via
`cargo test -- --ignored <name>`). Independent of the existing dfsim test for
the same graph — a codegen regression and a simulation regression should be
able to fail independently. Extending to the other 11 examples is a
follow-up once this one is proven out.

## Error handling

`run_placement_with_fabric` panics (via `assert!`) if the fabric doesn't
have enough tiles of some type — a real possibility on some graphs even
with the unfolded `build_fabric`, since we're deliberately not solving the
folding problem in this pass. Both existing reference implementations
(`bin/pnr.rs`'s `run_pipeline` and `pb_pnr.rs`'s `run_pb_pnr_with_options`)
let that panic propagate uncaught and only wrap the *codegen* call in
`catch_unwind`, treating codegen (not placement) as the best-effort step.
This design follows that same convention: placement runs unguarded, and
since this test's whole purpose is confirming codegen succeeds, codegen
also runs unguarded rather than being made best-effort — a codegen panic
should fail the test directly with a clear message, not be swallowed.

If a real Gina example's demand doesn't fit even the unfolded fabric, the
documented escape hatch is to catch that specific panic and call
`run_bluespec_codegen` with `placement: None` (codegen explicitly supports
this, emitting `tagged Invalid` for every group) — add this only if a test
actually hits the problem, not speculatively.

## Resource utilization reporting

Most of this already exists and just needs to be surfaced, not built:
`build_fabric` prints the fabric's actual per-type tile capacity
(`CU=N, MMU=N, PMU=N, MU=N, IO=N`), and `run_placement_with_fabric` prints
type demand, an ASCII placement grid (`PlacementResult::print_ascii`), a
per-link congestion heatmap (`print_congestion_heatmap`), and the annealing
cost convergence (`print_cost_history`) — all via `println!`, so they show up
whenever the test is run with `--nocapture`.

The one thing not already computed is demand-vs-capacity utilization per
tile type. `pnr_codegen_example_pb` will print that explicitly right after
sizing the fabric:

```
for (ty, &need) in &demand {
    let have = fabric.type_counts().get(ty).copied().unwrap_or(0);
    println!("  {:?}: {}/{} tiles ({:.0}%)", ty, need, have, 100.0 * need as f64 / have as f64);
}
```

## Testing

- `cargo test -p hwsim --lib -- --ignored --exact parse_updated_graphs_from_gina::parse_updated_graphs_from_gina::parse_pnr_codegen_full_decode_stitched_tile_d_32 --nocapture`
  (the module is nested twice — see the existing `dfsim_test!` macro's comment
  in the same file for why).
- Confirms `PackedConfigs.bsv` is written under
  `target/parse_updated_graphs_from_gina/tile_d_32/full_decoder_tile_d_32/`
  (keyed on the `.pb`'s immediate parent directory name + file stem, not its
  full example-family path) and contains `package PackedConfigs;`. Verified:
  a real run produced a 136,435-byte, 1597-line file with 126 packed group
  configs.
- Existing `dfsim_test!` tests and `push_transpose_rewrites_matmul_and_flips_address_readers`
  are unaffected.
