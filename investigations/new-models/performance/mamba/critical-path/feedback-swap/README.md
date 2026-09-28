# Controlled feedback-route swap: rejected

The measured lane-2 feedback wait motivated one placement-only test on the selected early-two-shard graph. Swap **g291 (scan Add, PMU at5,6) with g280 (PMU at6,3)**, exchanging complete location/SID/order identities and retargeting every reference. Both configurations have SID4/order4, and both groups occur only in the recurrence phase. No carry location or operator configuration changes.

## Prediction and gate

- Lane-2 feedback-loop Manhattan length:28→20 hops.
- Other lane loop lengths:18/18/6 unchanged.
- Seven direct decay/update feed routes into the other lanes: unchanged lengths.
- Whole recurrence weighted tile-hops:133209→132345.
- Worst directed link's whole-phase tile volume:1536→1920. This was an explicit tradeoff, not a claim of lower congestion.
- All389 operator configurations are identical after removing only physical identity/order/target-address fields; all585 target entries and destination ports are retained. The helper validates unique physical identities and a bijective target remap.

## Actual result

| Mapping | Execution cycles |
|---|---:|
| Selected early2 | **12,773** |
| Single feedback swap | 13,125 |

The candidate passes hardware completion but takes **352 more cycles (+2.76%)**. Reject it and retain the selected mapping. All six hardware launchers, six compiled libraries and driver match the baseline, before and after the run. Same read2/write1 limits, scalar1, tile16, graph and arithmetic configurations. Grants are15540 reads/460writes, versus15541/460 previously; do not describe total grants as identical. Start398, globaldone13523.

Shorter geometric feedback distance is therefore insufficient to predict a performance improvement. The changed routes also affect traffic and scheduling; this run does not isolate the cause of the slowdown or disprove the measured lane-2 feedback wait. No additional blind placement search was launched.

## Reproduction

With the selected early2 placement under `$PLACEMENT`:

```sh
python3 investigations/new-models/performance/mamba/critical-path/feedback-swap/regenerate.py "$PLACEMENT" --output /tmp/feedback-swap/PackedConfigs.bsv
```

Expected configuration SHA256 is `01437b6a88c97bd2d397aa2e5848e8d7ca5d683d891d61ae6f9c3d4e00404f3a`. Put this file in the reproduction output's `mamba/placement/graph/PackedConfigs.bsv`, use the selected early2 generated inputs, and run performance reproduction `--stage encode --use-placed-config`, then `--stage hardware --use-placed-config` with the baseline cached runtime. The instruction SHA must be `e11e499163d0bca1355984f5404b0bfe6c00ff10844f7ab207d833807c3f8b39`.

`result.json` preserves the route estimates, identity audit, complete hardware report, instruction identity and all binary hashes. The original local run is `/tmp/mamba-critical-improvement/repro/mamba/hardware/run`. An initial sandbox socket-binding failure occurred before simulation; its logs were preserved separately. The reported result is the subsequent successful replay.
