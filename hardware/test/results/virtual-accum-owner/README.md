# Owner-executed accumulation qualification

**Historical slow candidate.** Final step-4 qualification is recorded in
[tail-validity/README.md](tail-validity/README.md); all performance gates now pass.

Baseline: published step 3, `029895dc08547bf962340a46c965b23347ef462e`.
The candidate adds nonparallel remote updates; parallel virtual accumulation and
remote pipelining are outside this milestone.

`focused.json` records the common hardware hashes, per-fixture and simulator
hashes, build-log hashes, and all case verdicts. Full logs remain at the artifact
paths recorded there. The legacy small and retention runners do not capture
source provenance themselves; their test/binary hashes were recorded after the
run while the candidate source stayed frozen.

| Suite | Passing cases |
| --- | ---: |
| Issue #73 host replay | 14 |
| Wide partials | 25 |
| Remote storage and context reuse | 50 |
| Mixed ordinary reads and atomic traffic | 17 |
| Reciprocal updates | 4 |
| Resident path with a neighbor available | 1 |
| 35 concurrent remote issuers | 1 |
| Small accumulation | 94 |
| Retention, general/hinted pairs | 69 |

The resident-neighbor case accepts 32,768 inputs over 32,894 cycles and finishes
in 34,602 cycles, exactly matching step 3. It also asserts no remote traffic.
Retention results match step 3 exactly. Small-accumulation timing differences
are recorded separately; correctness passes in every case.

Before the progress buffers, 13 of the 17 mixed-traffic cases failed to complete
an atomic update while the ordinary output was held. The candidate passes all
17 and verifies the update's readback before releasing that output. A host
regression discovered during development also remains covered: the owner must
serve a committed release-on-End final payload even when its unused successor
is still pending. All 14 host cases pass after the explicit terminal-read fix.

The full shuffle fixture completed all 57 cases with correct payloads and
metadata. Forty-nine results match step 3 exactly; eight spill cases take
3.5–12.6% more execution cycles. For example, `row_spill_b12` increases from
25,121 to 28,285 cycles, predominantly in the fill phase. The performance gate
has **not** passed, and the implementation remains unpublished.

The throughput sweep was intentionally stopped at 19/120 completed points:
all 19 pass correctness, 18 match timing exactly, and the remaining point
improves. It is not full throughput qualification. On interruption, the shuffle
runner's executor drained its already queued cases before exiting with
KeyboardInterrupt; its raw status consequently says `running` despite recording
57 completed cases and no failures. `qualification.json` preserves that
orchestration distinction. Interrupted v1 runs do not count as evidence.

`shuffle-comparison.json` and `throughput-partial-comparison.json` contain all
observed timing differences. `provenance.json` confirms identical benchmark
harnesses and driver binaries, with only `BSV_PMU.bsv` and `PMUTypes.bsv` changed
in the hardware sources. The separate [parallel semantics review](../../../docs/pmu-parallel-accumulation-review.md)
records why milestones 5–6 were stopped before production changes.
