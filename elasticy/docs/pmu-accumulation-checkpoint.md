# Accumulation work checkpoint

Updated 2026-09-24. Step 4 has passed final qualification.

## Final status (supersedes progress entries below)

All 279 focused cases pass. Full shuffle57 and throughput120 exactly match
step3 performance. Evidence: `test/results/virtual-accum-owner/tail-validity/`.
The remote runner includes all four delayed-link/page-reuse combinations;
its final 54-case run passes. No step-4 tests remain running.
Steps5/6 remain separate, and #54 remains open.


## Locations and published baseline

- Active worktree: `/private/tmp/elasticy-pmu-accum`, branch `main`.
- Original user checkout remains on `feat/cache`, untouched.
- Published step 3: `029895dc08547bf962340a46c965b23347ef462e`; #73 closed.
- Step 4 owner execution and tests are checkpointed here; full qualification is running.
- Steps 5/6 are not implemented in production. User explicitly authorized debugging
  and fixing the preexisting parallel bugs while step-4 qualification runs, and
  requested regular checkpoints in case credits run out.

## Step 4 performance fix

The slow candidate initialized a leased page's physical tail via the body-link
RegFile write port. Its lease-grant rule acquired 62 blockers rather than five,
including ordinary link publication. This affected ordinary neighbor spill, not
only accumulation. Local-only shuffle (including local OC) remained identical.

Current hardware replaces that write with a per-page pending bitmap. Grant and
publication use independent masks merged each cycle. All ordinary/atomic reads
and eviction see effective pending metadata through readNextKind. Tail writes
clear the bit; small-pool direct initialization also clears it on page reuse.
The bitmap is physical-page state and must survive owner reconfiguration.

Evidence before the small-pool initialization cleanup (v1):
- All nine focused standalone shuffle cases match step 3 in every result field:
  `/private/tmp/pmu-tail-mask-shuffle-focused/results.json`.
- All 50 remote accumulation cases pass: `/private/tmp/pmu-tail-mask-remote`.
- Ordinary neighbor/off-chip replay: store complete 4662 -> 3705 cycles;
  final output 13757 -> 12800, all 4256 outputs correct. Logs:
  `/private/tmp/pmu-tail-{before,mask}-replay-build.log`.
Final hardware (v2) adds small-pool marker clearing:
- Host14 and remote50 pass; ongoing runner has moved to wide suite.
- Nonaccumulating neighbor retile: 16363 -> 15669 cycles, all 4096 values/stops
  pass. `/private/tmp/pmu-tail-{before,v2}-retile-build.log`; identical fixtures
  except the hardware, with cycles added to PASS output in scratch copies.

## Running qualification; DO NOT change main hardware yet

Hardware hashes frozen in `/private/tmp/pmu-tail-v2-source-hashes.json`.

- Full throughput: `/private/tmp/pmu-throughput-tail-v2`, log with `.log` suffix,
  work snapshot with `-work` suffix. Tool session 7122. 120 points, early points
  passing, no failures. Its model is already built from the frozen source.
- Full shuffle: `/private/tmp/pmu-shuffle-tail-v2`, same suffix conventions,
  session 35767. 57 cases, early results identical to step 3.
- Focused suites sequentially: `/private/tmp/pmu-run-tail-focused.py`, session
  61368; progress `/private/tmp/pmu-tail-v2-focused.log`. Per-suite artifacts:
  `/private/tmp/pmu-tail-v2-{host,remote,wide,mixed,reciprocal,resident_neighbor,owner,small,retention}`.
  This runner builds remaining fixtures from the active worktree: do not mutate
  its hardware while it is running.
- Additional repeated-page/delayed-link regression is in
  `/private/tmp/pmu-tail-reuse-v2/test/PMUAccumRemoteTest.bsv`; build session16415,
  log `/private/tmp/pmu-tail-reuse-v2-build.log`. It resets held-link state and
  request/ack baselines each epoch and asserts no eighth acknowledgement before
  the held successor arrives. Run +medium +epochs +links +metadata, also force
  and credits variants once built. Not yet added to the production fixture.
- Negative control: `/private/tmp/pmu-tail-reuse-negative` removes ONLY lease
  invalidation from the same hardware. Build session87376, log
  `/private/tmp/pmu-tail-reuse-negative-build.log`. The repeated-link test should
  reject stale-link advance. This deliberately unsafe hardware is scratch only.

When qualification finishes, `/private/tmp/pmu-summarize-tail.py` can record
focused and full-sweep results under `test/results/virtual-accum-owner/tail-validity`.
It asserts source hashes unchanged and complete coverage. Update its remote
artifact path if the strengthened fixture supersedes the 50-case run.
Old evidence under `test/results/virtual-accum-owner` describes the slow prior
candidate; preserve it and clearly link new qualification rather than silently
relabeling old results.

## Parallel bugs and next actions (step 5)

See `pmu-parallel-accumulation-review.md` for details. On both published step3
and the earlier step4 candidate, a modernized historical B2L accumulation fixture
passes two copies but produces 15/16 wrong values for three copies and 14/16 for
four copies. Scratch rewind correction makes all pass, but does not reconcile
boundary semantics: reference drains at ar-1, subpiece at ar-2; parallel hardware
uses ar and ar-1. Nonparallel hardware agrees with reference. Codegen forwards
ar unchanged. Compiler matmul currently sets rank2/ar4 (comments describing ar5
are stale). Accum+B2L is a real required combination. Accum+L2B is outside the
reference's supported contract; shuffle/passthrough/release-on-End are not extra
accumulation combinations to implement. Repeat can coexist with B2L accumulation.

Scratch prior experiment: `/private/tmp/elasticy-pmu-stage5`, fixture
`test/PMUAccumParallelBaselineTest.bsv`. Published-step3 comparison is under
`/private/tmp/pmu-step3-neighbor-baseline`. Logs:
`/private/tmp/pmu-parallel-{step3-,rewind-}copies{3,4}.log`.
Do new step5 work in an isolated copy of the final step4 hardware while its
qualification runs. First establish compiler/reference reduction semantics with
nonzero values, 2/3/4 copies, metadata, valid End and repeat. Fix resident semantics
separately before adding cross-tier parallel traversal; do not generalize legacy
ar5 tests as the specification. Audit existing validator m<=2 restriction before
expanding accepted shapes. Step6 remains bounded outstanding requests followed
by owner pipelining, with dependencies, mapping holds, credits and final fences.

## Checkpoint update: full shuffle and targeted validity regression

- Full shuffle has completed: 57/57 correct and all result fields exactly equal
  to step3. Throughput was 34/120 with no failures at this update; consult status.
- Wide suite also passed; focused runner is currently building/running mixed.
- The strengthened remote fixture is now copied into the production test file.
  Four scratch-binary runs (normal/force x unthrottled/credits) pass three epochs
  each, including a held cross-page link in every epoch. Logs and verdicts are in
  `/private/tmp/pmu-tail-reuse-v2-results`.
- Negative control omitted only lease invalidation. It correctly fails with
  `stale successor acknowledged before held link arrived, epoch=2` in
  `/private/tmp/pmu-tail-reuse-negative.log`. Thus the new test detects the stale
  link after physical-page reuse, not merely correctness on fresh memory.
- After the focused runner finishes, add these four combinations to the remote
  suite and run all 54 cases against the strengthened fixture binary. The runner
  itself is intentionally unchanged while its earlier invocations capture hashes.
- Parallel debugging now has a Git worktree/branch:
  `/private/tmp/elasticy-pmu-parallel`, `fix/pmu-parallel-semantics`, based on
  checkpoint efcbf33c. Its BSV hardware is still unchanged while an 8-case fixture
  is building. A new Rust reference test verifies whole-matrix ar6 and per-block
  ar4 inputs with 1..4 copies; it passes. Logs are
  `/private/tmp/pmu-step5-reference-contract-v2.log` and the hardware build log
  `/private/tmp/pmu-step5-semantics-before-build.log`.
- Rust command uses HWSIM_STEP_PERF_IR pointing at the initialized original
  checkout's hwsim/step_perf_ir and CARGO_TARGET_DIR pointing at its hwsim/target.
  Dependencies are cached, so cargo test --offline works. BSV bsc-contrib is a
  local symlink to the initialized step4 dependency; do not commit that symlink.
- BFS_DEPTH_C code audit: zero disables initiating neighbor allocations/repoll;
  local off-chip fallback remains. Positive values currently act as an enable,
  not an enforced numeric hop limit. No depth-zero rebuild has been performed.
