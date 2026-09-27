# Closed PMU reference feedback

A non-passthrough Bufferize with one reference output directly equal to its reference request and no other reference consumer no longer occupies physical reference input/output lanes or routing targets. This is an identity replay, emitted as `count=1, promotes=False`. The graph's `self_loop_repeat` remains zero, so DFSIM keeps the original stream shape. Explicit `RepeatStatic(1)` still introduces its singleton dimension and remains promoting; transformed/exposed feedback is excluded from the new optimization.

Passthrough remains a separate mode: it emits no references or reference End in hardware. Its bookkeeping self-loop is omitted, and a genuine external reference consumer is rejected. This compiler commit also preserves the earlier tested passthrough correction.

The existing RMU internal controller already implements identity semantics: on its final (only) copy it preserves the reference stop when promotion is false, passes t_st unchanged, and deallocates the consumed reference. The reference End is captured internally and returned to the PMU; completion waits for data and reference retirement. Count1 does not enable the PMU core's multi-copy replay path. Rank, storage_limit, accumulation and logical-stop settings are unchanged.

## Compiler regression

`/tmp/model-pmu-identity-before.log` fails the new direct identity case at missing internal-channel classification. `/tmp/model-pmu-identity-after.log` passes all nine PMU packing/emission tests, including actual BSV config and route output, unchanged storage5/accumulation settings, explicit singleton promotion, external reference exclusion and passthrough behavior.

## Hardware regression

`elasticy/test/PMUIdentityFeedbackTest.bsv` compares count0 external feedback with count1/nonpromoting internal feedback. Plain buffers use rank3 and storage5; arithmetic buffers exercise forced drain on End. Both use nonzero t_st and delayed output consumption, verify payload/st/t_st, reject duplicate or early End, and require the RMU completion predicate. Scalar1 arithmetic wraps -1 + -1 to zero.

`investigations/new-models/tools/check_pmu_identity_feedback.py` reuses the combined cached synthesized PMU in an isolated filesystem copy, with the exact original layout/defines. It verifies essential source hashes against the cache snapshot, records fixture and source hashes, and rejects runtime failure or scheduling-conflict output. This is a focused local-memory test, not a neighbor/off-chip performance validation or proof that the current DFlash transport stall is fixed.

## Runtime policy and Rustsim compatibility

The emitted storage_limit stays unchanged. A newly internal loop can become eligible for the existing bounded short-stream pool when size_hint is in range; the pool's reservation count can be larger than storage_limit to cover the pipeline allowance. The size_hint4 fixture variant checks this actual mode transition for plain and accumulated streams. No pool formula or hardware capacity was changed.

Rustsim's nonparallel replay previously added st+1 for every positive repeat count, despite already receiving a separate self_loop_promotes field. The new count1/nonpromoting configuration exposed that bug. The condition now checks the promotion flag. A three-way regression compares external count0, identity count1/nonpromoting, and genuine count1/promoting, checking payload, st, t_st and the attached legacy End flag. Before: identity's final stop3 instead of2. After: focused regression and all18 SMU tests PASS. This does not claim to repair the unrelated legacy partial-End accumulator gap documented in the accumulator report.

## Final evidence

- Compiler packing/emitter tests: 9/9 PASS.
- Rustsim SMU tests: 18/18 PASS.
- Cached production hardware: all eight A/B cases PASS (four general-path, four size_hint4 pool-eligibility variants).
- Logs, source hashes and cache-bound manifests: `artifacts/hardware-debug/pmu-identity-feedback/`.
- The fixture uses the cached 16x16 scalar1 synthesized PMU; no global node builds were launched.
