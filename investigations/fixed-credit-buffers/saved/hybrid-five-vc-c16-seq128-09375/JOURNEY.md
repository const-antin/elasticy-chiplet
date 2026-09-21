# Summary of how we reached .9375

This history was cross-checked against the original agent log, retained experiment reports, source commits, and current program configurations. Earlier studies changed credits, geometry, workloads, FIFO implementations, and measurement windows. Their gains are separate controlled comparisons, not additive speedups on one benchmark.

## 1. Establish the measurement and remove unnecessary work

The early issue52 workload ran near .144 tiles/cycle, with four contexts and an aggregate chiplet-side bandwidth cap. Shortening feedback routes and improving recurrence/congestion-aware placement helped, but later measurements exposed shared-link and chiplet-boundary limits. The performance study subsequently bypassed the aggregate cap while keeping each physical directional mesh link limited to one flit/cycle.

Several PMUs were buffering data that was replayed only once. Replacing the unnecessary buffer/token loops with equivalent metadata operations removed work without changing tensor arithmetic order. In a controlled historical 48-credit study, removing the P buffer at g122, then K/V buffers at g80/g117, improved busy throughput approximately .42→.50→.724 and execution 36026→33242→28118 cycles. The broader experimental multi-tile rewrite must not be credited solely to the separately scoped single-tile compiler fix.

## 2. Fix placement, packing and phase reuse

The important placement lesson was to model directional traffic and full fork/join paths, not just wire length or an individual feedback edge.

| Historical change | Evidence / outcome |
|---|---|
| Initial manual feedback placement | Feedback routes 10/16/22 hops became 4/6/4; execution 104887→84866 cycles in the original capped regime. |
| Measured-flow placement with scan sites pinned | Removed a link carrying about 3.99 transfers per KV tile; execution 69240→29552 cycles with packing/operators unchanged. |
| Respect directed physical-group bandwidth in packing | Multiple logical full-rate streams on one directed group connection create a real capacity limit; tighter packing is not automatically faster. |
| Move a phase-conflicting group | g15 shared PMU(10,10) with g97 and could not start while the older phase waited on it. Moving g15 to unused PMU(8,7) restored completion in the factor sweep. This was a placement/phase-liveness issue, not a proven PMU datapath bug. |
| Repack/place for 14 credits | About .437→.516; execution 40415→36184. Long credit round trips remained limiting. |
| Dependency-aware placement | Accounted for the whole alternate operand path: mean 41.163→35.071 cycles; .516→.579 and 36184→32016 cycles in that older geometry. |
| Fresh GRID_N=2 graph and global refinement | Four 5×6 chiplets, 10×12 global sites, fresh 153-group graph. Initial .249/65439 cycles improved through roughly .467, .499 and .519/33990 as traffic and fork/join costs were refined. This was not a geometry-only permutation of the older graph. |
| Retained GRID_N=2 placement | Net compiler→mobile32 relocation moves 146 groups. Exact old/new coordinates for every moved group are in `placement-history.json`; whole typed-site permutations preserve phase aliases and site order. |
| Buffer the early max-operand branch | Insert passthrough PMU in unused g113 slot on ch601, input/output port1; no relocation. About .519→.587 and 33990→30460 cycles on the historical model. |
| Insert the score relay | Reuse g25's unused PMU and port3: g105→g25→g107, splitting ch591 and adding ch10001. Preserve g25's existing control functions; no relocation. PMU fixes were needed for reliable drain and spill throughput. This remains in the saved program. |
| Final feedback placement on production pipeline FIFOs | Swap complete IO sites (3,0) and (1,5), moving g4/g8/g49/g128 and rewriting targets. g128→g129 distance falls 5→2 hops. Busy mean .4629→.5929; execution 41348→36515 cycles. |

The retained g113 and g25 PMUs are program-level uses of existing hardware, not added hardware units. They are distinct from the later paired selector buffers, which were rejected on current main. No placement change followed the final four-group swap: the hybrid, C16, length128, and five-VC runs all retain it.

## 3. PMU bugs we identified or incorporated fixes for

| Defect | Mechanism and evidence | Resolution |
|---|---|---|
| Accumulating PMU loses final End | Input End and final-tile retirement in one cycle each observe the other's old state; neither requests output End. The accumulation timing probe reproduced one failure among 33 delays. | Read the later CReg port so End observes same-cycle retirement. All 33 delays pass; the failed full run then completes. PR59 / `f522dc0c`. Busy throughput stayed .804: a correctness fix. |
| Passthrough storage-limit deadlock | Chunk accounting charges admission, but passthrough emits no reference/token to refund it. Admission eventually wedges. | Exempt passthrough from the reference storage-limit gate; RTL `9e6a226d`, compiler configuration exemption `bde87bea`. |
| Passthrough final-tile livelock | A load rule fires while caught up to the writer but issues nothing; it blocks the rule that accepts the End needed to advance. The unit test returned 39/40 tiles and timed out. | Correct rule readiness/tail guarding in `9e6a226d`; complete final tile/End handling, including the fully bypassed case. |
| Initial passthrough throughput limitation | The storage path incurs per-set overhead even with an always-ready sink. | `9e6a226d` adds ordered cut-through while empty: ideal sink reaches 1.000. It switches permanently to storage after a spill to preserve ordering. |
| Post-stall spill-path throughput collapse (GH63) | One refused cycle changed subsequent service from 1.000 to .666: 192 tiles took 288 cycles, with four idle cycles per eight-frame set. | `13931df4` removes unnecessary eviction-list bookkeeping for passthrough pages. The same 192 tiles take 196 cycles (.9796), order/boundary checks pass. The bypass does **not** re-arm; the spill path becomes fast. Re-arming was the earlier agent's incorrect proposed diagnosis/fix. |

The controlled application PMU spill fix reduced execution 27378→26998 cycles and g25 input destination waiting about 10.82→.02 cycles. Other joins absorbed the freed capacity, so this was a real secondary bottleneck, not the whole application limit. We freshly rechecked the .9796 post-stall result on production hardware before doing further FIFO-PMU experiments.

Upstream small-stream PMU pools were also integrated; they reproduced the historical .915 result without changing its critical throughput. They should not be credited as another measured application speedup.

## 4. Interconnect fixes and the FIFO confusion

Earlier research corrected reverse credit routing to YX so it retraced XY data routes (`083fe22a`). It also exposed clock-driven arbitration unfairness/transit starvation and receive readiness that incorrectly required every VC FIFO to have space. Isolated tests showed real fixes; application gains on the tested placement were small, around .804→.806.

Some fast historical models silently carried experimental internal `mkSizedBypassFIFOF(2)` stages and four-entry credit-return queues. They were not default-main hardware. At 48 credits those separate experiments reached roughly .725→.875→.915, but they were not acceptable evidence that one-entry PipelineFIFOF had stopped supporting II=1.

We traced the bypass overlay to an earlier local Codex experiment, rebuilt controlled main variants, and tested the actual MUL→ADD→Broadcast compute group. PipelineFIFOF sustains 256 outputs in 256 consecutive cycles, as does the bypass variant; bypass mainly changes latency in that probe. An ordinary registered size-two FIFO substitution instead created a BSC scheduling conflict and was rejected. A depth-four credit-return queue alone made no application improvement with production pipeline stages. We retained **mkPipelineFIFOF**, as requested.

## 5. Rejected experiments that mattered

- Reader reservation queue 8→32: exactly unchanged 27378 cycles and .6664/.6654 on the historical control. Full queues were a symptom of downstream backpressure, not proof that reader capacity was the cause.
- Paired selector buffers in g69/g101: historical frozen-model execution improved 26998→25946, but current-main pipeline execution regressed 41348→41980. Not retained.
- Extra ch727 relay: improved its credit round trip but slowed the historical application about 19% by adding latency to the already-late fork branch. Not retained. One dual-relay trial also clobbered an occupied target and was invalid.
- Tighter score-chain packing, compact CU rows, isolated operand-path shortening, more group-output storage, and larger tiles per update often worsened link contention or branch imbalance.
- Current-main packed-addend trials reached only .246 or .482 versus .593; early fork buffering about .278. Rejected.
- Multiplier FIFO: window throughput was neutral and its data stream matched, but the final phase stopped retiring. Rejected; this remains a phase-retirement interaction, not a demonstrated isolated PMU bandwidth regression.
- Sixteen contexts with the original short-sequence mix regressed to about .200. Production Select serializes initialization behind pending discard for one-iteration contexts. Isolated trip1:16 outputs in241cycles; trip2:32 outputs in32cycles. This limitation was flagged, not fixed in the saved version.

The old agent's claim that the remaining problem was immune to placement or interconnect changes was too strong. Later controlled experiments found both shorter-feedback placement and hybrid/private-path transport to be substantial levers.

## 6. The final measured climb

| Step | Busy-window mean tiles/cycle | What changed |
|---|---:|---|
| Production pipeline baseline | .4629 | Fair current-main reference, old placement |
| Shorter feedback placement | .5929 | Four-group IO site exchange only |
| Hybrid interconnect | .6403 | Private hop-by-hop paths plus E2E fallback; original workload |
| C16, all sequence lengths128 | .8587 | Enough independent contexts and eight iterations/context; workload changes here |
| Five total VCs | **.9375** | Four private + one fallback VC; identical program/workload to the .8587 row |

The original hybrid C8 recurrence averages about25cycles for16KVtiles of independent work. Sixteen contexts help only when the sequence is long enough to avoid the separate short-trip Select limitation.

At .8587, g129→g123 still used the14-credit fallback over ten hops. It admitted2149updates/5000cycles; twice that rate predicts .8596KVtiles/cycle. The extra private VC changes that connection to100%private and raises reader rates to.9378/.9372. Five VCs require10directional slots instead of8 at unchanged depth2; boundary skid storage also grows4→5. Fallback credits stay14 and internal PipelineFIFOFs stay unchanged.

## 7. What still prevents 1.0

Physical links now run at99.6–100% utilization. The worst link, (1,4)→(1,5), carries5000transfers in5000cycles. Its two dominant flows are feedback g129→g128 and unrelated g112→g115. The reverse-side operand link and the g25 shared branch corridor are also nearly full. More credits, VCs or contexts cannot increase their one-flit/cycle bandwidth. Next: separate those flows through legal placement/packing or reduce their traffic. Numerical details are in `BOTTLENECK.md`.

## Evidence and measurement limits

`placement-history.json` records exact retained coordinate changes. `history-evidence/` preserves earlier reports and component results. Source commits above verify the PMU mechanisms. The original agent log is `/Users/konstantinhossfeld/.claude/projects/-Users-konstantinhossfeld-git-kunle-elasticy-integrated-main/1e574b13-73a5-4edf-8416-805d4cf646ce.jsonl`; useful entries include line218 (older experiment ledger), line671 (passthrough fixes), the entry rejecting the 32-slot reader hypothesis, line1450 (single-stall reproducer), and line1617 (corrected spill-path diagnosis). The old log contains superseded hypotheses; they are not accepted without the subsequent controls.

All performance experiments use mocked tensors. Historical completed runs verify counts, ordering/metadata and End/drain, not numerical attention. The length128 runs deliberately stop at18000cycles, measuring cycles10000–15000. The .8587→.9375 comparison is identical-workload; gains spanning different geometries, credit budgets, or sequence lengths must not be presented as one controlled speedup.
