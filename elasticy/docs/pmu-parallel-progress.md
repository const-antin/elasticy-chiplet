# Parallel semantics debugging checkpoint

Branch `fix/pmu-parallel-semantics`, worktree `/private/tmp/elasticy-pmu-parallel`,
based on the step4 hardware checkpoint efcbf33c. Main's ongoing qualification
must remain unaffected. This branch has no hardware fix yet.

Reference regression `parallel_accumulation_input_contract` in buffer.rs passes
all eight combinations: 1..4 contributions, whole-matrix ar6 and per-sub-block
ar4. Both yield the same 16 reduced blocked-order tiles and stop tokens before
retile. Whole-matrix subpieces close at st4 and drain at st5; block subpieces
close at st2 and drain at st>=3, preserving outer stop levels. Reference repeat
must be 0 to avoid adding a replay dimension; the BSV fixture uses one internal
read with promotes=False for equivalent no-extra-axis behavior.

The new BSV fixture `PMUAccumParallelSemanticsTest` uses the same input streams,
then checks existing B2L row-major output and stops. Options: +copies1,
(default two), +copies3, +copies4, each with/without +subblocks. Baseline hardware
build is running (session40829), log `/private/tmp/pmu-step5-semantics-before-build.log`.
Run and preserve all eight baseline results, then correct thresholds and rewind.
Expected changes: use the shared ar-1 drain/ar-2 subpiece contract in parallel
fill/RMW/drain, and rewind the physical allocation cursor after intermediate
copies. Check singleton groups carefully: they must publish a completed matrix
without waiting for a nonexistent second contribution. Current per-matrix token
suppression may require a dedicated singleton publication path.

Reference commands (from hwsim directory):
```
HWSIM_STEP_PERF_IR=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/hwsim/step_perf_ir CARGO_TARGET_DIR=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/hwsim/target cargo test --offline --lib parallel_accumulation_input_contract -- --nocapture
```
Passing log: `/private/tmp/pmu-step5-reference-contract-v2.log`. Existing
`fused_pmu_then_scatter_matches_two_node` also passes. The first scratch contract
attempt used repeat1 and correctly exposed its additional stop level; changing
the fixture to no repeat fixed the test setup, not the reference implementation.

The worktree's bsc-contrib path is a local symlink for building; never include
it in commits. Cargo.lock was copied from the initialized checkout as an ignored
build dependency. No cross-tier parallel storage or request pipelining changes
have been made.
