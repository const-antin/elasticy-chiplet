# Parallel accumulation extension

This is the original extension plan. Step5 is now qualified and published on
main at c3a09e35; see pmu-parallel-accumulation.md for its final behavior and
evidence. Step6, including its final scheduling correction, is fully qualified;
see pmu-accumulation-pipeline.md and pmu-window-end-schedule.md for final evidence.

## Invariants

- Resolve owner-qualified virtual addresses at memory admission. Never retain
  physical SRAM IDs between contributions, evictions, or contexts.
- Follow links inside a layout head; use the existing retile head table between
  heads. The output-layout limit remains explicit; partial length is not capped
  by the number of local SRAM sets.
- Preserve existing parallel stop-rank interpretation during this storage change.
  Local DF tests with numerically identical ranks are not a downtiling oracle.
- Owner execution retains blocked stop metadata for parallel drains, while
  committing final t_st/End metadata. Publication waits for committed updates.
- Resident requests retain the direct BRAM pipeline. Slow requests initially
  remain one outstanding operation per issuer and share step4 owner arbitration.

## Testable milestones

1. Rewind independently: existing convention, 2/3/4 contributions. Passed.
2. Virtual traversal resident: same cases and heads crossing page boundaries.
3. Local off-chip: partial exceeding SRAM; 2/3/4 contributions; throttled credits.
4. Required parallel modes: per-block versus whole-matrix reduction, singleton,
   forced End, repeated output and repeated matrices, metadata and head bounds.
5. Neighbor and neighbor-off-chip: same value/order checks; owner eviction,
   delayed links, reciprocal traffic and output backpressure.
6. Qualification: full prior correctness and performance suites, plus compiled
   stream replay where a valid arithmetic/metadata oracle is available.

## Pipelining (step6)

Start with a bounded issuer window, explicitly tracking addresses and outstanding
completions. Permit independent updates to overlap; serialize same-address
updates and publication/reclamation. Do not speculate across unknown successors.
The existing owner protocol currently permits only one operation per issuer;
completion-buffer sizing and response matching must change together with the
window. Verify delayed/out-of-order completions and reciprocal backpressure
before raising concurrency. Then overlap owner memory work where dependencies
permit it, measuring remote throughput separately from resident throughput.

No unnecessary cross-product: compiler-used accumulation+B2L is required.
Accumulation+shuffle, passthrough, and release-on-End are not this extension's
mode combinations. Repeat can coexist and needs coverage. L2B accumulation is
not supported by the reference model and is not assumed necessary.
