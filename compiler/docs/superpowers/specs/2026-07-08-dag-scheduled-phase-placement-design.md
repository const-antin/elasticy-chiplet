# Automatic DAG-scheduled phase placement

## Problem

`run_phased_placement_with_options` (`hwsim/src/pb_pnr.rs`) already does real,
working time-multiplexed placement across phases — but the caller must
hand-write the phase list (`phases: &[(&str, Vec<usize>)]`), including its
order. Nothing derives that order from the graph itself. The colors
(protobuf `group_id`s, stamped onto `node.meta.context`) that a step program
is already partitioned into form a dependency DAG — if color A's output
feeds color B, A must run before B. We want that DAG built and topologically
sorted automatically, so phase order stops being something a human decides
by hand, and the result placed onto the real (not artificially oversized)
hardware fabric.

## Goal

Given a `.pb` file, automatically:
1. Build the dependency DAG over its colors.
2. Topologically sort it into a valid phase order.
3. Feed that order into the existing phased-placement pipeline, targeting
   `placer::default_fabric()` (10×9 — the fixed fabric already used
   everywhere else in the codebase as the standard target, as opposed to the
   `build_fabric`-oversized approach used for the earlier Gina
   pnr-codegen work).
4. Produce the existing phase/fabric visualization as part of the output.

## Non-goals

- Choosing among multiple valid topological orders to minimize peak tile
  demand — any valid order is acceptable for this pass.
- Automatic recovery if a chosen order doesn't fit `default_fabric()` — fail
  loudly with a diagnostic; a human decides what to do next.
- Modifying `run_phased_placement_with_options` itself, or any of its
  existing 5+ callers.
- Grouping multiple colors into one phase — this pass is one color per
  phase.

## Design

### 1. `derive_topological_phases` (new, in `pb_pnr.rs`)

```rust
fn derive_topological_phases(
    pb_file: &str,
    par_factor: usize,
    options: GraphLoadOptions,
) -> Vec<(String, Vec<usize>)>
```

Runs the exact same prefix `run_phased_placement_with_options` already runs
internally, to get the same `group_ctxs` and `cross_blocked` it would
compute anyway:

1. `load_graph_before_downtile_with_groups_and_options` + `apply_protobuf_colors`.
2. `Downtiler::downtile`.
3. The same cleanup/tree passes (`SiluToExpPass`, `ExpToTaylorPass`,
   `PartitionToTreePass`, `ReassembleToTreePass`, `EagerMergeToTreePass`,
   `BroadcastToTreePass`), then `propagate_contexts` again (contexts can
   shift during downtiling/passes).
4. `run_packing` + `ensure_port_safe`.
5. `placer::detect_cross_context_blocking` on the packed groups, giving
   `cross_blocked: HashMap<usize, HashSet<usize>>` (group → contexts it
   feeds) and `group_ctxs: Vec<usize>` (per-group context).

Then, new logic:

6. Collapse `cross_blocked` + `group_ctxs` into a color-level edge set:
   color A → color B iff some group whose context is A has an entry in
   `cross_blocked` containing a group whose context is B (A ≠ B).
7. Topologically sort the color graph via Kahn's algorithm: repeatedly pick
   the color with no unplaced predecessor and the smallest color id among
   those currently ready (deterministic — a DAG generally has many valid
   linear extensions, and non-deterministic output would be a bad property
   for a research artifact).
8. If any color remains unplaceable once no color is ready (a cycle), panic
   with a diagnostic listing the stuck colors and one example edge among
   them — these "colored phases" don't actually form a DAG for this graph.
9. Return `vec![(format!("color_{ctx}"), vec![ctx]); one per color]` in
   topological order.

The full prefix computation (steps 1–5) is thrown away after step 9 — only
the derived phase list survives. This duplicates the load→downtile→pack
prefix that `run_phased_placement_with_options` will redo internally in
step 2 below, but that prefix is a small fraction of total wall-clock time
next to placement annealing (confirmed this session: for a similarly-sized
graph, the full pipeline including annealing took ~144–150s while
load+downtile+pack alone is a few seconds). Recomputing it once rather than
threading precomputed state through a modified `run_phased_placement_with_options`
avoids touching a function that 5+ existing tests already depend on for
their own hand-written phase lists.

### 2. `run_dag_scheduled_placement` (new, in `pb_pnr.rs`)

```rust
fn run_dag_scheduled_placement(pb_file: &str, par_factor: usize, options: GraphLoadOptions) {
    let owned_phases = derive_topological_phases(pb_file, par_factor, options.clone());
    let phases: Vec<(&str, Vec<usize>)> = owned_phases.iter()
        .map(|(name, ctxs)| (name.as_str(), ctxs.clone()))
        .collect();
    run_phased_placement_with_options(pb_file, par_factor, &phases, options);
}
```

`run_phased_placement_with_options` is called unmodified. Its existing
behavior is reused as-is:
- Fabric: `placer::default_fabric()` (already hardcoded inside it).
- Fit failure: whatever it already does today — its pre-placement step
  (`.expect("ran out of tiles for backward-blocking group")`) and
  per-context demand checks already panic if something doesn't fit. No new
  fit-checking logic is added by this change.
- **Visualization, for free**: it already calls `write_phase_graph_html`
  (`pb_pnr.rs:2595`) at the end, writing
  `{base}_p{par_factor}_phase_graph.html` — a fabric grid showing groups at
  their actual placed tile, plus a phase-colored program graph, with
  context/phase filter controls already built in. Since we call the
  function unmodified, this artifact is produced automatically.

### 3. Test

Wires this to `examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb`
(confirmed this session: 15 distinct colors with substantial node counts —
17, 17, 9, 6, 6, 8, 4, 4, 2, 16, 4, 4, 2, 4, 2 — a real, non-trivial
dependency structure to build a DAG from). This file lives in
`elasticy-rebuttal/examples/` (one level above `hwsim/`, confirmed via a
direct `std::env::current_dir()` check during `cargo test` — a completely
separate tree from `hwsim/examples/`, which is what `pb_pnr.rs`'s own
existing tests like `attention_layernorm.pb` use). Referenced the same way
the existing Gina-specific test file does: `"../examples/full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb"`.

Given `run_phased_placement_with_options` is called unmodified and already
has test coverage (`attention_layernorm_phased_3phase_pnr`, verified passing
this session after the `expand_blocked_phases` fix), the new test's job is
narrower: confirm `derive_topological_phases` produces a valid, non-empty,
cycle-free phase list for this specific graph, and that the full
`run_dag_scheduled_placement` run completes without panicking (i.e., the
auto-derived order actually fits `default_fabric()`).

## Testing

- Unit-level: a `derive_topological_phases`-only test with a small synthetic
  graph (or a fixture using the same pattern as `expand_blocked_phases`'s
  unit tests) confirming the topological order is valid and deterministic.
- Integration: `run_dag_scheduled_placement` against
  `full_decode_stitched/tile_d_32/full_decoder_tile_d_32.pb`, asserting no
  panic and that the visualization HTML file gets written.
- If the auto-derived order for this specific graph doesn't fit
  `default_fabric()`, that's a real finding to report, not a bug to
  silently work around — per the "fail loudly" decision, this is expected
  behavior, and the test should surface the panic's diagnostic rather than
  catch and hide it.
