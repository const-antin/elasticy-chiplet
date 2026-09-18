# Internal token-retirement regression evidence

The original production-FIFO test receives 128 tiles but emits 136: the final
8-tile chunk repeats. The instrumented trace accepts the same final reference
at cycles 865 and 868. At 865 the data-side end token blocks the combined RMU
forwarding rule, leaving its internal reference live after PMU acceptance.

The private patch retires the internal token in a separate rule. The same test
then emits exactly 128 tiles. One-pass and four-pass backpressure tests also
pass exact payload order/count and end-token checks (128 and 512 outputs).

- `self-loop-retirement.patch`: difference from the root RMU at measurement time.
  This is the only evidence retained here.

The instrumented traces behind the findings above (`debug.log.gz`,
`fixed.log.gz`, `backpressure1.log.gz`, `backpressure4.log.gz`), their BSV
fixture snapshots, and the `manifest.json` log hashes were never committed to
this repository. The maintained regression is `test/PMUTokenRetirementTest.bsv`,
whose three entry points pass; re-run it with the patch above to reproduce.

These tests used the GH18 PMU/RMU work plus the separate private metadata
termination fix, with DEBUG_PMU_L1 enabled. Metadata generation is not exercised
by these PMU tests. Full-fabric validation of the retirement patch is pending.
The pre-fix simulator binary was overwritten during the private rebuild, so its
hash is unavailable; these logs must not be represented as a retained binary.

The consolidated regression logs (`mkPMUTokenRetirement*.log.gz`) and their
`consolidated-log-hashes.json` were likewise not committed here.
