# Standalone backend relocation validation

The production protocol-v2 runtime and adapter now live entirely in Elasticy.
The parent adapter prepares instruction/data paths and delegates to
`backend.run_config`. No standalone Python, Rust or Cargo source references the
parent scripts or historical prototype directory.

Validated on macOS arm64 after relocation:

- 29 Python tests across the parent dispatch/analysis and standalone cache suites.
- 8 standalone Rust tests.
- 7 fabric tests with real process-isolated protocol peers, including throttled
  depth-20 channels, wide masks, completion, failures and process cleanup.
- 2 native/Rust transport tests, including malformed frames and wide lanes.
- A real GRID_N=2 Bluespec ABI test on lanes 0, 31, 32, 63, 64 and 87.
- Production scheduler/handshake runtime-location regression.
- All 480 bandwidth trace records match the production Bluespec arbiter.
- Standalone tiny-linear 4×4 run and standalone benchmark smoke runs at 4×4/8×8.
  All generated fresh output with SHA-256
  `c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.
- Parent `run_flow -ea --elasticy-backend dam` on 4×4: 6 analysis checks passed,
  0 failed, 1 skipped for the optional missing step-perf trace. Its optional
  Gantt refresh also lacks that input; hardware execution and analysis succeed.

The relocated model cache is
`2e4004a2d1c7eb2248ee944607d21d6413263f1022fc1865cdfab2f1a543e5cb`.
The node was built with the relocated builder, seeded with the existing BSC/C++
intermediates, and then checked/recompiled/linked by the normal toolchain before
atomic cache publication. This was not a completely cold hardware synthesis.
Subsequent standalone and parent runs reused this cache; the benchmark checked
that compiled artifact hashes remained unchanged across both mesh sizes.

Raw local evidence is under `results/tiny-linear/` and
`results/scaling-lv0eu_2c/`; these generated directories are intentionally ignored.
Historical Linux/Lagos snapshots were not changed or rerun as part of this move.
Hardware behavior and the protocol are unchanged by the relocation.
