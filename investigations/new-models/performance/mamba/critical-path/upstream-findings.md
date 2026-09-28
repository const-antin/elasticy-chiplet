# Mamba startup and readout tail: measured critical-path evidence

The selected early-two-shard graph completes in **12,773 execution cycles**. Both original and refined register-trace replays retained this result (start 398, global done 13,171). They use the same cached hardware libraries; see `trace-provenance.json`. Times below are absolute hardware cycles (Bluesim timestamps divided by ten).

## Startup is delayed by operand availability and folded resource reuse

The four Select units begin their configurations at 7,182 / 7,207 / 7,279 / 7,141. Their first feedback waits last 537 / 1,058 / 696 / 1,241 cycles. During these waits the Select output is not locked, and feedback is absent. This alone does **not** establish a slow recurrence loop: near cycle 8,000, the initial-state operand is already at each scan multiplier while the decay operand is absent.

The coefficient reader shares IO(3,0) with the preceding delta-projection group **g140**, which includes a 96-tile diagnostic writer and a Promote/Broadcast/Promote chain. Its metadata chain finishes at 7,923; the next coefficient-reader/reshape group **g26** installs at 8,001. The captured signals do not separate the remaining 78 cycles into writer completion, transport closure and configuration scheduling. Therefore the much earlier Select initialization must not be used as the start of an allegedly avoidable thousand-cycle overhead.

Coefficient replay g44, MMU(3,1), activates at 8,014 and its first replay output is visible at 8,075. The other operand goes through delta replay g281, MMU(1,5), then the column-retile path g244, PMU(2,3), whose new configuration installs at 8,091; replay output is visible at 8,188. The lane-0 decay calculation then traverses multiply g298, Add/Mul g303 and Div/Add g288 before reaching the scan multiply. This identifies late side-operand production rather than attributing all startup time to feedback distance.

## Steady state has different limits in different lanes

See `cu-operand-analysis.md` for actual internal operand FIFOs, not merely group ingress occupancy. Lane 0 waits mainly for decay; lanes 1 and 3 for the update term. Lane 2 often has decay but lacks feedback, and uniquely separates its scan multiply and add across CU(6,2) and PMU(5,6). Its feedback chain is scan Mul **g297 CU(6,2) → Add g291 PMU(5,6) → Broadcast g63 IO(7,2) → feedback buffer g292 PMU(1,4) → Select g31 IO(0,3) → g297**. Its complete feedback route also spans more hops. These observations support a lane-2 feedback-path limitation, but do not isolate transport, PMU replay and arithmetic into individual latency contributions.

The roughly 96-cycle rounds for 24 state contexts in lanes 0/1 describe observed throughput. They are not proof of a four-cycle arithmetic-unit latency. No claim is made that all absent-operand cycles are independently recoverable.

## Lane 2 is also the last lane at the actual readout join

Each lane's readout passes through multiply, accumulation, row sum and a 24-tile buffer before reaching g324, IO(1,0), SID3. Its Deparallelize receives logical lanes on physical ports `[0,2,3,1]`.

| Lane | Join input port | End visible at join | Difference from last lane |
|---|---:|---:|---:|
| 0 | 0 | 9,971 | 234 cycles |
| 1 | 2 | 9,999 | 206 cycles |
| 2 | 3 | **10,205** | 0 |
| 3 | 1 | 10,169 | 36 cycles |

The join's Deparallelize completes at **10,211**, six cycles after lane 2's End. This is downstream evidence that lane 2 limits this join, rather than inferring the last lane solely from Select counters. It does not imply a 234-cycle whole-layer improvement is available: accelerating lane 2 alone would next encounter lane 3, only 36 cycles earlier, and later output processing remains.

`join-tail.json` records the compact observations. Recreate it with `python3 extract_join_tail.py /path/to/refined-chip-0.tsv`. FIFO decoding uses the cached 297-bit `Maybe ChannelMessage`: valid bit 296 and union tag bits 295:293; End has tag 5. The sampled configuration is checked against IO(1,0), and the bounded interval ends before its next configuration.

## Conclusion and limits

The measured on-chip interval has **mixed causes**: folded-resource/operand startup, side-stream starvation in three lanes, and a feedback-limited fourth lane that arrives last at the readout join. It is not defensible to describe the entire interval as either a serial scan latency or generic network congestion. This trace identifies where to investigate next without claiming a counterfactual speedup or a complete per-cycle critical-path decomposition.
