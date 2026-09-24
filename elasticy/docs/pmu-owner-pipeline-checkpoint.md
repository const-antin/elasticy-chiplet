# Historical owner-only pipeline checkpoint

This records a superseded intermediate candidate, not the current implementation
or qualification status. The final design includes the issuer window and the
slot-occupancy scheduling correction. See [the pipeline design](pmu-accumulation-pipeline.md)
and [current qualification](pmu-window-end-schedule.md). The owner-only runner
was deliberately stopped; its partial results are historical evidence only.

Base: a7cf6b9c, the frozen step 5 implementation. This branch is experimental and must not be published as qualified.

The candidate issues up to four queued SRAM updates per owner burst, computes and writes on SRAM response, and forwards the complete tagged result for consecutive same-address requests. Completion FIFOs expose acknowledgements after the write edge. Each issuer still has only one outstanding operation; off-chip operations remain serialized and credit controlled. Ordinary memory traffic gets an admission opportunity between bursts.

Initial elaboration exceeded the existing metadata RegFile read-port limit. The current revision multiplexes owner reads, pipeline admission, and resident accumulator admission onto one metadata lookup, matching their mutually exclusive BRAM access. This is being rebuilt; correctness and performance are not yet established.

First test: PMUAccumContentionTest, 35 requesters targeting one address, withheld acknowledgements, final readback. Counters must demonstrate actual pipeline and forwarding activity. Its fixed acknowledgement delay is not a performance measurement. Follow with owner/remote/mixed regressions, parallel accumulation across storage tiers, and the full throughput/shuffle sweeps.

Step 5 qualification runs separately in /private/tmp/elasticy-pmu-parallel. Empty parallel input currently fails to forward End there. A narrow fix and regression are being built independently in /private/tmp/elasticy-pmu-empty; neither this candidate nor the frozen step 5 candidate includes that fix yet.

Build log: /private/tmp/pmu-step6-owner-pipeline-build.log.

## First verified execution

Contention passes: 35 requests, 35 acknowledgements, correct readback, 26
pipelined admissions and 26 same-address forwards. Log is the build log above.
The read-port multiplexing revision compiled successfully. Prior focused suites
are running via /private/tmp/pmu-run-step6-focused.py (log pmu-step6-focused.log).
A separate continuously-acknowledged timing fixture is building against both
serial step5 and pipeline hardware; logs /private/tmp/pmu-step6-timing-{serial,pipeline}.log.

The bounded issuer window from the extension plan remains outstanding. This
owner-only milestone does not complete step6. Before raising issuer concurrency,
expand completion capacity consistently, match responses by outstanding address
(or explicit ID), retire/publicize in order, and serialize repeats of one address
and unknown-successor traversal. Test reordered/delayed responses and reciprocal
backpressure. Do not claim throughput improvement until measured.
