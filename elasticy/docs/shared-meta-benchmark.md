# Standalone meta-unit comparison

Compared exact source snapshots `7c9e364` (before) and `eb564c2` (after).

| Measurement | Before | After | Change |
| --- | ---: | ---: | ---: |
| Standalone Bluesim shared library | 5,333,408 bytes | 850,144 bytes | 84.06% smaller |
| Approximate initial build elapsed | 60.71 s | 18.00 s | 3.37x shorter observed elapsed |
| Broadcast simulation, 1,000,000 input tokens | 31.519 s | 20.885 s | 1.509x faster |
| Broadcast simulated cycles, including startup/End | 1,000,004 | 1,000,004 | Identical |

The standalone wrapper exposes runtime configuration through a synthesized
module interface. All MU operations remain available; the benchmark cannot
specialize away inactive operators. Both use identical four-input/four-output
FIFO wrappers. Size is the unstripped `.so`, not the 355-byte shell launcher.
The workload broadcasts to all four outputs, checking payloads, tile stop
tokens, IDs, output counts and End. One timed sample per revision, no VCD.

Build settings: BSC 2025.07 (282e82e), macOS arm64, repository-default C++
`-O0`, 10 parallel compile jobs, default 16x16 tiles with 4-bit scalars.
Build elapsed is inferred from log creation to last write, not an instrumented
stopwatch. The initial builds overlapped; those times are indicative, not a
controlled serial compile benchmark. No clean rebuild was performed after
the user requested no rerun.

The old source enables `DEBUG_SELECT` and `SELECT_HEARTBEAT`, including while
Select is inactive. Consequently, these are measurements of the checked-in
revisions, not a comparison with debug instrumentation normalized. The MU
comparison includes the removal of operators migrated to the CU. Whole-fabric
simulation performance, including that CU work, remains unmeasured.

An additional old-Partition runtime attempt did not complete and was stopped.
Its compiler log reports conflicting data-End/selector-End rules on the same
register. No Partition speedup is claimed; the source was not patched or rebuilt.

## Reproduction

The identical harness is committed at `test/Benchmarks/MetaUnitSolo.bsv`.
Original local snapshots, binaries and logs are under
`/private/tmp/meta-solo-vs3gn190/{before,after}`; these temporary artifacts are
not part of the repository. To reproduce, create isolated checkouts of the
two revisions and copy this harness into each.
The standalone binaries are `build/bin/mkMetaUnitSolo_b_sim.so` within each.
The runnable workload is `build/bin/mkMetaUnitBenchmark_b_sim`.

From either snapshot:

```sh
make TOPFILE=test/Benchmarks/MetaUnitSolo.bsv TOPMODULE=mkMetaUnitSolo b_compile_mono b_link
make TOPFILE=test/Benchmarks/MetaUnitSolo.bsv TOPMODULE=mkMetaUnitBenchmark B_SIM_BUILD_DIR=build/bluesim/test_Benchmarks_MetaUnitSolo_mkMetaUnitSolo b_compile_mono b_link
build/bin/mkMetaUnitBenchmark_b_sim
```

`runtime.json` retains raw output and measured wall time; `summary.json` has
compact machine-readable results. The measurement did not change production sources.

See [the coverage audit](shared-meta-test-coverage.md) for operator-level limits.

These measurements predate the subsequent coverage fixes and rejection guards;
the benchmark was not rerun after them.
