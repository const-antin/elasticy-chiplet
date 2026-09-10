# Amdahl analysis of the GRID_N=2 8x8 experiment

The current evidence prioritizes reducing CPU cost in the Bluesim workers.
It does not yet justify a major transport or in-process execution redesign.
This analysis uses existing validated runs; it makes no simulator change.

## Observed results

The completed Clang 14 `-O2` comparison used the same generated model, workload,
64 chiplet workers, and affinity `0-71` (72 physical cores, SMT excluded).
All numerical outputs, logical summaries, and binary preservation checks passed.
The model was built separately from the existing GCC `-O0` cache, using retained
generated C++. All 198 translation units compiled at `-O2`. Clang required
`-fbracket-depth=4096`; runtime archives were linked with an archive group.

Three-run median wall time decreased from 20.52945 s (49.8796 fabric cycles/s)
to 17.81885 s (57.4672 cycles/s): 1.1521x speedup. Both compiler and optimization
level changed; the experiment does not isolate either one's contribution.

Additional CPU measurements were extracted from `DAM_NODE_TIMING` in each
worker log. CPU time includes Bluesim, the native bridge, and kernel execution;
it is not a pure model-compute measurement.

| Compiler | Repeat | Wall seconds T | Sum worker CPU seconds W | Maximum worker CPU seconds M | T / M |
| --- | ---: | ---: | ---: | ---: | ---: |
| GCC O0 | 1 | 20.80913 | 1144.63307 | 18.92031 | 1.0998 |
| GCC O0 | 2 | 20.52945 | 1144.92693 | 18.81967 | 1.0909 |
| GCC O0 | 3 | 20.52571 | 1146.24861 | 18.64952 | 1.1006 |
| Clang O2 | 1 | 17.71337 | 907.09973 | 15.11396 | 1.1720 |
| Clang O2 | 2 | 18.41982 | 916.51976 | 16.07375 | 1.1460 |
| Clang O2 | 3 | 17.81885 | 903.54579 | 15.33886 | 1.1617 |

## Bound for eliminating waits without reducing CPU cost

Assume each worker remains internally serial and its measured CPU cost stays
unchanged. Even a perfect scheduler must take at least:

    T_new >= max(M, W / P), with P = 72 physical cores.

For optimized repeat 3, M=15.33886 s dominates W/P=12.54925 s. Therefore,
removing all waits cannot exceed 17.81885/15.33886 = 1.1617x speedup, or about
66.8 fabric cycles/s versus 57.5 currently. Across the three runs, this ceiling
is 1.146–1.172x. Real gains would generally be smaller.

This is a conditional bound, not an invariant of the architecture. Transport
changes can also reduce bridge/kernel CPU cost, and placement can change cache
or memory behavior. Such improvements violate the unchanged-CPU-cost assumption
and need their own measurements. Parallelizing a worker also changes the model.
The estimate ignores DAM driver CPU and dependency constraints, making it an
optimistic ceiling for wait-only improvements.

## Why the earlier channel percentages are not Amdahl fractions

Amdahl's law is S = 1 / ((1-f) + f/s), where f is the fraction of original
elapsed time that the intervention accelerates by s. The earlier ~25% input
peek and ~74% worker-step figures sum time across concurrent DAM contexts.
They overlap execution elsewhere and do not partition the job's critical path.
They were also measured on O0. Substituting them for f would be unjustified.

The busiest serial worker gives a lower bound on the critical path without
requiring those aggregate wait percentages to be interpreted as serial time.

## Necessary CPU reductions for larger speedups

Using optimized repeat 3 and keeping the same serial-worker decomposition:

| Desired end-to-end speedup | Target wall time | Minimum reduction factor in busiest worker CPU cost |
| --- | ---: | ---: |
| 2x | 8.909 s | 1.72x |
| 5x | 3.564 s | 4.30x |
| 10x | 1.782 s | 8.61x |

These are necessary conditions, not predictions: communication, dependencies,
and other work must fit within the target too.

## Decision

Keep the validated O2 artifact. Next measure worker CPU attribution, especially
generated schedule/rule evaluation, primitive implementations, bridge framing,
and kernel calls. Use CPU samples or CPU-time instrumentation, with a measured
profiling overhead check. Also measure how that work changes in a busy workload.

If model evaluation dominates, reducing evaluated work (including provably idle
work), improving generated schedules, or faster per-core execution has the
required upside. If bridge/kernel CPU is large, frame batching or another
transport can be justified by that measured share. The current bridge performs
individual four-byte reads/writes, but syscall count alone is not a CPU fraction.

Input coordination still matters, but wait reduction alone has a modest bound
for this particular 8x8 case. More cores alone cannot remove the serial-worker
CPU lower bound while worker costs remain unchanged.

## Evidence

- [Completed optimized comparison and build provenance](lagos-clang-o2-n2.json)
- [Reproducible build and benchmark script](lagos_clang_o2.py)
- Remote raw logs:
  `/home/hossfeld/dam-bench-20260909/results/clang-o2-n2-1teyjp4v/`
- [Earlier O0 call-time profile](lagos-blocking-profile-n2.md)

The workload is the fixed small tiny-linear program with many idle chiplets,
1,024 simulated cycles, and startup/completion included in wall time. None of
these bounds establish the bottleneck of an arbitrary fully active kernel.
