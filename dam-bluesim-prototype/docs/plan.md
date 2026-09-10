# DAM / Bluesim Prototype Implementation Plan

**Goal:** Reusable Bluesim components executed concurrently by DAM, with testable enqueue readiness.
**Architecture:** Local DAM fork, independent compiled BSV node workers, Rust adapters and a differential demo.
**Tech Stack:** Rust, DAM os-threads, BSV, Bluesim, C++ BDPI, Python verification.
**Spec:** [design.md](design.md)

## Tasks

- [x] Clone DAM at hwsim's commit. Add failing tests for available/full/unknown/closed
  enqueue readiness, unchanged logical time, and one-cycle returned capacity.
- [x] Implement the readiness API across channel flavors and run focused tests.
- [x] Add two reusable Bluesim arithmetic workers with a binary cycle protocol.
  Test output arithmetic, backpressure, and restart/reset behavior.
- [x] Add DAM context adapters that step all internal cycles, publish timestamped
  boundary transfers, and handle readiness without a blocking output send.
- [x] Add monolithic BSV references in both node orders, deterministic input and sink
  stalls, and compare every output cycle and value against composed instances.
- [x] Verify reuse by recording simulator artifact hashes before both compositions.
- [x] Measure actual worker CPU overlap and wall time, report overhead honestly.
- [x] Review implementation, document build/run instructions and adapter limitations.

Implementation work is split between the DAM API and Bluesim integration, with a
final review covering their timing contract. No changes to existing hwsim dependencies.

## Verification record

All implementation tasks complete. The DAM OS-thread suite passes (20 tests);
all four prototype tests pass. Three compositions match all 768 boundary events
each. Review found a sink-only trace could hide timing errors; per-boundary
traces fixed that gap and passed independent re-review. Clean-clone patch
reproduction and repeated setup were verified. See verification.md for measured
parallel execution and limitations.
