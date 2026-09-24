# Parallel accumulation: prerequisite for milestone 5

Historical investigation, retained for provenance. Its paused-work statements
are superseded by [the implemented extension](pmu-parallel-accumulation.md) and
`pmu-parallel-progress.md`. Numeric threshold differences alone were not accepted
as proof of a hardware bug; existing hardware thresholds were preserved.

Milestone 5 is paused before changing production parallel addressing. The
current BSV parallel accumulator and the reference simulator disagree on the
reduction boundaries. Extending storage without resolving that disagreement
would extend an inconsistent semantic contract.

## Threshold mismatch

For ordinary configured ranks greater than one:

| Behavior | Reference `BufferNode::accum_ingest` | Current BSV parallel path |
| --- | --- | --- |
| Drain | `st >= ar - 1` | `st >= ar` |
| Sub-piece boundary | `st >= ar - 2` | Fill finishes at `st >= ar - 1` |
| Intermediate-copy rewind | Resets the position at every sub-piece boundary | Missing from the physical-set traversal |

The nonparallel BSV path uses `npDrain`/`npSub`, matching the reference thresholds.
`codegen_config.rs` forwards the IR accumulation rank unchanged, so the parallel
difference is not compensated at export. Historical B2L tests use the older
parallel convention: `ar = 5`, intermediate matrix close `st = 4`, final close
`st = 5`. Passing those tests alone does not establish reference equivalence.

Relevant source locations are `hwsim/src/hwsim/hwsim-df/buffer.rs` (`accum_ingest`
and `force_drain_accum_on_close`), `hwsim/src/hwsim/passes/codegen_config.rs`
(accumulation-rank export), and `src/SMU/BSV_PMU.bsv` (parallel fill and RMW).
The reference model also explicitly disallows accumulation with forward
GatherThenPmu/linear-to-blocked retile. That unsupported combination should not
acquire invented semantics as part of a storage migration.

## Reproduced resident bug

A scratch adaptation of the first historical B2L test uses the current
standalone-End protocol and scalar arithmetic. Its 4x4 matrix has distinct
position values, 2x2 blocks, and two, three, or four reduced copies.

- Two copies pass on published step 3 and the step-4 candidate.
- Three copies produce 15 wrong values on both revisions.
- Four copies produce 14 wrong values on both revisions.
- An isolated scratch correction that rewinds at the older hardware convention's
  intermediate-copy boundary makes all three cases pass. It is not included in
  the step-4 candidate and does not resolve the threshold mismatch above.

Artifacts are `/private/tmp/pmu-parallel-step3-copies{3,4}.log`,
`/private/tmp/pmu-parallel-copies{3,4}.log`, and
`/private/tmp/pmu-parallel-rewind-copies{3,4}.log`. The scratch fixture and narrow
experiment are under `/private/tmp/elasticy-pmu-stage5`; the published-baseline
copy is under `/private/tmp/pmu-step3-neighbor-baseline`.

Before implementing the virtual allocation-order chain, establish reference
agreement for reduction boundaries, partial/forced End, whole-matrix versus
sub-block reduction, metadata, repeat, and outer dimensions. Keep that semantic
reconciliation separate from the storage-addressing change and from milestone
6's pipelining.

There is also a source-level metadata difference to resolve: on forced End,
`BufferNode` decrements the stored tail's `t_st`, while the BSV forced drain uses
`rg_last_store_t_st` from the most recent incoming contribution. The new remote
metadata tests deliberately check equivalence with the resident BSV path; they
do not prove equivalence to the reference when those two values differ. This
needs a focused reference-model comparison before claiming general semantic
correctness for issue #54.
