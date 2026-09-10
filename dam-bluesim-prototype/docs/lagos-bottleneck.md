# Lagos 16×16 bottleneck diagnosis

The measurements favor CPU capacity in the Bluesim workers as the main limit
for this workload and `-O0` model. The DAM driver consumes a small share of CPU,
and the job keeps almost all allocated CPUs occupied. More physical cores help
substantially; SMT provides a smaller additional improvement.

All nine runs passed on 2026-09-09 using the same cached Linux model, 16×16
`GRID_N=1` chiplets, 2,560 simulated cycles, depth-20 channels, bandwidth 1/1,
and the fixed tiny-linear workload from the earlier Lagos benchmark.

| Allocation | Median wall time | Allocated CPU capacity occupied | Worker share of CPU | DAM driver share of CPU | Kernel share of CPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| 36 physical cores, no SMT | 103.93 s | 99.3% | 96.3% | 3.0% | 2.8% |
| 72 physical cores, no SMT | 58.75 s | 98.3% | 96.2% | 3.1% | 2.9% |
| 72 physical cores, 144 SMT threads | 46.51 s | 96.2% | 95.9% | 3.3% | 3.0% |

Each row summarizes three runs. Doubling physical cores from 36 to 72 gives
**1.77× speedup**. Enabling SMT on those same 72 cores gives another **1.26×**.
The 36-core affinity takes nine distinct physical cores from each of the four
sockets (`0-8,18-26,36-44,54-62`); 72 cores uses `0-71`, and SMT uses `0-143`.
Every case spans all four NUMA nodes, reducing the change in socket count as a
confounding factor in the physical-core comparison.

## What this establishes

The available execution resources are busy, and adding physical cores reduces
elapsed time substantially. The workers account for about 96% of consumed CPU
time, including Bluesim and the native bridge. The Rust/DAM driver uses about
3%. There are already 256 worker processes plus the DAM context threads;
creating more software threads alone would add no physical execution capacity.

The median context-switch totals are 9.39 million, 9.58 million and 12.24 million
for 36, 72 and 144 logical CPUs respectively. Frequent switching is observable,
but the kernel's share of total CPU remains about 3%. These data favor improving
worker execution cost or adding physical cores as the next performance targets.
An optimized Bluesim build (`-O2`/`-O3`) is a useful next experiment because the
current reusable model uses `-O0`.

## Measurement limits

CPU shares are not a decomposition of elapsed time. Synchronization waits,
cache disruption, memory stalls, NUMA effects and SMT contention can still affect
runtime. Worker CPU includes native bridge work and kernel calls, not just
Bluespec computation. Hardware counters were unavailable: Lagos has
`perf_event_paranoid=4`, and unprivileged `perf stat` was denied. No system
settings or privileges were changed.

Kernel share includes kernel work from both workers and the driver, so it
overlaps those two process-based columns. Driver CPU comes from `/proc/PID/stat`
samples every 0.5 seconds and omits its last partial sampling interval. Worker
CPU comes from the existing `CLOCK_PROCESS_CPUTIME_ID` records; process-tree CPU
and context switches come from `RUSAGE_CHILDREN` deltas after the driver reaped
its workers. The remaining small CPU share includes worker startup/shutdown
outside their timing interval. Allocated-capacity occupancy is total process-tree
CPU seconds divided by wall seconds and the allowed logical-CPU count; SMT
occupancy does not imply equal throughput per hardware thread.

This is the fixed small workload with many idle chiplets. It establishes the
bottleneck of these runs, not every possible fully loaded fabric workload.

## Evidence and reproduction

- [Machine-readable measurements](lagos-cpu-profile.json)
- [Profiling runner](lagos_profile.py), using the existing [validation runner](lagos_benchmark.py)
- Remote summary: `/home/hossfeld/dam-bench-20260909/results/cpu-scaling-7iotwzmy/profile-summary.json`
- Every summary entry links its full per-run benchmark and detailed CPU samples.

Every run produced a fresh output matching the known SHA-256
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`, passed the
location/configuration/completion checks, and preserved binary hashes. All
simulation workers had exited at the final check.

On Lagos, with an authenticated SSH session:

```sh
cd /home/hossfeld/dam-bench-20260909
export PATH=/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:$PATH
python3 -u lagos_profile.py
```

This creates new result directories and reuses the existing model. It does not
rebuild the node or run monolithic simulations.
