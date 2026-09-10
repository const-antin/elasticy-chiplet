# Lagos GRID_N=2 blocking-call profile

All 18 runs passed on 2026-09-09: three baseline and three instrumented runs
for each of 4x4, 6x6, and 8x8 chiplets. Input peek takes about 25–34% of
chiplet-context elapsed time after global start, similar to GRID_N=1. Larger
chiplets increase absolute simulation cost; they do not eliminate the input
time-coordination overhead.

## Results

Medians of per-run percentages after global start, using the same instrumentation
and denominator as the [GRID_N=1 profile](lagos-blocking-profile.md):

| Operation | 4x4 | 6x6 | 8x8 |
| --- | ---: | ---: | ---: |
| Input peek | 25.30% | 33.53% | 25.26% |
| Output availability, including Pending/yield loop | 0.40% | 0.43% | 0.42% |
| Bluesim step request/response | 73.91% | 65.42% | 73.88% |
| Actual enqueue + dequeue | <0.001% | <0.001% | <0.001% |
| Epoch arrival, including coordination and waiting | 0.16% | 0.43% | 0.33% |
| Time publication | 0.05% | 0.05% | 0.05% |

Control peeks and other loop work account for the small remainder. Independent
medians need not sum to exactly 100%.

| Mean elapsed time per chiplet step, median across runs | 4x4 | 6x6 | 8x8 |
| --- | ---: | ---: | ---: |
| Input peeks combined | 3.412 ms | 5.641 ms | 4.940 ms |
| Bluesim request/response | 10.111 ms | 11.139 ms | 14.443 ms |
| Total loop plus epoch time | 13.570 ms | 17.040 ms | 19.467 ms |

| Whole simulation wall time | 4x4 | 6x6 | 8x8 |
| --- | ---: | ---: | ---: |
| Baseline median | 14.214 s | 17.784 s | 20.769 s |
| Instrumented median | 14.481 s | 17.965 s | 20.791 s |
| Instrumented versus baseline | +1.9% | +1.0% | +0.1% |

Whole-worker CPU counters give 12.023, 13.801, and 17.533 ms of CPU per simulated
chiplet cycle respectively. These include bridge and kernel execution and use
the entire worker lifetime, unlike the after-start context breakdown above.
Do not combine or subtract these CPU figures with context elapsed times.

## Configuration and validation

- Lagos: 72 physical cores, affinity `0-71`, SMT excluded; four sockets.
- Retained hardware snapshot at `/home/hossfeld/dam-bench-20260909`.
- GRID_N=2, local geometry 5x6, 88 transport lanes. The mesh sizes are chiplet
  counts, not the internal GRID_N dimension.
- Linux x86-64, BSC 2025.01.1, generated model `-O0`, Rust release driver.
- Depth-20 channels, bandwidth credits/period 1/1, bypass false, 256-cycle
  completion epochs, 20 quiet cycles.
- The same seeded tiny-linear workload, K=64 and N=16, was regenerated and
  placed for a 4x4 GRID_N=2 fabric using the local flow. Its software reference
  output is identical to the previous GRID_N=1 reference.
- The 23-instruction encoder was compiled against the retained Lagos hardware
  sources. All three meshes reuse this fixed placement and identical input
  files; the larger meshes add idle chiplets. No monolithic simulation ran.
- Every run advanced 1,024 simulated cycles, reported global done at cycle 872,
  and recorded 42 boundary transfers. Global start was cycle 129/289/513.
- Every run produced a fresh `23.hex` matching SHA-256
  `c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.
- Location acknowledgment, all 23 instruction writes, matching logical clocks,
  stable completion, distinct worker PIDs, and repeatable logical summaries
  passed. Model and driver hashes were unchanged throughout the sweep.
- No simulation workers remained after completion.

This supplies full-computation GRID_N=2 validation for this retained snapshot
and workload, beyond the earlier 88-lane interface-only validation.

## Interpretation limits

These are elapsed times inside calls, including their execution, communication,
and scheduler delays; they are not isolated parked-thread durations or pure
Bluesim compute time. Contexts run concurrently, so their elapsed times overlap.
The percentages are shares of summed context time, not additive fractions of
job wall time or achievable speedup from removing a call.

Most chiplets are idle. Startup timing and the length of the after-start window
differ across mesh sizes. This is not a fixed-duration steady-state or fully
loaded application benchmark. The earlier GRID_N=1 placement also differs from
the regenerated GRID_N=2 placement, so this is a simulator-cost comparison with
the same logical workload, not an isolated single-variable hardware experiment.

## Artifacts and reproduction

- [Raw measurements](lagos-blocking-profile-n2.json)
- [Profiling runner](lagos_blocking_profile.py)
- Remote results: `/home/hossfeld/dam-bench-20260909/results/blocking-n2-27yixtjp/`
- Remote inputs and packed encoder: `/home/hossfeld/dam-bench-20260909/inputs-grid-n2/`
- Local preparation: `example/out/dam_profile_n2_4x4/`
- Cache key: `38284a633b52e6c17c807f571f4ca484a1b9f69add471fd056c008b700e56105`
- Shared model SHA-256: `f257333342581a80d39c430b5c22b3ba9c0de5ce295e9d49585068e549c1c780`

From the remote snapshot root, with BSC and Cargo on PATH:

```sh
python3 -u inputs-grid-n2/lagos_blocking_profile.py \
  --grid-n 2 --data-root /home/hossfeld/dam-bench-20260909/inputs-grid-n2
```

The cached full model is reused; only the isolated Rust profiling driver is
built. The one-time model build used parallel BSV dependency compilation and
144 parallel C++ split parts. Build time is excluded from all simulation times.
