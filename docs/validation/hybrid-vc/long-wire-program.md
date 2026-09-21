# Long-wire program comparison (in progress)

Program: a real PMU group's Counter emits the numbered tile values0 through511 and an outer end token; a real IO group's Printer receives them. The existing instruction encoder and decoder are used. The destination starts not-ready and is activated by the original scheduler request. There are no compiler changes or application retries.

Sources:

- `tests/fixtures/vc_transport/LongWireConfigs.bsv`: delegates to the existing Counter/Printer configuration encoder.
- `tests/fixtures/vc_transport/LongWireProgram.bsv`: two real groups on an isolated9×2 mesh, both legacy and hybrid builds.
- `tests/run_long_wire_program.py`: builds, executes and validates every numbered output and end marker; records instruction SHA256 and exact cycle gaps.

This is an isolated application benchmark, not the complete heterogeneous system. Both backends have the same9×2 geometry and endpoint inventory. Long placement is PMU(8,1)→IO(0,1),8 hops; short control is PMU(2,1)→IO(0,1),2 hops. Destination(0,1) is neither the legacy corner(0,0) nor off-chip, so the baseline really spends E2E credits. Default14-credit window,24-slot destination,8 directional slots, existing NIC/bridge stages, one token/cycle links and identical consumer are retained.

## Results so far

September20: fresh long-placement runs both completed. Baseline reproduced
0.6995305164steady rate,216unused NIC cycles,20-cycle first-window reuse and
1,417total execution cycles. Hybrid verified every numbered value/end, sustained
1.0steady rate, and completed in1,358cycles (one more than its initial run).
Thus the current measured long-job speedup is1.04345×, or4.16%fewer cycles,
while steady streaming is1.42953×. Fresh short baseline also reproduced
1.0steady rate and1,183cycles; fresh short hybrid reproduced1.0and1,227cycles.

| Placement/backend | Ordered numbered data | Steady rate (trim32 each end) | Source NIC unused cycles | First14-credit window reuse |
|---|---:|---:|---:|---:|
| 8hop legacy | 512 +end, verified | 0.6995305 tokens/cycle | 216 | 20 cycles |
| 8hop hybrid, September20 | 512 +end, verified | 1.0000000 tokens/cycle | — | — |
| 2hop legacy | 512 +end, verified | 1.0000000 tokens/cycle | 0 | 14 cycles (no wait) |
| 2hop hybrid, September20 | 512 +end, verified | 1.0000000 tokens/cycle | — | — |

For the long legacy run, the448 measured outputs have415 gaps of1 cycle and32 gaps of7 cycles. Actual NIC admission0 occurs at676, admission13 at689 and admission14 at696: the next credit is needed after14 admissions and is usable20 cycles after the first admission. The observed rate is consistent with14/20=0.7, not a shared-output or consumer bottleneck. The reported reuse interval includes data delivery, consumer retirement and credit feedback; it is not a physical nanosecond wire-delay measurement.

The long encoded configuration SHA256 is `a6d452e5be46e539e39b7f44a6670f21ad18487d2f11a2d5ad8d8dbf1a04d98c` for both backends. Legacy start-to-first-output is687 cycles (including the real PMU initialization), and total execution after start through completion is1417 cycles. The initial hybrid run receives values on cycles750–1261 consecutively, reports513 private arrivals including end, and completes at1361 (1357 cycles after start). Thus it improves steady streaming by about1.43×, but this finite512-token program improves total execution only about1.044×: initialization, private setup and acknowledged cleanup are significant. The latest bridge review fix and subsequent relocation integration require a final rerun; these initial numbers are not final-branch signoff.

The short legacy control has no NIC gaps, receives values on cycles673–1184 and completes1183 cycles after start. Its first-window interval14 means a new credit was already available when needed; it does not measure the shorter credit's exact round trip. Short-placement program SHA256 is `dfbdb9c89bbd52b518aca0deaf80dca8af4b03cb60fea0beb1082136fe838a90`, identical across the two short builds.

The initial short hybrid run also sustains1/cycle, but completes1227 cycles after start versus1183 legacy: private setup/cleanup overhead makes this already-window-sufficient short job about3.7% slower. The optimization does not universally improve application latency.

## Reproduce

Run from the feature worktree with installed `bsc` on PATH:

```sh
python3 tests/run_long_wire_program.py --backend baseline --build-dir /tmp/long-wire-baseline-long --bsc-contrib /path/to/bsc-contrib/Libraries
python3 tests/run_long_wire_program.py --backend hybrid --build-dir /tmp/long-wire-hybrid-long --bsc-contrib /path/to/bsc-contrib/Libraries
python3 tests/run_long_wire_program.py --backend baseline --short --build-dir /tmp/long-wire-baseline-short --bsc-contrib /path/to/bsc-contrib/Libraries
python3 tests/run_long_wire_program.py --backend hybrid --short --build-dir /tmp/long-wire-hybrid-short --bsc-contrib /path/to/bsc-contrib/Libraries
```

The driver enforces separate build variants, preserves BSC schedules and every command/log, and writes `result.json`. The strict checker rejects missing, duplicated, reordered or corrupted values, misplaced/multiple end markers, simulator failures and missing completion. Hybrid runs additionally require every measured gap to equal1. Baseline runs report sub-unity rates rather than disguising them as full-rate success.

The test models distance as registered router hops. It demonstrates the impact of an E2E credit round trip in RTL cycles; it does not measure physical wire delay, area or maximum clock frequency. Queued promotion under contention is exercised by the separate routed four-contender regression, not by this uncontended private-path program.
