# Remote PMU chain termination on the verified FlashDecode baseline

This repair starts at RTL `43f27fce06249ddd74b1f8024d06dc5a4912e80d`, the
RTL pin in integrated baseline `56f4a664476c861f854d37acf8d35bf2e4f94283`.
The compiler remains `4986d7d71f24643818e61a2ff551d93ce7bb038f`.
No monorepo migration or accumulator change is included.

## Failure and repair

Independent remote stores can overwrite the shared deferred `NEXT_NONE` slot
while predecessor-link updates drain. A terminal then retains a stale successor:
the payload is correct, but replay continues beyond the end of that chain.
The adapted two-chain regression fails on the verified baseline at output 1:
`data=11 has_next=1`.

`phase5_noc_receive_store` now publishes a terminal's `NEXT_NONE` in the same
rule as its payload. It uses this branch's `writeNextKind` helper, preserving
its split head/body metadata banks. Predecessor updates still use the existing
queue; local stores, accumulation, internal feedback ports, and passthrough
semantics are unchanged.

This is the remote-chain portion of
[PR #34](https://github.com/const-antin/elasticy/pull/34), adapted to our baseline,
and addresses the storage-link mechanism implicated in
[issue #33](https://github.com/const-antin/elasticy/issues/33).
It does not incorporate #34's accumulator residency policy or #31's virtual
accumulator. It is also distinct from the baseline's late stream-End fix.

## Focused checks

Use the existing toolchain and `bsc` on PATH; no DSE/native-model infrastructure
or one-bit scalar override is required:

```sh
make lightning TOPFILE=test/SMU/PMURemoteChainTerminationTest.bsv TOPMODULE=mkPMURemoteChainTerminationTest
make lightning TOPFILE=test/SMU/PMURemoteChainTerminationTest.bsv TOPMODULE=mkPMURemoteChainReuseTest
make lightning TOPFILE=test/PMUReadIssueIntervalTest.bsv TOPMODULE=mkPMUReadIssueIntervalTest
make lightning TOPFILE=test/PMUShortChunkTest.bsv TOPMODULE=mkPMUInternalLoopSharedDataPortTest
```

Require the explicit PASS/PASSED marker and absence of failure/timeout/error
messages. Bluesim `$fatal` can return shell status zero, so exit code alone is
not sufficient.

The chain test checks two interleaved two-tile chains, payloads, stored stop
metadata, and absence of a successor at each terminal. The reuse variant drains
under backpressure, then rewrites both pages as singleton chains to exercise
stale head-link replacement as well as body-link termination.

The original two-chain fixture failed before the repair and passed afterward.
Its eight compiler-disabled out-of-bounds store variants were present before
and after the change, with no additions. The local read interval check passes
512 reads, all 511 intervals at one cycle. The shared-port check passes 512
outputs plus End, four repeats and backpressure, with zero mismatches.

Both final regression variants pass: four outputs for the interleaved chains,
and six outputs for the page-reuse/backpressure variant.

The rebuilt full simulator completes the original saved B16/S1 chunk-1 and
chunk-2 programs at cycles 53396 and 44705 respectively, exactly matching the
verified baseline. Instructions and immutable inputs are unchanged, isolating
the RTL change from compiler or placement changes. The same binary reproduces
the full N128/storage-limit-2 benchmark exactly: 4096 correct payloads, store
throughput 0.999268114 and read throughput 1.000000, with identical first/last
cycles. Simulator SHA-256:
`9f7a621925ba2f55ea49ba78451d5ec05a3ae7685f0964ee55e3c8b1ef1acdfc`.

The integrated fix branch records source, input, simulator, measurement and
log provenance in `docs/validation/flash-decode-integration/remote-chain-fix.json`.
These remain timing/control checks, not numerical BF16 validation. The original
external issue package has not been run; local baseline throughput measurements
do not establish a universal remote-store bandwidth guarantee.
