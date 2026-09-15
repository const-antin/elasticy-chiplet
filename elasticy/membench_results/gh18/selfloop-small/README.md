# Small-fabric evidence with metadata and internal-token fixes

All 104 points passed exact mode-specific payload/count checks. An independent
scan found zero runtime errors and exactly one printer end in every simulation.
This is small-fabric evidence; it does not establish full-layer correctness.

`measured-hardware.patch` captures the complete measured hardware delta against
base commit 623dde1d. `provenance.json` records full source and simulator hashes.
The exact harness and small fixture are included. `small/` retains programs,
instructions, JSON/CSV results, and losslessly compressed encode/simulation logs.
`manifest.json` gives uncompressed hashes, checked after gzip round trips.

`comparison.json` compares the earlier clean small sweep against this variant.
Baseline and both accumulation modes have unchanged timing. Repeat and retile
reads are slower; retain these deltas when reporting performance. All L2B read
windows grew by one cycle; all B2L windows grew by 15 cycles. A correctness pass
does not imply throughput above 0.9. The first-to-last metric is unchanged.
