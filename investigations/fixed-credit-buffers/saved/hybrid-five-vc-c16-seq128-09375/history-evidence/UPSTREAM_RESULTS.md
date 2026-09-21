# Current-main performance investigation

## Decision and scope

Keep **one-entry `mkPipelineFIFOF` internal stages**, as explicitly requested by
the user. Production RTL remains unchanged. Alternative FIFO models in this
directory are diagnostic controls, not proposed implementations.

Reference revision: `70e7237987e60da3ecdc2eb576e43c6495d15667`, protocol 4,
14 network credits, 2×2 chiplets with GRID_N=2, scalar_bits=4. Performance is
measured in simulator cycles. Tensor arithmetic is mocked: these experiments
check control/metadata, tile counts, End, and completion, not numerical
attention equivalence or physical clock frequency.

## Pipeline FIFOs do support II=1 in the critical compute chain

`ComputeGroupII1.bsv` instantiates the actual production
`mkReconfigurableCOMPUTE_DIRECT`, configured like g129: MUL → ADD → two-output
Broadcast. Three independent inputs supply 256 zero-valued tiles and End;
both outputs drain continuously. The harness obeys the input request/response
protocol before sending data.

| Internal stage implementation | Output counts | First output cycle | Output span |
|---|---:|---:|---:|
| Main: one-entry pipeline | 256 / 256 | 218 / 218 | 256 / 256 cycles |
| Diagnostic: two-entry bypass after stage 0 | 256 / 256 | 215 / 215 | 256 / 256 cycles |

Both sustain one tile per cycle. The bypass version starts three cycles sooner.
The main generated BSC schedule has no steady-state arbitration blocker between
the active compute/meta processing rules; configuration application is their
listed blocker. This rules out an inherent II=2 limitation in this chain. It
does not establish II=1 for every operator configuration, uneven operand
arrival pattern, or feedback-dependent program.

Evidence: `compute-ii1-results.json`; full schedules and logs under
`example/out/issue52-study/compute-group-ii1-{main,stagebypass}`.

## Validated program-only improvement with pipeline FIFOs retained

Swap complete IO sites (3,0) and (1,5), moving groups 4, 8, 49, and 128 with
their existing SIDs, phase order, and operators. This places Select g128 two
hops from compute g129 at (2,4), instead of five. All target locations are
rewritten consistently. No contexts, network credits, or FIFO capacity change.

| Current-main hardware, program | Reader 104 output | Reader 120 output | Execution cycles |
|---|---:|---:|---:|
| Unchanged | 0.4626 | 0.4632 | 41,348 |
| Paired selector buffers | 0.4624 | 0.4624 | 41,980 |
| Shorter feedback placement | **0.5928** | **0.5930** | **36,515** |

Rates are tiles/cycle during cycles 10,000–15,000. The new placement improves
average reader throughput by **28.08%** and reduces total execution cycles by
**11.69%**. Its model hash is identical to the unmodified main baseline.

Mean g128 injection → g128 feedback acceptance falls from **27.556 to 19.978
cycles**. The outgoing network/acceptance segment falls from 9.459 to 5.961;
the return segment from 7.839 to 4.442; local g129 residence from 10.258 to
9.575. The local minimum remains six cycles, consistent with preserving the
registered processing stages. Thus shorter feedback placement is a measured
performance lever without extra internal storage. This site exchange also
changes routes for colocated phases, so it is not a perfectly isolated
single-edge latency experiment, nor a claim of globally optimal placement.

Both readers produce 15,104 tiles and one End; the model completes and drains.
After undoing only the candidate's documented site exchange, all ordered
data/End stream fingerprints match the baseline after allocation-address
normalization. No geometry exclusion is needed for this comparison.

Reproduce with `prepare_feedback_near.py`, encode its `PackedConfigs.bsv`
using the same main ABI/grid flags, then run:

```
python3 investigations/fixed-credit-buffers/run_upstream.py --variant main --programs fifo-score-feedback-near
```

The runner deliberately refuses to overwrite an existing run directory.
The prepared program is at
`example/out/issue52-study/grid-n2/upstream-fifo-score-feedback-near/`.
See `feedback-near-config.patch`, `upstream-feedback-near-metadata.json`, and
`upstream-feedback-near-latency.json` for the exact changes and checks.

## Why the earlier hardware comparison was misleading

The frozen model had local overlays, not just older interconnect code:

- Internal stages after stage 0 used `mkSizedBypassFIFOF(2)`.
- Credit-return queues used `mkSizedFIFOF(4)`.
- Credit counters were wider, although the configured allocation was still 14.

Current main already fixes selected-VC admission. Comparing its throughput
directly with that frozen model does not isolate an interconnect regression.
See `FIFO_PROVENANCE.md` for the prior local Codex session that made the overlay.

With the unchanged program on current main, changing only the credit-return
queue to four entries leaves both completion and the measured window unchanged:
41,348 execution cycles, average reader output 0.4629 tiles/cycle. That is not
the useful lever while retaining pipeline stages.

Diagnostic bypass stages improve the same program to 29,858 cycles and average
reader output 0.6575. Combining bypass stages with a four-entry credit-return
queue reaches 28,734 cycles and 0.6973. Thus the queue's benefit depends on the
faster stage implementation; it is not an independent explanation for the
main slowdown. Neither alternative meets the chosen internal FIFO constraint.

The original paired selector-buffer program also fails to improve current
main: 41,980 cycles and 0.4624, versus the unchanged program's 41,348 and 0.4629.
Do not promote that frozen-model optimization as a current-main improvement.

## Remaining bottleneck: feedback and operand waiting

For the g128 Select → g129 MUL/ADD/Broadcast → g128 loop, the current-main trace
gives these means during cycles 10,000–15,000:

| Segment | Main pipeline stages | Diagnostic bypass stages |
|---|---:|---:|
| g128 injection → g129 acceptance | 9.459 cycles | 8.551 cycles |
| g129 acceptance → feedback injection | 10.258 cycles | 5.365 cycles |
| Feedback injection → g128 acceptance | 7.839 cycles | 7.135 cycles |
| Total to feedback acceptance | 27.556 cycles | 21.051 cycles |

The network segments include destination waiting; they are not pure router
flight times. The local g129 measurement includes operand alignment and output
backpressure, not just its three operators. Its minimum is six cycles with
pipeline stages versus three with bypass stages. See
`upstream-fifo-feedback-latency.json` for the ordered-stream matching method.

The program has eight independent scan contexts. Their carried values live on
the feedback path, so improving feed-forward II alone cannot eliminate waiting
for each context's return. Increasing `num_contexts` arbitrarily would change
the program's semantics; it is not a free performance setting.

Current-main ch606 shows only about 5.16% offered-with-credit blocking versus
60.54% in the frozen paired run; transport fell from about 10.65 to 5.75 cycles
while destination waiting rose. This is inconsistent with blaming the old
selected-VC admission bug on current main. Memory responses arrive in one
cycle in this mocked setup and reader reservation queues are usually full;
downstream consumption is limiting reader progress.

## Registered-depth-two control is invalid as a capacity ablation

Replacing later stages with ordinary `mkSizedFIFOF(2)` produced a real BSC
scheduling failure: `accept_deq` blocks `mu1_enqueue_outputs`, which BSC reports
can never fire. The conflict includes `deq` versus `notFull` in one direction
and `enq` versus `notEmpty` in the other. The isolated group times out and the
full run was stopped. This is **not** a failure of `mkPipelineFIFOF`, whose
probe passes. It means that this substitution cannot separate capacity from
fall-through latency; no quantitative capacity-only conclusion is justified.

## Validation qualifications

Completed runs check 15,104 tiles per reader plus End and a fully drained quiet
suffix. Raw bypass-model traces contain 40 out-of-grid records addressed to
(42,42), as did the frozen model. Raw stream comparison failures are retained;
explicitly restricting to the physical 10×12 grid gives matching ordered
metadata for all 228 valid streams (607,611 messages), after normalizing
allocation addresses. See `upstream-fifo-ablation-metadata.json` and
`upstream-fifo-valid-streams.json`. This normalization does not prove referent
identity or numerical correctness.

`upstream-results.json` collects completed-run measurements and validation
records. Experimental sources, binaries, instructions, and full traces remain
under `example/out/issue52-study/`; source/model provenance is recorded in
`upstream-build.json` and individual run manifests.
