# Output tail: completed PR68 baseline

The M1024/K128/N256 run completed in 26,948 execution cycles with 4,096 output
payloads and one writer End. All 16 five-operator MMU groups passed mapping checks.
Useful end-to-end throughput is 79,689.9 FLOP/cycle, 60.7986% of the 131,072
FLOP/cycle compute peak. Shape-derived IO is 4 MiB read + 2 MiB write: 341.333
FLOP/B and a 4,096-cycle ideal memory lower bound; ideal compute is 16,384 cycles.
These are scalar1 hardware timing simulations with mocked tensor IO, not a
numeric BF16 hardware execution. The frontend numerical check is separate.
DAM uses per-partition bandwidth pools; this is not enforcement of one global
read/write pool, although both bounds are compute-dominated for this tiling.

Steady state: a common interval (2538,18051] after all 16 MMUs emit 128 operand
tiles contains 248,160 A-buffer payloads in 15,513 cycles: 99.9807% operand
throughput and a 99.9613–100% issue proxy allowing endpoint buffering. This
excludes startup and drain and is not the end-to-end measurement.

## Why writeout averages half a tile per cycle

Writer payloads span cycles 18796–27074 (8,279 inclusive cycles). The writer
frequently takes consecutive tiles. Its upstream formatting stream has the
same long gaps, so there is no evidence of a fixed II2 writer limit.

The existing StaticReassemble lowering drains one 1,024-physical-tile column
block at a time. The four reduction branches use XY routing over one-flit/cycle
directed mesh links. Actual packed port dependencies and routed edges give:

| Output column | Max link tiles/result in its reduction cone | Writer block interval | Payload rate |
|---|---:|---:|---:|
| 0 | 1 | 18796–20115 | 0.77576 |
| 1 | 3 | 20117–23058 | 0.34806 |
| 2 | 2 | 23059–25051 | 0.51380 |
| 3 | 2 | 25052–27074 | 0.50618 |

Column 1 routes two partial operands (groups46/47→21) and the completed result
(group41→60) over the same directed link (7,3)→(7,4). Column 3 routes both
38→59 and 57→59 over (6,3)→(6,4), and both54→38 and55→38 over (5,3)→(6,3).
The first two columns' route details and all port-specific dependencies are in
`output-route-cones.json`.

The simple serialized branch service estimate is (1+3+2+2)*1024=8192 cycles,
close to the measured8279. This is a throughput explanation, not an exact
latency lower bound: upstream prefetch, finite queues, other traffic and
handoff latency allow individual intervals to differ. Endpoint timing includes
consumer backpressure; debug stall-cause counters were disabled. We do not
claim an exact count of router-contention stall cycles.

## Placement-only experiment

`tail_placement.py` traces dependencies by physical port, stopping at MMU C
outputs, then exchanges group locations only with the same hardware template.
Every TargetLoc and placement is remapped consistently. It checks unchanged
port connectivity and reduction cones; `verify_groups.py` checks the MMU core.
The first candidate reduces branch link multiplicities from[1,3,2,2] to[1,1,2,1].
No operators, buffer limits, tiling or hardware models change. Input-route
performance may change, so only a full run establishes improvement.

Two earlier seed experiments failed before simulation with invalid instruction
count/length. Their concurrent encoders share elasticy/instructions.hex despite
separate build directories, an unsafe race consistent with the malformed files.
These are invalid experiments, not measured PnR failures. The placement-only experiment is launched serially through encoding.

### First placement result: rejected

The first candidate completed correctly but worsened runtime to28,361 cycles
(57.7695% end-to-end utilization). Writer payload span grew to8,770 cycles,
19710–28479. The route score omitted the shared formatter/writer path and thus
was insufficient as a placement objective.

It moved formatter group61 to(4,3), nine hops from writer(7,9). The configured
INTERCONNECT_CREDIT_SLOTS is14. Formatter injection starts with14 consecutive
tiles at19692–19705, then resumes at19722. The subsequent recurring long gaps
and approximately0.47tile/cycle output are consistent with credit round-trip
limitation, despite reduced reduction-cone link multiplicity. No explicit
credit-stall counter was enabled, so this attribution will be tested by a
controlled placement change.

The next experiment swaps only groups61 and28 relative to that candidate,
restoring formatter61 to(7,8), one hop from writer(7,9). Merge60 toformatter61
also shortens fromsix hops totwo. The reduction-cone multiplicities remain
[1,1,2,1]. Both locations host the same PMU template, and all port connections
are unchanged. The result is pending; no speedup is claimed yet.


### Short-egress result: improvement verified

The corrected placement completed in **25,103 cycles**, with all **4,096 output
tiles and one End**. Writer payloads span19680–25229 inclusive: **5,550 cycles**,
versus8,279 in the baseline (**32.96% shorter**). End-to-end runtime improves
**6.85%**; utilization rises from60.80% to**65.27%**, at85,546.9 useful FLOP/cycle.
The IO traffic and compute roof are unchanged.

Output block rates are0.83934,0.87596,0.51406,0.87596 tile/cycle. Shortening the
common output path removes the roughly0.47tile/cycle cap of the rejected
candidate. The remaining slow block retains its two-stream shared-link conflict.
The writer starts884 cycles later than baseline, so part of the2,729-cycle
writeout saving is offset by startup/input-placement cost.

This supports two concrete placement requirements: avoid overlapping operand
and result routes in each reduction branch; keep common output stages close
enough for the finite14-credit window. It does not imply all remaining stalls
are directly counted credit stalls; debug cause counters were unavailable.

Best measured config:
`example/out/mmu-three-buffer/tail-placement-short-egress/m1024_k128_n256/hwsim/graph/PackedConfigs.bsv`.
Exact comparison and artifact paths: `placement-comparison.json`.
