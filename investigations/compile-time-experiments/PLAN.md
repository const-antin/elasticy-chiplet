# Isolated PMU compile-time experiment

Historical plan. The experiment is complete; measured results are in
`hardware-profiling/WHOLE-NODE-RESULTS.md`. The user authorized publication of
the verified work to `feature/new-models-main` on 2026-09-27.

Baseline: `fc2d79c6`, a snapshot of the active integration sources. Hardware/design hashes are recorded in `baseline-source-manifest.json`. Baseline topology tests: 46 passed.

## Constraints

- Change only this experimental worktree. Do not modify or merge into the active integration checkout.
- Production builds keep their two-worker queue and continue independently.
- Preserve capacity, bandwidth, synthesis boundaries, cycle latency, simultaneous bank accesses, backpressure, and caller priorities. Do not disable correctness assertions.
- Small profiling tests may run alongside production. Full-core tests wait for a naturally safe memory window without pausing production.

## Candidates and measurement order

1. Baseline schedule accounting: source rules versus BSC-generated rules, split families and compile-stage costs.
2. Same-cycle bank-specific metadata write channels to contain propagated split rules. The present schedule has 368 generated PMU rules, including 152 phase7_store variants and 23 drain_pending_ack_dealloc variants.
3. Packed and combinational noinline routing helpers, individually and combined with candidate 2.
4. Mutually exclusive owner-FSM consolidation or subsystem boundaries only if scheduling evidence justifies them. Never serialize independent traffic to reduce rule count.

For each candidate, report source diff, generated rule count, elapsed/CPU time, heap allocation, peak memory, BSC stage times, and correctness results. Keep microbenchmarks separate from full-core and complete-node measurements.

## Correctness gates

- Focused bank-access and competing-reader/writer tests covering same-cycle behavior and arbitration.
- Existing PMU loan/return, configuration, and 2304-tile local/neighbor/off-chip replay tests.
- Relevant accumulator, retirement, and reconfiguration regressions; compare timing/handshake traces where the change could affect scheduling.
- Verify synthesized MMU and three synthesized PMU instances remain present.

## Integration after measurement

Keep baseline snapshot and optimization changes in separate commits. Retain independent candidates separately so successful changes can be rebased or cherry-picked onto the eventual integrated branch. Do not merge before measured benefit and correctness have been reviewed.
