# Owner pipeline checkpoint (step 6, unqualified)

Base: a7cf6b9c, the frozen step 5 implementation. This branch is experimental and must not be published as qualified.

The candidate issues up to four queued SRAM updates per owner burst, computes and writes on SRAM response, and forwards the complete tagged result for consecutive same-address requests. Completion FIFOs expose acknowledgements after the write edge. Each issuer still has only one outstanding operation; off-chip operations remain serialized and credit controlled. Ordinary memory traffic gets an admission opportunity between bursts.

Initial elaboration exceeded the existing metadata RegFile read-port limit. The current revision multiplexes owner reads, pipeline admission, and resident accumulator admission onto one metadata lookup, matching their mutually exclusive BRAM access. This is being rebuilt; correctness and performance are not yet established.

First test: PMUAccumContentionTest, 35 requesters targeting one address, withheld acknowledgements, final readback. Counters must demonstrate actual pipeline and forwarding activity. Its fixed acknowledgement delay is not a performance measurement. Follow with owner/remote/mixed regressions, parallel accumulation across storage tiers, and the full throughput/shuffle sweeps.

Step 5 qualification runs separately in /private/tmp/elasticy-pmu-parallel. Empty parallel input currently fails to forward End there. A narrow fix and regression are being built independently in /private/tmp/elasticy-pmu-empty; neither this candidate nor the frozen step 5 candidate includes that fix yet.

Build log: /private/tmp/pmu-step6-owner-pipeline-build.log.
