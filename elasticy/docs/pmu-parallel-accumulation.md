# Parallel accumulation across storage tiers

Parallel blocked-to-linear accumulation uses the same owner-qualified virtual
storage model as nonparallel accumulation. It can update resident SRAM, local
off-chip storage, neighboring SRAM, and neighboring pages evicted off-chip.
Moving a partial between storage tiers does not change its reduction boundaries.

## Traversal and completion

The accumulator follows virtual page links within a layout head and the existing
retile head table between heads. It rewinds to the captured virtual head between
contributions; it does not retain physical SRAM set IDs across contributions.
The layout head table remains bounded at 128 entries, with at most 32 heads per
group. Configuration checks reject layouts that exceed these bounds. Partial
length is not limited to the number of local SRAM sets.

Parallel execution preserves the existing hardware rank convention: fill and
intermediate-copy rewind use `accum_rank - 1`, while normal drain uses
`accum_rank`. The storage extension does not change these thresholds or compiler
rank export. Repeated output and repeated matrices retain their existing layout
and token behavior.

Owner-side parallel drain/forced-close operations retain stored blocked-layout
stop metadata while updating completion metadata. Result publication waits for
committed updates. A singleton contribution publishes after its head entries
are visible. A standalone End flushes a remaining partial without adding data;
an empty stream forwards End without waiting for a nonexistent tile retirement.

## Reproduced defects repaired

- Intermediate contributions did not rewind correctly in resident parallel
  accumulation; three/four contributions produced wrong values.
- Singleton and forced-End parallel completion could stall without output.
- An empty parallel stream could consume End without forwarding it.
- The head count could not represent the 128-entry sentinel.
- The validator incorrectly rejected otherwise supported layouts with more than
  two groups; it now checks the actual head-table bounds.

## Evidence and limits

The targeted suite checks values independently from storage locations, output
order, physical/logical stop metadata, End placement, page crossings, off-chip
credits, owner eviction, singleton and forced completion, repeated output, and
reused matrices. It includes 74 local and 79 neighbor cases. The separate
End-retirement sweep checks 33 close timings. The archived compiler-stream replay
and reciprocal peer tests complement these fixtures.

Results and source/binary provenance are under `test/results/parallel-virtual-accum`.
`final-targeted.json` records the integrated empty-stream fix. `final-shuffle.json`
records 57 shuffle cases identical to the published step4 baseline. `final-throughput.json` records all 120 throughput cases identical to step4,
including counts, boundaries and measured cycles. Step 5 qualification is
complete. Earlier sweep results explicitly predate the empty-stream correction
and remain labeled separately.

These checks establish the supported hardware convention and consistency across
storage tiers. They do not establish general equivalence with the current Rust
DF simulator or every compiler downtiling transformation. The archived replay
is a concrete historical stream, not a replacement for that broader comparison.
