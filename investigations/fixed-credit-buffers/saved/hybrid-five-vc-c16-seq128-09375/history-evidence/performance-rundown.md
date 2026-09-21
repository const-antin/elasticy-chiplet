# KV reader performance investigation

Latest result: [dependency-aware placement](dependency-search/report.md) improves the previous 14-credit best to **0.5792 / 0.5790 tiles/cycle**, **32,016 cycles**, independently reproduced. Earlier results below remain historical controls.

New compiler credit-cost integration and five controlled placements: [measured results](compiler-credit-cost/report.md). All complete, but none outperform the prior best; full fork/join path timing remains unmodeled.

Fresh repeat measurement and scope of the separately committed size-one optimization: [replay recheck](replay-once-recheck.md). The best experimental mapping also includes broader multi-tile replay-once removals, which are excluded from that narrow commit.

Current-main hardware (`b2537f92`) reproduces the previous best 14-credit result: **0.5158 / 0.5162 KV tiles per cycle**, with full completion in **36,184 cycles**. The controlled FlashDecode-factor sweep below is limited to about **0.333** by a different fixed placement's credit round trip. The 0.9 target at 14 credits remains unmet.

## New current-main measurements

The hardware includes current-main PMUs and input-closure fixes, plus the same experimental YX credit routing, internal stage bypass and four-entry credit-return FIFO. The compiled workload is held fixed and re-encoded against current main's configuration ABI; this is not a fresh benchmark of main's default compiler mapping.

In the factor sweep, sequence tile width stays at 32 tokens (two physical tiles/update). Packing and placement are identical across all four factors. Group 15 is moved from its shared site (10,10) to the unused PMU site (8,7), with its local order reset to zero. Every row completes exactly 37,888 issues, responses and outputs, plus one End, for each KV reader, and the full fabric drains. Reader rates use cycles [10000,15000).

| FlashDecode factor | Total cycles | KV104 tiles/cycle | KV120 tiles/cycle |
|---:|---:|---:|---:|
| 2 | 139,023 | 0.2840 | 0.2842 |
| 4 | 119,427 | 0.3334 | 0.3336 |
| 8 | 119,429 | 0.3334 | 0.3336 |
| 16 | 119,427 | 0.3334 | 0.3336 |

The same 26,626 valid tokens are retained in every case. Common padding produces 75,776 token positions and 37,888 physical reads per reader. Reader rates include padded work. The earlier best configuration uses the original 15,104-read workload, so its total cycles must not be compared directly with this larger sweep.

The original sweep placement stalls on current main at exactly 182 / 132 issued KV tiles, just as it does on the older hardware. Moving only group 15 removes that deadlock. In the completed relocated run, channel 590, **g105 (2,2) -> g106 (5,14)**, has exactly **21 cycles forward, zero destination waiting, and a 21-cycle minimum credit return**. With 14 credits, **14/42 = 0.3333** explains the observed ceiling. More scan contexts do not increase that route's in-flight budget.

The direct replay of the previously best 14-credit configuration also passes on current main, with all 15,104 tiles per reader and final Ends. Its 36,184 cycles and 0.5158 / 0.5162 busy rates exactly reproduce the earlier result. Its channel 618 still has about 13 cycles forward, 13 back, and zero destination waiting: an optimistic **14/26 = 0.5385** ceiling, close to the measured rate. These controls do not show a new PMU throughput regression.

A separate, completed **older-base 48-credit** factor sweep measured approximately **0.285, 0.566, 0.806, 0.805** for factors 2, 4, 8, 16. It demonstrates a benefit up to eight contexts in that configuration, followed by a plateau. Its placement and hardware base differ from the new 14-credit sweep; it is not an isolated 14-versus-48 credit comparison.

Artifacts: [current-main factor results](flashdecode-factor-sweep/current-main-report.md), [best-configuration replay](flashdecode-factor-sweep/current-main-best14.json), [limiting channel ledger](flashdecode-factor-sweep/current-main-limiting-channel.json), [older-base 48-credit factor control](flashdecode-factor-sweep/report48.md).


The target is sustained busy-phase KV reader issue/output rate near one physical tile per cycle. Aggregate chiplet-side throttling is bypassed; directional mesh links remain limited to one flit per cycle. Tensor payload arithmetic is mocked. These experiments validate control, metadata, counts, completion, and simulated cycle behavior, not numerical attention results, real DRAM service, or achievable clock frequency.

## Changes with the strongest measured effects

These are separate controlled comparisons, not additive speedup factors.

| Change | Measured effect | Interpretation and limitation |
|---|---|---|
| Remove unnecessary replay-once PMUs on P, K and V paths | Busy reader rate about 0.42 -> 0.50 -> 0.724; full cycles 36,026 -> 33,242 -> 28,118 | The original PMU/token bookkeeping was a real bottleneck. The compiler now recognizes appropriate replay-once loops after downtiling. Buffer removal still requires semantic and bounded-buffer safety; not every Bufferize is dispensable. |
| Fix overloaded placement with measured channel demand | Full cycles 69,240 -> 29,552 with packing, operators and scan sites fixed | One directional lane previously carried about 3.99 transfers per KV tile. One-tile/cycle links do not imply one-KV-tile/cycle when several derived flows share them. |
| Bypass internal group pipeline stages | Busy reader rate 0.725 -> 0.875; full cycles 28,118 -> 23,425 | Measured feedback-to-next-output delay fell from 7–8 to about 3 cycles. The experiment also changed FIFO depth; the failed depth-only control prevents assigning the entire gain to bypass latency. No Fmax claim. |
| Increase credit-return FIFO depth from 1 to 4, while retaining 48 forward credits | Busy reader rate 0.875 -> 0.915; cycles 23,425 -> 23,158 | The receiver was blocked by inability to return credits, despite its consumer being ready. Measured feedback input credit-FIFO stalls fell from 51.05% to 10.02%. |
| Repack and place for 14 credits | Busy rate about 0.437 -> 0.516; cycles 40,415 -> 36,184 | Real improvement, but long unloaded round trips still impose a credit-window limit. This is a different configuration from the current factor sweep. |

The best historical 48-credit manual configuration completed at 0.9146/0.9144 tiles/cycle in cycles 10,000–15,000, about 0.926 over 10,000–20,000. The new small-stream PMUs reproduced this result. The best tested compiler-generated configuration reached roughly 0.854. Therefore the hardware demonstrated the requested average rate on one configuration, but the compiler has not reliably reproduced it and 14 credits remains below target.

## Correctness fixes and low-payoff performance changes

- The PMU final-retirement/End race fix restores full completion; the controlled busy throughput remained about 0.804. It is a correctness fix, not a bandwidth improvement.
- Y-first reverse-credit routing is committed and pushed as `083fe22a` on `fix/credit-return-yx`, with 48 credit-routing cases, 16 data-XY cases and eight switchbox phases passing. It is required to reverse the forward X-first route. Packing must also respect external physical-group bandwidth. These structural fixes prevent invalid assumptions; they do not remove legitimate directional-link sharing or long routes.
- Grant-driven router arbitration fixes reproduced unfairness and transit starvation. On the workload, however, 0.804 -> 0.806 is a small change. A real router defect need not be the dominant application bottleneck.
- Per-VC receive readiness fixes a reproduced case where one full VC blocked every VC on that direction. The microbenchmark improved from zero to full ready-VC service. The original-placement workload again improved only slightly, to about 0.805. Boundary staging can still have head-of-line blocking.
- Simply packing the score chain more tightly was harmful: roughly 0.804 -> 0.467 before placement optimization, and only 0.744 after it. Fewer external edges can create worse contention or operand imbalance.
- Shortening only the alternate max-operand path did not improve total throughput: roughly 0.804 -> 0.778 in one controlled placement experiment; another repacked comparison went 0.744 -> 0.735. Moving one branch can create a different shared-lane bottleneck.
- Larger physical chunks per scan update did not help at fixed eight contexts and 48 credits. With identical padded work, rates fell about 0.806, 0.789, 0.736, 0.632 for 2, 4, 8, 16 tiles/update. This is distinct from increasing the FlashDecode factor. The 16-tile arm required a research-only replay-elimination cutoff relaxation, so it is not a production lowering claim.

## The fundamental limits

1. **Storage needed for progress across scheduled phases.** A site shared by two nominal phases cannot be reused if the earlier group must drain through the later group before it can finish. In the older-base 14-credit factor controls, group97 and group15 shared PMU(10,10). Group15 waited while group97 remained backpressured, suppressing the rescaling operand needed by the sum scans. All factors stalled at the same reader counts. A one-group relocation to unused PMU(8,7) broke the early stall. The relocated older-base run passed all 37,888 tiles per reader and full drain in 119,429 cycles. Current main reproduces the original stall at exactly 182/132 issued tiles, and the relocated factor-four case passes full drain in 119,427 cycles. Scheduling legality must include buffered overlap and backpressure, not just graph phase labels.
2. **Credit-window bandwidth.** A continuously ready path with C credits and unloaded round trip R cannot sustain more than C/R tiles/cycle. Historical 14-credit traces show 32-cycle RTT with zero destination waiting, matching 14/32=0.4375; after repacking another exposed path had 26-cycle RTT and measured rate about 0.516. The relocated factor-eight control exposes channel590 from g105(2,2) to g106(5,14): exactly 21 cycles forward, zero destination waiting, and about 21 cycles return, matching 14/42=0.333. The completed current-main factor-four trace independently confirms exactly 21 cycles forward, zero destination waiting and a 21-cycle minimum return on this same channel. For >0.9 with 14 credits, a full-rate path needs RTT below about 15.6 cycles, or a different credit/transport architecture. Queue-inflated mean RTT is not an independent proof of a hardware ceiling.
3. **Shared physical lane capacity.** Every directional link has one flit/cycle total across its users. Placement needs actual data expansion/reduction rates, forks, and directions; wire length alone misses overload. Average demand also misses synchronized bursts.
4. **Recurrence latency versus independent contexts.** Multiple FlashDecode contexts can hide a scan's feedback latency. They cannot remove a saturated link, a credit-window limit, a missing operand, or a phase-scheduling deadlock. Direct trace measurements—not the presence of a Scan node—must establish whether feedback is actually last to arrive.
5. **Fork/rejoin buffering and operand alignment.** A short branch can fill with data while waiting for a longer branch. In the ~0.804 configuration, channel601 had about 37 cycles of destination waiting in a roughly 60-cycle total RTT. The fresh operand often arrived last at the scan, followed by its output about three cycles later. This points to branch delivery and storage, not solely slow scan arithmetic.

## What works, and what is needed next

The readers and basic interconnect can sustain the target rate in the demonstrated 48-credit manual configuration. Removing unnecessary PMU work and reducing measured control latency help substantially. Size hints are consumed by the PMU wrapper: four PMUs in the current compiler control qualify for eight-tile small pools. The eight-frame-per-set implementation does not pool every hinted buffer; hints of 16 or 32 stay on the general path. Pools improve eligible storage handling but do not solve route capacity or phase aliasing.

For reliable near-one-tile/cycle reads, first make phase reuse safe under finite buffering and validate full drain. Then jointly optimize packing and placement for directional demand, unloaded credit round trips, scan recurrences, and fork/rejoin storage. At 14 credits, long full-rate edges need shorter/faster routes, more local buffering with independent credit segments, or a larger credit budget; extra scan contexts alone cannot defeat C/R. More contexts should be used where the trace establishes a recurrence-concurrency limit. Router fairness/readiness fixes are worth keeping for robustness, but the measured application gains do not justify treating them as the main performance solution.

Evidence: replay-once-and-scan-progress.md; new-pmu-results.md; router-arbitration-study.md; score-chain-repacking-study.md; chunk-size-sweep/report.md; flashdecode-factor-sweep/current-main-report.md.
