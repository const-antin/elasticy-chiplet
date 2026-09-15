# Internal token-retirement regression evidence

The original production-FIFO test receives 128 tiles but emits 136: the final
8-tile chunk repeats. The instrumented trace accepts the same final reference
at cycles 865 and 868. At 865 the data-side end token blocks the combined RMU
forwarding rule, leaving its internal reference live after PMU acceptance.

The private patch retires the internal token in a separate rule. The same test
then emits exactly 128 tiles. One-pass and four-pass backpressure tests also
pass exact payload order/count and end-token checks (128 and 512 outputs).

- `debug.log.gz`: original failing instrumented test.
- `fixed.log.gz`: same test with the private patch.
- `backpressure1.log.gz`, `backpressure4.log.gz`: additional fixed cases.
- The three BSV files snapshot the tests used in these logs; the maintained
  regression is `test/PMUTokenRetirementTest.bsv`, whose three entry points pass.
  Superseded fixture copies are retained in `diagnostic-tests/`.
- `self-loop-retirement.patch`: difference from the root RMU at measurement time.
- `manifest.json`: uncompressed log hashes; gzip round trips were verified.

These tests used the GH18 PMU/RMU work plus the separate private metadata
termination fix, with DEBUG_PMU_L1 enabled. Metadata generation is not exercised
by these PMU tests. Full-fabric validation of the retirement patch is pending.
The pre-fix simulator binary was overwritten during the private rebuild, so its
hash is unavailable; these logs must not be represented as a retained binary.

Consolidated regression logs are retained as `mkPMUTokenRetirement*.log.gz`,
with uncompressed hashes in `consolidated-log-hashes.json`.
