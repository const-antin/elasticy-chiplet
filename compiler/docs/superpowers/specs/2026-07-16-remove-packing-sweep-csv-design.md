# Replace packing-sweep CSV with a fixed Rust group set

Date: 2026-07-16

## Problem

`run_packing(...)` (the universal packing entry point, ~20 call sites) reads
`packing_sweep_results_multi_detailed.csv` to recover the "winning" set of
`GroupTemplate`s from a prior offline sweep, then packs the graph with them.
When that CSV is absent the run hard-panics:

```
thread 'main' panicked at src/hwsim/passes/packed_packing.rs:1058:54:
ERROR REREADING CSV: Os { code: 2, kind: NotFound, ... }
```

The sweep + CSV round-trip is an unwanted dependency. We want packing to use a
fixed, explicit set of groups defined in Rust, and to delete the sweep/CSV
machinery entirely.

## Key finding

The bluespec template files are **auto-generated from the Rust side**, not the
reverse. `template_gen.rs` takes the packed groups and emits
`Reconfigurable_*.bsv` + `Reconfigurable_Any.bsv`; `packed_codegen.rs` emits the
concrete `PackedConfigs.bsv`. The CSV was only *selecting which* generated
templates to use. So "the groups defined in bluespec" originate in Rust — the
clean fix is a single canonical `Vec<GroupTemplate>` in Rust that drives both
packing and bluespec generation.

## Decision

- Canonical group set = the **4 groups currently in `Reconfigurable_Any.bsv`**.
- Drop the `csv_filename` parameter from `run_packing` (update all call sites).
- Full teardown of the sweep + CSV read/write + parametric template generators.
- Also remove the bluespec **template** generator (`template_gen.rs`, which emits
  `Reconfigurable_*.bsv` + `Reconfigurable_Any.bsv`). Those template packages are
  now hand-maintained; only `PackedConfigs.bsv` is generated going forward (via
  `packed_codegen.rs`, which is kept). `packed_codegen` already requires the
  hand-maintained template files to exist and imports `Reconfigurable_Any`.

## The canonical group set

A `GroupTemplate` is `{ name: String, types: Vec<NodeType>, connections:
Vec<(from, to, cap)> }` where a connection `(-1, 0, _)` is the external input and
`cap` is the legacy capacity `4`. The 4 groups (types/connections identical to
what the old generators produced, so packing behavior is unchanged):

| name | types | connections |
|---|---|---|
| `IO_3META` | IO, Meta, Meta, Meta | (-1,0),(0,1),(1,2),(2,3),(3,4) |
| `PMU_3META_COMPUTE` | PMU, Meta, Meta, Meta, ElementWise | (-1,0),(0,1),(1,2),(2,3),(3,4),(4,5) |
| `MATMUL_0PRE_0POST` | Matmul, ElementWise | (-1,0),(0,1),(1,2) |
| `COMPUTE_DIRECT` | ElementWise, ElementWise, Meta | (-1,0),(0,1),(1,2),(2,3) |

All edge capacities are `4`.

Coverage: the groups start with IO / PMU / Matmul / ElementWise and absorb Meta,
covering every `NodeType`. No auto-fill fallback is needed.

## Changes

### Add
- `packed_packing.rs`: `pub fn hardware_groups() -> Vec<GroupTemplate>` returning
  the 4 groups above. Single source of truth for packing. (Bluespec *template*
  generation is being removed, so this drives packing only; `packed_codegen.rs`
  consumes packing output, not this list.)

### Rewire
- `simple_step_perf_parser.rs`: `run_packing(nodes: NodeVec) -> (NodeVec,
  PackedGroups)` becomes `pack_graph_with_best_templates(nodes,
  &hardware_groups())`. No CSV, no rescore.
- All ~20 `run_packing(x, "packing_sweep_results_multi_detailed.csv")` call sites
  → `run_packing(x)`.

### Delete
- Whole module `src/hwsim/passes/packing_sweep.rs` and its `pub mod
  packing_sweep;` registration in `src/hwsim/passes/mod.rs`.
- In `packed_packing.rs`: `rescore_and_display`, `rescore_from_csv`,
  `save_results_to_csv`, `save_detailed_csv`, `save_results_to_file`,
  `generate_all_template_variants`, `generate_templates_with_limits`,
  `gen_pmu_variants` / `gen_io_variants` / `gen_compute_variants` /
  `gen_matmul_variants`, `TemplateLimits`, `build_template_by_name`,
  `PackingMetrics::score` (and `PackingMetrics` itself if it becomes unused).
- The sweep block in `simple_step_perf_parser.rs` (~line 4489,
  `run_template_sweep_multi_with_threads`).
- Whole module `src/hwsim/passes/template_gen.rs` and its `pub mod template_gen;`
  registration in `src/hwsim/passes/mod.rs`.
- In `simple_step_perf_parser.rs::run_bluespec_codegen_with_phases`: the
  `GenerateTemplatesPass` import + the two lines that regenerate templates
  (`GenerateTemplatesPass::new("")` / `run_if_changed_from_groups`). The rest of
  that function (the `ConvertPackedToDynamicBluespecPass` that emits
  `PackedConfigs.bsv`) stays. `run_bluespec_codegen` just delegates here, so both
  paths are covered.

### Reword
- `packed_codegen.rs` lines 1085 & 1090: the two panic messages that say "run
  GenerateTemplatesPass first" — reword to state the `Reconfigurable_*.bsv` /
  `Reconfigurable_Any.bsv` template files must exist (they are hand-maintained).
  Keep the existence guard itself.

### Kept untouched
- Packer core: `build_packing_ctx`, `pack_graph_with_templates`,
  `pack_graph_with_templates_ctx`, `pack_graph_with_best_templates`.
- `packed_codegen.rs` — still generates `PackedConfigs.bsv` from packing output
  (only its two panic messages are reworded).

## Verification

- `cargo build` (was: E-nnnn from missing sweep symbols; expect clean).
- Run a packing entry point (e.g. a `pnr` / parser path) on an example graph and
  confirm it packs without the CSV and produces groups.
- Confirm no lingering references to the deleted symbols / the CSV filename.

## Out of scope

- Changing the packing algorithm or group compositions.
- Regenerating/altering existing checked-in `Reconfigurable_*.bsv` /
  `PackedConfigs.bsv` files beyond what normal generation produces.
