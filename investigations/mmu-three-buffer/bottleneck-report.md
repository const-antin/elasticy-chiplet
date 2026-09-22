# Partial tile32 bottleneck analysis

The aborted `m32_k32_n32` run ends at cycle69,184. It provides useful path comparisons but no completed utilization measurement. The evidence favors reducing repeated small-tile/chunk traffic first. It does **not** establish a saturated router or offchip bottleneck. Per the user's priority, placement remains unchanged until the capacity-valid, offchip-minimizing tiling has run.

The endpoint trace contains815,419 sent and815,272 received tile messages,4,302/4,301 other messages and40/39 End messages. Outstanding traffic is expected because the run was aborted. `report.json` is absent and no IC output snapshots were printed; runtime seam stalls and starvation are unknown, not zero. Endpoint latency includes consumer backpressure. Coordinate distances below are Manhattan distances from placement, not verified per-hop router itineraries.

## What the trace establishes

In cycles40,000..69,184, every MMU operand endpoint delivers approximately0.118–0.119 physical tiles/cycle. A two-replay operand configuration makes that consistent with provisional~23% compute progress, but no completion claim follows. The weight fanout paths have gaps up to458–475cycles; activation inputs usually have gaps of37–47cycles. This synchronized low rate and periodicity warrants larger chunks/reuse before a placement-only remedy.

Short paths can have large consumer-delivery latency: activation g19→g31 is one hop yet averages111.8cycles, and g12→g30 is one hop/111.7cycles. Thus reducing those routes cannot alone remove most of their measured wait. Shared broadcast couples consumers: g7→g41 has115.4cycle mean while its other branches have~7–8cycle means at essentially the same rate. The slow branch backpressures its broadcast family. This does not identify whether that consumer waits on activation, replay, output accumulation, or downstream reduction; internal stage counters are absent.

All16 MMU output-buffer reference loops remain same-group, with observed2cycle endpoint latency and256–257 sends per group. There is no evidence that long token routes explain low utilization. Operand repeat loops are internal and do not appear as network traffic.

## Concrete paths for later placement experiments

| Edge | Coordinates(x,y) | Distance | Sent tiles | Mean / max endpoint latency(cycles) |
|---|---|---:|---:|---:|
| g2→g9 | (0, 1)→(1, 8) | 8 | 32,567 | 15.6 / 489 |
| g3→g11 | (7, 0)→(4, 1) | 4 | 32,768 | 20.3 / 497 |
| g11→g17 | (4, 1)→(1, 0) | 4 | 32,768 | 21.9 / 98 |
| g0→g10 | (1, 9)→(0, 7) | 3 | 32,768 | 24.3 / 448 |
| g1→g8 | (5, 9)→(4, 7) | 3 | 32,768 | 22.6 / 498 |
| g13→g15 | (4, 6)→(4, 3) | 3 | 32,768 | 23.0 / 40 |
| g24→g44 | (2, 1)→(5, 7) | 9 | 8,192 | 99.1 / 128 |
| g23→g33 | (6, 5)→(5, 1) | 5 | 8,192 | 105.9 / 139 |
| g19→g31 | (5, 4)→(5, 3) | 1 | 8,192 | 111.8 / 150 |
| g7→g41 | (3, 0)→(3, 1) | 1 | 8,166 | 115.4 / 484 |
| g46→g47 | (2, 4)→(0, 3) | 3 | 1,012 | 675.5 / 2006 |

Prioritize the full-volume activation preprocessing chains. g2 is activation AddressReader+some metadata; g9 contains Flatten stages, and g16 contains StepParallelize. g2(0,1)→g9(1,8) moves32,567 tiles over eight coordinate hops before g9→g16 moves another32,557 over four. Keep these chains contiguous and avoid packing unrelated reshapes into distant spare IO slots. Similarly cluster g3→g11→g17, g0→g10→g14, and g1→g8→g13→g15. Their early edges carry roughly4× the per-MMU operand edge traffic.

After preprocessing placement, put each activation reshape chain next to its MMU consumer. Specific current violations are g24(2,1)→g44(5,7), g23(6,5)→g33(5,1), and the earlier g17(1,0)→g20(3,6) route. Weight by traffic×distance and maximum shared-link load, while preserving the five-stage MMU group intact.

Place each shared-weight family in a compact cluster around its broadcast source: g4 feeds g30/g34/g38/g42; g6 feeds g32/g36/g40/g44; g7 feeds g33/g37/g41/g45; g5 plus its g12 continuation feed g31/g35/g39/g43. g5→g12 currently crosses eight coordinate hops, then g12 feeds two consumers. These are concrete locality constraints, not a proposal to duplicate offchip reads.

The output gather g47 receives g25,g19,g46,g10. Three branches average388–675cycles and retain14 messages each at abort, while g25→g47 averages9cycles. StepDeparallelize imposes ordered consumption, so these large latencies can be benign waiting for another branch. Downstream g47→g48→g49→g50 has means12,5,3.6cycles and~0.058tile/cycle. Prioritize the high-volume activation chains above this low-volume gather until stall counters demonstrate otherwise. Keep reduction nodes close to their producer families where compatible.

## Capacity note for the next tiling

Each independent PMU has128sets×8frames=1,024 physical tiles. Metadata consumes separate storage; no permanently reserved frame was found. Prefetch reserves an available next page opportunistically and later consumes it as `next_free`. End tokens consume no frame: `phase7_accept_data_end_token` changes closure state and can flush/read existing accumulator state.

There is an exact-full implementation caveat. `phase6_alloc` can reserve a new offchip page whenever `next_free` is invalid, even without another input tile. `snapshot_oc_credit_wanted` flags an offchip cursor without checking whether actual data is waiting. Therefore a plain PMU filled with exactly1,024 tiles may trigger the embedded group's no-offchip diagnostic on an unused speculative reservation. Accumulator allocation is local-only. M1024/K256/N256 is payload-capacity-valid if its described full-lifetime footprint is1,024/256/1,024 tiles, but this source inspection cannot certify its unchanged-flow runtime until that diagnostic corner is tested. No hardware changes were made.

## Artifacts and reproduction

Input: `example/out/mmu-three-buffer/synth-sweep/m32_k32_n32/hwsim/dam/run-j7zjdrf2`, placement JSON, packed/downtiled graphs and `graph/bluesim_channel_map.json`. `bottleneck-report.json` contains endpoint timing, matching caveats, all mapped edge candidates, full group operator labels and the analysis above. Base trace matching uses the existing `interconnect_report.py`; timing adds an explicit40,000-to-cutoff window. Same-endpoint routes may share signatures and are reported as candidates rather than falsely assigned unique channels. No source, mapping, build or active run was modified.

## Existing logs support provisional compute progress

The three PMU stages share their debug coordinate, but their output ports distinguish A: the inspected configurations have PMU1 data output 0, PMU2 data output 1, and PMU3 data output 1. Therefore `RMU[x,y] DATA_OUT ... output_fifos[0]` uniquely counts replayed A beats at that MMU location. These are already repeated operands, one per BinaryMap issue. Two one-entry `mkPipelineFIFOF` queues separate that event from the MMU input; BinaryMap itself uses combinational input wires. At any snapshot, accepted compute work trails A events by at most two beats per MMU, after subtracting any End events. Window counts have uncertainty of ±2 per MMU.

Debug coordinates are **local**: subtract the DAM rectangle origin from the MMU's placement. For example node 1 has global MMU (3,1), but its log says RMU[0,1]. Standalone PMUs occupy distinct local coordinates.

The old trace has 261,235 such replayed A events. The cycle 40,000–69,184 window contains 110,962 events across 16 MMUs, giving **23.7626% estimated accepted-issue utilization**, with ±0.00686 percentage points of queue-occupancy uncertainty. Per-node window counts are 6,928–6,938. This corroborates the poor old tiling independently of completed output, and can track the next run while its large output accumulator has emitted nothing. The estimate describes modeled issue utilization; scalar1 mocked arithmetic is not a numerical BF16 validation.

## Source-capacity-safe minimum-traffic alternative

For M1024/K128/N256, the emitted configuration supplied by the roofline analysis has A rank 1 / size_hint 8 / repeat 16, W rank 2 / size_hint 128 / repeat 64, and C rank 2 / size_hint 1024 / accum_rank Valid4. A uses the seven-set small pool. W has two 128-tile chunks, with ample headroom. C fills all 1,024 frames, but `allocationCanProgress` restricts accumulators to a free local set; it cannot create the speculative offchip cursor discussed above. Accumulation RMW and drain operate on the existing 128-entry set table without requiring `next_free`. The position and set-count widths represent 1,024 and 128, respectively. End needs no frame, and there is no second full-size scratch copy. No specific exact-full output-capacity hazard remains in this source review; full runtime validation is still required. This finding was sent to the parent before its unchanged-flow launch.

## Minimum-traffic run: terminal-rank correctness failure

The next run, `min-traffic/m1024_k128_n256/hwsim/dam/run-9kadpgd4`, failed on node 10 at cycle 17,301. The failing operator is the GEMM group's BinaryMap at global (5,5), local (0,0), not an intercell reduction. Both replayed operand counters reached exactly 16,384. Final A is `(st=7,t_st=4)`, while W is `(st=6,t_st=0)`. A and W already arrived at the group with final stops 6 and 5, respectively; their configured PMU replay promotion adds one correctly.

The W terminal trace locates the difference:

| Path | Tiles | Last stop |
|---|---:|---:|
| AddressReader g1(5,9) → g8(4,7) | 1,024 | 7 |
| Three Flatten stages g8 → g13(4,6) | 1,024 | 4 |
| Final Flatten g13 → g15(4,3) | 1,024 | 3 |
| StepParallelize lane 0, g15 → g21(3,4) | 256 | 2 |
| Three TiledReshape stages g21 → MMU g34(5,5) | 256 | 5 |
| W PMU repeat promotion → BinaryMap | 16,384 | 6 |

`StepParallelize.forward_data` forwards the input message unchanged. Its lane rotation distributes rank-2 chunks, so only the last lane receives the original stream's final level-3 stop; lane 0's final data retains level 2. The three reshapes then correctly produce level 5, versus the A broadcast's level 6 before replay. This is upstream terminal-rank handling, not evidence of PMU capacity overflow, dropped beats, or incorrect replay count. The parent is investigating the compiler/stream-shape contract. The run's high provisional utilization is not a valid completed performance result until this correctness failure is fixed. No source edits or builds were made during diagnosis.
