# Frozen hardware compile experiment — completed 2026-09-27

## Result

The combined candidate completed a **cold representative node build 4.20× faster**: **69m46s → 16m36s**. Total user+system CPU fell **3.42×**. All four functional gates pass for both variants, and their complete runtime logs are byte-identical, including the printed timing information. This is a measured result for one six-endpoint node class, **not a measured six-class full-system speedup** and not the aspirational 10× full-system result.

Production was not changed. No more optimization candidates were added after the freeze.

| Measurement | Baseline | Combined |
|---|---:|---:|
| Cold complete-node elapsed | 4,185.94 s | 996.23 s |
| User CPU | 3,329.22 s | 1,008.79 s |
| System CPU | 168.18 s | 13.12 s |
| BSV compiler allocation (cumulative, not live memory) | 5,014,142,963,600 B | 1,831,195,594,048 B |
| BSV compiler maximum residency (live Haskell heap, **not RSS**) | 7,001,505,928 B | 1,401,773,832 B |
| BSV compiler reported total memory in use | 19,429 MiB | 3,411 MiB |
| Bluesim generation/link compiler allocation | 194,286,165,472 B | 159,335,889,672 B |
| Bluesim generation/link compiler maximum residency | 1,640,395,672 B | 1,678,985,840 B |
| OS peak RSS | unavailable | unavailable |

One sequential run per variant; no statistical confidence interval. Baseline allocated substantially more memory and spent more wall time than CPU time, so the wall gain includes reduced memory-management/paging cost. CPU gains independently support the improvement. No cache reuse occurred between the cold builds. The filesystem cache was not flushed.

## Exact scope and revisions

- Baseline `fc2d79c6`.
- Frozen combined hardware `c96c2d2f15358963bd470cedfdec11f982ccd1d6`.
- Four changed files only: PMU routing packed/noinline helper; pure shuffle-priority helper noinline; metadata renderer noinline; scalar-width-1 packed XOR addition (wider scalar code retained).
- Design `monolithic-n4-4x4`, class `9ea74373ac1d`, six spill endpoints, scalar width 1, tile 16×16, GRID_N=1, hybrid interconnect, C++ O0, ordinary link, two C++ link jobs.
- BSC 2025.07 build 282e82e; frozen bsc-contrib `3df92cf133863c68550189fad1a782517a26c9f1`.
- Both used identical build runner, design, fixtures, dependencies and diagnostic flags. Each began with an absent build directory. Source SHA-256 manifests and exact commands are retained.
- Includes dependency compilation, all synthesized BSV modules, Bluesim C++ generation, native compilation/link, and the initial ABI attempt. Successful ABI recovery was separate and took less than one second, without rebuilding.

## Where time changed

The dominant PMU post-lift transform dropped from **2,153.91 CPU / 2,866.56 wall seconds** to **54.26 CPU / 54.43 wall seconds**. Baseline PMU lift alone cost 293.50 CPU / 295.86 wall seconds. Detailed per-stage records are preserved; these compiler-stage observations do not replace complete-node timings above.

Artifact completion times below are seconds from build start. They are useful phase boundaries, not isolated per-module CPU measurements:

| Artifact | Baseline | Combined |
|---|---:|---:|
| BSV_PMU.bo | 569.09 | 549.83 |
| mkSynthBSV_PMU.ba | 3,841.11 | 660.86 |
| mkDamNode.ba | 4,005.16 | 822.84 |
| node.so | 4,185.76 | 996.01 |

## Correctness and timing evidence

Both generated PMU schedules contain **368 rules**, with identical rule names, zero changed blocking lists, and identical method-schedule text. The earlier 829 count was an intermediate compiler rule count; it is not the final scheduled count. Synthesized MMU and its three synthesized PMU instances were checked by the gates.

| Fixture | Baseline / combined | Timing or transaction evidence |
|---|---|---|
| MMUSpillEndpointTest | PASS / PASS; identical log bytes | Three endpoint loan/return forwarding |
| MMUEmbeddedLargeSpillTest | PASS / PASS; identical log bytes | 2,304 tiles; 1,024 neighbor stores/reads; 256 off-chip stores/reads; last printed simulation time 94,550 |
| PMUInputCompletionTest | PASS / PASS; identical log bytes | All input Ends consumed before Shuffle reconfiguration; last printed simulation time 6,650 |
| PMUAccumWindowTimingTest | PASS / PASS; identical log bytes | 8 requests, 8 replies, 4 outputs, **27 update cycles**; last printed simulation time 24,790 |

Printed simulation times are reported as printed, without assuming they are cycle counts. The explicit 27 update-cycle measurement is unchanged. Full log SHA-256 hashes are in `whole-node-results/summary.json`. These gates and identical schedules provide strong evidence for the covered scenarios; they are not a formal proof for every possible PMU input sequence. Mamba/DFlash were not rerun on the experimental hardware in this measurement.

## Harness incidents, preserved openly

1. Both full builds successfully produced `node` and `node.so`, then the restricted environment denied the Unix-socket bind in the ABI descriptor probe. Original `result.json` therefore records exit 1 and `abi_probe_passed: false`. Those raw results were retained unchanged. The exact already-built binaries subsequently passed the ABI probe outside that restriction; recovery records and valid model descriptors are retained. No rebuild was performed.
2. `/usr/bin/time -l` printed real/user/system time but could not query `kern.clockrate` in that environment. **OS peak RSS is unavailable.** Compiler maximum residency and total-memory reports above come from BSC's RTS statistics and must not be relabeled as RSS.
3. The baseline large-spill test itself printed PASS, but the initial harness looked for an obsolete off-chip counter label. Corrected saved-log verification reads `OFFCHIP_TRANSACTIONS stores=256 reads=256` and passes. The initial failed parser result is retained alongside corrected results. This did not change hardware or weaken the nonzero off-chip-traffic requirement.

## Reproduction and artifacts

Measurement runners: `whole_node.py` and `whole_node_functional.py` in this directory. `whole_node.py prepare baseline|combined` creates immutable source snapshots; `run baseline|combined` requires an absent output directory. ABI probes need permission to create local Unix sockets. The existing diagnostic wrapper adds verbosity/statistics/schedule output only. `whole_node_functional.py VARIANT --verify-only` rechecks retained logs without recompiling or rerunning simulation.

Durable evidence is in `whole-node-results/`: source manifests, raw timing results and commands, compressed full build logs, per-PMU stage timings, recovered ABI records, compressed fixture runtime logs, schedule comparison and summary hashes. Scratch outputs and compiled models remain under `/tmp/pmu-whole-node-profile/{baseline,combined}`. The experiment ends here; no production merge was performed.
