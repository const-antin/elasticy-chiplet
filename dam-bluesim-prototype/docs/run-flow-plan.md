# Cached DAM run_flow implementation plan

> Use superpowers:subagent-driven-development for the independent implementation
> tasks and a final review. Work in the current authorized workspace; no commits
> or unrelated dirty-file cleanup. Spec: [run-flow-design.md](run-flow-design.md).

Goal: run_flow composes cached Bluesim chiplets in DAM for runtime mesh sizes,
with bandwidth controls and normal completion/output reporting.

## Tasks

- [x] Generalized cached-node build and protocol (worker agent): new NodeWorker,
  BSV wrapper/native bridge and build_node.py following the exact interface in
  the spec. Preserve old demo protocol. Check >64 lanes and actual GRID_N=1
  execution, then a GRID_N=2 wide-interface build/typecheck (full compute run deferred). Emit model.json and per-build hashes.
- [x] DAM fabric runtime (runtime agent): fabric.rs and fabric_bandwidth.rs;
  dynamic mesh geometry, global writer, paired bandwidth budgets, bounded-epoch
  completion and safe failure propagation. Add focused Rust tests including the
  production BSV budget trace comparison. Do not edit worker protocol files.
- [x] Flow/cache integration (root): scripts/dam_backend.py plus small run_flow
  dispatch changes, explicit backend CLI, build/cache keys and integrity checks,
  runtime config, asset working directory, process-group timeout and merged logs.
  Add focused Python integration/cache tests without changing legacy defaults.
- [x] End-to-end validation (root, after dependencies): build release driver,
  validate original demo regression, execute real tiny_linear GRID_N=1 on2x2,
  then4x4 with unchanged node hashes. Exercise limited bandwidth and bypass.
  Preserve output evidence and record actual limitations.
- [x] Final independent review, resolve concrete findings, update docs and
  provide exact reusable commands. Keep earlier4x4 benchmark work separate.

## Interface checks before integration

```text
build_node.py --grid-n 1 --build-dir /absolute/cache/key --opt-level 0 --jobs 10
dam-bluesim-demo fabric /absolute/run/config.json
run_flow.py PROGRAM -e --chiplets --elasticy-backend dam --chiplet-grid-x 4 --chiplet-grid-y 4
```

Cache tests must assert that a second run with different mesh/bandwidth/program
does not invoke build_node, while changes to hardware sources or corrupt binaries
cause a rebuild. Runtime tests must reject partial completion at the cycle cap and
must terminate peers when any worker fails.

Validation evidence and remaining coverage limits: [run-flow-validation.md](run-flow-validation.md).
