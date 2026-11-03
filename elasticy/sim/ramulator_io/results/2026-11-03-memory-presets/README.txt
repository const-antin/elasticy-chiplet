Fixed-width baseline: 11 technologies x 5 reader counts
======================================================
All 55 real Bluesim runs transfer 256 MiB; all passed exact byte/count/order
checks. All 11 refresh audits, native partial-transaction tests, isolation tests,
real-payload IO tests, and full IO qualification gates passed.

TABLE.txt gives attainment, bandwidth and cycles. measurements/results.json
contains all machine-readable results and configuration details. The interface
has 32 burst ports and two tile admission/retirement ports at 1 GHz. HBM4 is
frontend limited; this archive predates the automatically sized frontend.

Timing binaries and their exact source/library hashes are in measurements/build.json;
timing-source is its exact source snapshot. qualified-source records the later
qualification harness, including the technology-aware IO test and library-bound
gate. The actual read-fabric and bridge hardware/timing sources are unchanged
between those snapshots. Each qualification folder contains its gate and logs.
Address CSVs are gzip compressed; audit hashes refer to the decompressed bytes.

Reproduction commands and preset geometry are in PRESETS.txt. Build Ramulator
using the included build helper: it applies the maintenance-channel correction.
upstream.patch records the exact local upstream edits used for these results.
No full-layer run or synthesized area result is claimed.
