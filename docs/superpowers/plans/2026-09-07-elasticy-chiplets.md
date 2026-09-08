# Elasticy Chiplets Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** Build independently compiled chiplets, enforce Python shard placement, and measure two fixed mappings under runtime link throttling, followed by decode attention.

**Architecture:** Optional domain/shard ownership flows through existing IR and lowering. Constrained annealing maps onto tiled local fabrics. A BSV top connects independently synthesized systems with runtime directional bandwidth arbiters.

**Tech Stack:** Python 3.11, protobuf/prost, Rust hwsim, BSV/Bluesim, pytest, matplotlib.

**Spec:** ../specs/2026-09-07-elasticy-chiplets-design.md

## Global Constraints

- Isolated feature/elasticy-chiplets worktrees only; preserve normal checkout and existing branches.
- Same domain/shard means same chiplet; sibling shards mean different chiplets; no physical Python pinning.
- Initial chiplet_grid_x=2, chiplet_grid_y=2, GRID_N=1; every hardware parallel_factor=1.
- Eight independent budgets per chiplet; only physical data transfers are throttled, never credit returns.
- One retained credit per port; demand-driven round-robin; no accumulating shared pool.
- Fixed placement/routing/executable during each hex-driven Bluesim sweep.
- X=[16,K], identical dimensions/data across mappings; begin K=N=1024.
- One off-chip read and write credit per cycle per chiplet; degradation threshold 1.2x baseline.
- Target September 8 04:00 Pacific; use measured pilot timings, not promises.

### Task 1: Python ownership and IR propagation

Files: step_tl/src/step_py/ops.py; step_tl/src/utils/export_util.py; step_tl/step_perf_ir/proto/ops.proto; generated bindings; hwsim/src/simple_step_perf_parser.rs; hwsim/src/hwsim/graph/nodes.rs; lowering passes; step_tl/tests/test_chiplet_placement.py.

Interface: optional ChipletPlacement(domain:uint32, shard:uint32) on StepOps and protobuf Operation; optional equivalent Rust NodeMeta field. Public fluent annotation `op.on_chiplet(domain=0, shard=1)` returns the same operator. No placement semantics attached to group_id.

- [ ] Write serialization tests for tagged zero IDs, untagged old graphs, invalid negative/overflow IDs and conflicting reannotation. Expected tagged pair `(0,1)` survives round trip while group_id stays unchanged.
- [ ] Run `python3.11 -m pytest step_tl/tests/test_chiplet_placement.py -q` with local PYTHONPATH, confirm missing feature failure.
- [ ] Implement the validated annotation and optional protobuf message with a fresh field number; regenerate bindings using repository tooling.
- [ ] Stamp every parser-created descendant and propagate alongside NodeMeta through downtiling. Test clone/expansion against literal ownership `(7,2)`.
- [ ] Run Python tests and relevant Rust tests; inspect every metadata-resetting lowering site before marking complete.
- [ ] Review and commit only task-owned files on isolated branches.

### Task 2: Chiplet fabric and constrained annealing

Files: hwsim/src/hwsim/passes/fabric.rs; placer.rs; packing entry points; hwsim/src/phased_pnr.rs; parser CLI/config integration.

Interface: global tile coordinate -> chiplet coordinate via local fabric width/height. Optional chiplet topology and traffic penalty parameters; defaults preserve existing single-fabric behavior.

- [ ] Test a 2x2 fabric: same shard's IO/GEMM occupy different compatible tiles on one chiplet; four sibling shards use four chiplets; five siblings fail explicitly.
- [ ] Test independent domains can reuse chiplets, and incompatible tags cannot be packed together.
- [ ] Add tiled fabric construction and ownership-aware packing constraints.
- [ ] Enforce ownership during initialization, annealing moves/swaps, and final legality validation, retaining simulated annealing's choice of chiplet mapping.
- [ ] Add configurable cross-chiplet traffic-volume cost; test a crossing edge costs more than a local edge with otherwise equal cost.
- [ ] Run placer/packing regression tests, review, and commit task files.

### Task 3: Location-local scheduler identities

Files: hwsim/src/hwsim/passes/packed_codegen.rs; codegen_config.rs; hwsim/src/hwsim/elasticy/fabric_builder.rs; elasticy/src/Parameters.bsv; Scheduler/Scheduler.bsv; location-sensitive memory/table/trace consumers.

Interface: allocator consumes global group IDs and placed locations, emits dense local IDs; capacity is configurable with target 10.

- [ ] Test placements A,B,A produce local IDs 0,0,1; 11 streams on A fail with capacity 10; ten on each of two locations pass.
- [ ] Audit all uses of existing per-type IDs, especially backing memory, acknowledgments, table filenames, trace correlation, and cache virtual addresses.
- [ ] Replace per-type counters with per-location allocation and consistently update destination IDs; preserve separate globally unique graph/storage identities where required.
- [ ] Add hardware bounds guards for non-power-of-two scheduler slot counts; test capacity rather than merely truncating IDs.
- [ ] Run codegen roundtrip and scheduler regression tests, review, and commit.

### Task 4: Runtime directional bandwidth arbiters

Files: new elasticy/src/Interconnect/ChipletBandwidth.bsv; new elasticy/test/Interconnect/ChipletBandwidthTest.bsv; relevant build registration.

Interface: side/direction arbiter consumes per-port demand and transfer completion, grants up to C ports every P cycles, stores at most one grant per port. Link transfer requires ingress, egress and flow-control readiness.

- [ ] Write executable BSV tests: C=1/P=4 grants no unbounded idle credit; C=2/P=1 serves two distinct waiting ports; four waiting ports rotate fairly; blocked port retains at most one grant.
- [ ] Implement parameter loading from chiplet_bandwidth.hex, with explicit baseline bypass and invalid-period diagnostics.
- [ ] Verify independent direction/side settings and that credit-return connectivity is never gated.
- [ ] Reuse one compiled test executable with two hex configurations and confirm different transfer timings.
- [ ] Review and commit.

### Task 5: Independently compiled chiplet system

Files: new elasticy/src/System/ChipletSystem.bsv; ModernHeteroSystem.bsv; ModernHeteroSystemImports.bsv; synthesis wrappers/build targets; new chiplet system smoke test.

- [ ] Audit existing synth boundary ports and global coordinate widths against actual fabric dimensions.
- [ ] Connect 2x2 independently synthesized ModernHeteroSystem instances at GRID_N=1, correct offsets, top-level instruction programming and global completion.
- [ ] Place Task 4 shapers on data boundaries and direct connections on credit boundaries; each chiplet owns a separate off-chip hub with one read/write grant per cycle.
- [ ] Build a minimal cross-boundary data/credit smoke test; measure and record compile wall time before launching large examples.
- [ ] Check global addresses and backing-store identities do not alias across chiplets; verify all instances terminate.
- [ ] Review and commit.

### Task 6: GEMM examples and overnight sweeps

Files: new example/programs/tiny_linear_chiplet_row.py; tiny_linear_chiplet_spatial.py; step_tl/src/step_py/kernels/linear.py; new scripts/sweep_chiplet_bandwidth.py; example output artifacts and tests.

- [ ] Add kernel annotation options and tests for ownership of GEMMs/readers/helper nodes, with unchanged default graphs.
- [ ] Build equal seeded X=[16,1024], W=[1024,1024] row-TP4 and spatial2x2 examples; spatial uses private weight readers and spatial activation reads.
- [ ] Run step-perf numerical comparisons with torch and inspect compiled placement legality.
- [ ] Run baseline and one throttled Bluesim pilot sequentially; estimate 8–10 point wall cost and choose common dimensions that fit remaining time.
- [ ] Implement a sweep runner that edits only runtime hex, invokes an existing executable, hashes executable/instructions/placement, records cycles/correctness/timeouts to CSV, and plots normalized cycles with 1.2x threshold.
- [ ] Verify both mappings numerically in Bluesim and execute practical sweep; do not report incomplete runs as measurements.
- [ ] Review artifacts and commit reproducible commands/results.

### Task 7: Follow-on decode attention

Files: inspect step_tl feature/combined-sequence-kv-tp and matching parent example/programs/dynamic_combined_elasticy_tp implementation; add a chiplet-specific example in this worktree and tests.

- [ ] Inspect source branches read-only with `git show` and identify required kernel/example revisions; port required files without switching or mutating those branches.
- [ ] Add ownership annotations for sequence/K/V shards and helper reductions while preserving global denominator and late V reassembly.
- [ ] Run small numerical comparison against original attention/reference, including combined sequence/KV degrees, before hardware lowering.
- [ ] Compile legal chiplet placement and run small Bluesim case to numerical completion; report any remaining scale/runtime limitations separately.
- [ ] Review and commit follow-on independently from GEMM sweeps.

### Task 8: Final verification and handoff

- [ ] Run focused regression suites and inspect per-task reviews across parent/submodules.
- [ ] Report absolute worktree path, commits, measurements, deadline-driven workload choices, and unverified items.
- [ ] Keep worktree and source branches intact; no push or PR without user request.
