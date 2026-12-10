# Ordinary off-chip write demand gating

The implementation requests ordinary store credits only when the PMU sees a queued
`Tag_Tile` and its next local destination is off-chip. Accumulator fill remains
eligible; updates to an existing partial retain the separate owner-RMW request.
Eviction demand is also independent. No credit bank or grant-dependent demand
condition is introduced. This removes requests for an idle speculative spare.

## Before/after experiment

Baseline: main 6c78eb01. Candidate production change: d2018d29.
The PR74 fixture uses a single PMU and a registered arbiter, fills 1,224 tiles,
idles for 20,000 loop iterations, then sends another 500 off-chip tiles. All
1,724 tiles and the terminating End return correctly at every tested grant rate.
The baseline fails only its idle-credit assertion; the candidate passes.

| Grant interval | Idle grants before / after | Initial fill cycles before / after | 500-tile burst cycles before / after |
| --- | --- | --- | --- |
| 1 cycle | 20,002 / 0 | 1,793 / 1,793 | 659 / 662 |
| 4 cycles | 5,000 / 0 | 2,426 / 2,426 | 2,249 / 2,253 |
| 16 cycles | 1,250 / 0 | 4,726 / 4,726 | 7,989 / 8,005 |

Waveform inspection compares all 500 actual off-chip write-counter increments,
not merely the burst completion time. Every write shifts by exactly 3, 4 or 16
cycles respectively; inter-write spacing is identical to baseline at each rate.
The cost in this fixture is entirely startup, not sustained throughput. With a
grant every cycle, the first write occurs 4 cycles after the test's burst-start
marker on baseline and 7 on the candidate. The marker precedes input enqueue;
these are not direct input-arrival latency measurements.

Evidence and source/binary/log hashes are in
`test/results/pmu-credit-followups/demand-gating.json`.
Reproduce from `elasticy/`:

```sh
python3 test/run_pmu_offchip_want.py --output /tmp/pmu-offchip-want
```

The runner accepts `--allow-idle-waste` for the baseline negative control, while
still requiring correct data and termination. The fixture includes an independent
watchdog so stalls before its final checking phase cannot hang indefinitely.

## Qualification scope

These are scalar-bits-4 single-PMU results. Periodic grants model reduced grant
availability, not actual competing PMUs. They do not establish full-system
throughput, behavior with intermittent one-tile arrivals, or the original decoder
layer's completion. Every transition from no queued work to queued work may pay
startup latency. Owner/eviction credit demand remains independent. The four owner-credit cases
pass on the final source with unchanged completion cycles and fewer unused write
grants. All 14 accumulation host cases also pass, including credit-throttled off-chip
traffic. Final integration results are recorded in `demand-gating-integration.json`.
The full DAM throughput/shuffle sweeps have not been rerun on this candidate.

Demand gating supersedes the proposed depth-one bank in PR74. The measured
burst case retains sustained throughput; this does not establish zero additional
cycles in every workload. The separate runtime arbitration starvation mechanism
was already fixed by independent read/write cursors in a5f216c0.
