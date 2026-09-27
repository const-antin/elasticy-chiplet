# BSC profiling, 2026-09-26

## Live production observations

The active builds explicitly use CHIPLET_GRID_N=1, NODE_LAYOUT and SIM_SCALAR_BITS=1. At approximately 18 minutes they were generating mkSynthBSV_PMU. The synthesis boundary is present; this expensive pass happens inside that boundary. A boundary prevents multiplication into parent modules, not compilation of the PMU itself.

Three-second stack sample of PID95427: all1,573 main-thread samples in copying GC, mostly evacuate. Footprint9.0GiB. PID95428 sampled~30seconds later: footprint11.8GiB, dominated by expression comparisons including ISyntax_cmpE and related runtime frames. Combined footprint20.8GiB; system swap10.8GiB. ps RSS misleadingly showed only~360–386MiB due compressed/paged memory. These snapshots establish memory/GC pressure and expression processing; they do not establish GC percentage over the whole build or prove a single causal source.

## Controlled small routing experiments

Actual generated5/6endpoint NodeLayout. Runtime coordinate inputs,11independentcalls to routingDirection, same returned Maybe#PMUDir, cold package/elaboration/scheduling to .ba. BSC2025.07, -sim -u -v -show-stats, RTS -s, /usr/bin/time -l. Three repetitions. Running alongside two production builds; absolute wall times include contention. Heap allocation is a more stable comparison. No production source changes.

| Endpoints | Variant | Median wall | Allocated heap |
|---|---|---:|---:|
|5|Tagged priority baseline|0.720s|1.575GB|
|5|Packed priority, same if chain|0.494s|1.211GB|
|5|Packed OR of matches|0.558s|1.331GB|
|5|Precomputed literal conditions, no Integer loops/helpers|0.690s|1.636GB|
|6|Tagged priority baseline|1.044s|2.120GB|
|6|Packed priority, same if chain|0.574s|1.423GB|
|6|Packed OR of matches|0.643s|1.593GB|
|6|Precomputed literal conditions, no Integer loops/helpers|1.060s|2.246GB|

Best minimally invasive change: hold the route-selection accumulator in Bit#(3), preserving the existing priority chain, then unpack once on return. Same routing conditions, priority, cycle latency and external type. Six-endpoint microbench is45%faster with33%less allocation. Baseline transform phases took0.39+0.11s vs packed0.04+0.02s; expansion0.14vs0.13s. Thus the observed win is transform simplification, not Integer elaboration removal.

All variants were compared at runtime for all4,096coordinate combinations (3bits per coordinate), for each layout:8,192testcases PASS including invalid/hole coordinates. These are function-equivalence tests, not whole-PMU regression evidence.

Scaling with6endpoints, single runs:

|Calls|Baseline|Packed priority|Allocated baseline/packed|Maximum live heap baseline/packed|
|---:|---:|---:|---:|---:|
|44|3.145s|1.195s|5.740/2.892GB|38.4/26.3MB|
|88|5.987s|2.211s|10.666/4.894GB|125.5/45.0MB|

This isolated path approaches2.7x, not10x. Whole-core speedup remains unmeasured; route complexity interacting with the large PMU may differ.

## Negative result: nested union wire storage

Small fanout example mirrored Maybe#Message -> Message.body union -> Data union,256bit tile,16/64consumer rules, runtime input and observable registers. Switching DWire storage to Maybe#Bit#SizeOfMessage and unpacking for readers gave essentially identical allocation:64rules1.323GB tagged vs1.328GB packed. No evidence to propose blanket wire packing. It does not rule out improvements to other union expression construction or storage patterns.

## Pending escalation

Prepared isolated baseline and packed-priority full source snapshots plus benchmark_core.py. This measures only mkSynthBSV_PMU with actual five-endpoint NODE_LAYOUT and production flags, verbose stages/RTSstats/peakRSS. Not launched: adding a third~10GiB compiler while two are active would intensify swapping. The automatic worker has been stopped following the user’s optimization freeze. See README.md for the complete-node baseline/combined measurement plan, immutable snapshots, and coordination gate. Need whole-core before/after and existing loan/2,304tile spill regressions before applying proposed patch. No checks, capacities, bandwidth, synthesis boundaries or runtime behavior intentionally changed.

Files: refined-results.jsonl (filter exit0; early syntax-error probes retained), scaling-results.jsonl, union-results.jsonl, equivalence-{5,6}/test.log, packed-route.patch, benchmark_core.py. Live stack samples /tmp/bsc-profile-95427.txt and /tmp/bsc-profile-95428.txt.

## Stronger candidate: combinational function boundary

BSV `(* noinline *)` on routingDirection produces a separate combinational `module_routingDirection.ba`. It has no register, queue, or added cycle. This avoids expanding the whole function separately into each call context. Two repeats, six-endpoint layout:

|Calls|Original inline baseline|noinline alone|noinline plus packed accumulator|
|---:|---:|---:|---:|
|11|1.044s|0.503s|0.410s|
|88|5.987s|0.637s|0.600s|

At88calls, allocation drops10.666GB→1.509GB, about7x; compile wall drops~10x in this synthetic slice. At actual11call count the slice improvement is~2.55x. This still does not justify claiming10x PMU or node compile speedup.

The noinline packed function passed the same8,192runtime coordinate comparisons, including per-cycle equality with inline original. Logs equivalence-noinline-{5,6}/test.log. Fullcore candidate prepared under packed-noinline; benchmark_core.py accepts that variant. Whole-PMU regressions pending; production files untouched.

## Additional source candidates and negative experiments

1. `HybridVCTypes.hybridRoute`: a combinational noinline boundary. Router source calls this from each of 8 x 24 candidate rules. The independent-call microbench showed 0.812s inline versus 0.603s noinline at 192 calls, 1.889GB versus 1.371GB allocation (initial 4-bit coordinate measurement). Exact production 6-bit coordinate repetition is in the final four rows of hybrid-results.jsonl. At 24 calls the difference is negligible. Candidate patch: hybrid-noinline.patch. This is not a measured whole-router speedup; its real shared arguments and scheduling may change the result.

2. `BSV_PMU.findEvictCandidate`: packed accumulator preserves highest eligible eviction rank. At eight independent calls, 0.482s tagged versus 0.361s packed, 1.101GB versus 0.797GB allocation. At a single call it is only 0.258s versus 0.245s. Actual function is small and called only a few times, so expected whole-core impact is limited. Candidate patch: eviction-packed.patch. No capacity or eviction-policy change.

3. Action closures inside `Maybe#(Tuple2#(ChannelMessageBits, Action))` in ReconfigurableMatmulUnit, ReconfigurableMetaUnit and ReconfigurableScalarUnit looked suspicious. The initial dynamic-selector reproduction found no gain when replacing closures with explicit owner-index ack dispatch: four sources 0.271s both; 16 sources 0.339s original versus 0.345s explicit. No blanket refactor proposed. The full scalar operator priority tree remains a hypothesis, not a demonstrated hotspot.

The pending whole-core reservation was cancelled at the parent's direction so large builds continue. The waiter received SIGINT, executed its finally to resume dispatcher95372, and exited. No whole-core candidate or baseline was launched. Production source remains unchanged. Lightweight timestamp capture continues in system-stages.jsonl for end-to-end accounting.

The more faithful nested-priority Action selector microbench also failed to establish an allocation win: at eight alternatives, original 0.293s / 0.638GB versus explicit packed owner 0.276s / 0.673GB. At 32 alternatives see ack-priority-results.jsonl. Given the absence of a consistent improvement at actual-sized choices, no production Action-selector refactor is justified by these results.

Additional source-candidate runtime checks passed: 65,536 eviction mask/rank combinations (every 8-bit mask crossed with every 8-bit rank, varying payloads) and 131,072 deterministic hybrid-route comparisons using the exact 6-bit coordinate width. This is whole-function comparison, not whole-router/PMU equivalence. Log: more-equivalence/test.log.

## Completed first-pair end-to-end accounting (parent verification)

First class: start18:54:52, BSV_PMU.bo19:04:19, mkSynthBSV_PMU.ba19:22:02, mkDamNode.ba19:25:02, node.so19:28:56:34m04 total. Second class: start18:54:52, BSV_PMU.bo19:04:20, PMU.ba19:21:51, DamNode.ba19:25:05, node.so19:29:41:34m49 total.

Approximate stage shares:9.5minutes before core (dependencies/schedulers/routers/etc.),17.5–17.7minutes PMU core (51–52%),3minutes remaining BSV groups/system,4–4.6minutes Bluesim C++generation/compilation/link. These are wall-clock intervals inferred from artifacts under concurrent compilation, not isolated CPU measurements. Even a10x PMU-only speedup yields only about1.85x complete-node speedup. The full-system10x target requires improvements beyond that core.

## Later production sample (2026-09-26 20:32 PDT)

Read-only one-second sample of BSC19769 after29minutes: physical footprint19.4GiB, peak19.4GiB.157main-thread samples included45evacuate and5ISyntax_cmpE frames. This is an instantaneous snapshot, not a whole-run GC fraction. It reinforces that psRSS understates actual compressed/swapped allocation and that a third fullcore compiler is unsafe. No production scheduling changes were made.

## Routing micro width qualification and exact repeat

Early routing slices used real endpoint tables but3-bit PMUCoord to include out-of-range coordinates. Current4×2/4×3 production geometry has2-bit coordinates. Exhaustive3-bit functional comparisons cover the production domain, but timing should use the new exact-width repeat. With11calls and two samples: six endpoints baseline1.004/1.002s vs packed+noinline0.414/0.415s (2.42× mean), allocations2.122→1.062GB. Five endpoints baseline0.859/0.693s vs0.368/0.381s (2.07× mean), allocations1.576→0.984GB. The spread in5-endpoint baseline shows host contention. Full-core snapshots have always used actual Parameters-derived widths.
