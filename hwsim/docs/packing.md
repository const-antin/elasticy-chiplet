# Packing and phase contracts

The production packer is `passes/packing_annealer.rs`. It changes operator
grouping and hardware templates, never graph operators or channels. Graph
rewrites, including buffering before stream expansion, remain separate passes.

Search starts from legal singleton groups and proposes merges, splits, node
transfers, exchanges, and template changes. Every candidate preserves context
and chiplet ownership and uses codegen's stage/port allocator for legality.
Groups are convex with respect to same-iteration dependencies: a path cannot
leave a group and re-enter it at another operator. Explicit Select feedback
crosses an iteration boundary and is excluded from this check, so adjacent
operators in a scan body can still share a tile. Ordinary internal edges run forward through the physical
pipeline. Existing self-feedback and codegen-folded PMU credit loops are
retained. Cross-context co-location identities also constrain grouping and
template selection. All hardware templates are considered, including templates whose
primary slot is unused; metadata and arithmetic can use spare resources without
spill or refold flags.

The best result is selected lexicographically:

1. Resource overflow (per phase/context and chiplet owner).
2. Group count.
3. Connections using the interconnect, including internal backedges.
4. Unused template slots, to break otherwise equal scores.

Annealing may temporarily worsen the score to escape a local minimum. The best
incumbent is retained across four fixed cooling epochs. Proposal order and
tie-breaking use graph vector indices, not randomized hash iteration or global
node/channel allocation counters. Final packing is checked with whole-graph
port assignment.

## Reproducibility

Defaults require no environment settings:

| Search | Seed | Proposal budget |
| --- | --- | --- |
| Packing | 42 | 20,000 |
| Placement, per phase | 42 | 50,000 |

`HWSIM_PACK_SEED` / `HWSIM_PACK_ITERS` and `HWSIM_PLACER_SEED` /
`HWSIM_ANNEAL_ITERS` override these values. Rejected/infeasible proposals count
toward the budget. Placement temperature calibration has a separate, fixed
number of probes. No elapsed-time check changes a search trajectory.

Positive `HWSIM_ANNEAL_SECS` values no longer control placement. Zero retains
the legacy initialization-only behavior. Diagnostics can contain timing data;
the reproducibility contract is for executable/configuration artifacts on the
same build, input and configuration, not identical diagnostic logs or different
compiler/platform versions.

To check separate processes:

```sh
python3 scripts/check_packing_reproducibility.py \
  --pb /path/to/program.pb --out-dir /tmp/packing-repro
```

Set the usual fabric configuration for the workload, such as
`HWSIM_CHIPLET_GRID_X=4 HWSIM_CHIPLET_GRID_Y=4 HWSIM_CHIPLET_GRID_N=1`.

## Phases

`ProgramGraph.phases`, when present, defines exact membership and order. The
current protobuf represents one context (`group_id`) per declared phase. Python
programs expose `PHASE_NAMES: dict[int, str]` in execution order; the serializer
preserves that order. Operators must have matching `group_id` annotations.
Packing never merges operators from different contexts, including when those
contexts belong to one phase in a Rust caller's phase specification.

Without declarations, contexts are contracted along cyclic dependencies and
greedily combined while capacity permits. This aims for fewer phases, but does
not prove a global minimum or split a single context into smaller contexts.

Boundary buffers and tile lifetime reservations still count against capacity.
Upstream buffer relocation checks the extra round-trip ports before cutting an
internal packed edge (including earlier planned cuts). Unsafe cuts are skipped;
the original boundary remains available. Final codegen orders configurations by
execution phase rather than numeric context ID.

If search/planning cannot find a fit, compilation fails without modifying
declared phases. This is a bounded-search failure, not proof that no packing
exists. Codegen errors propagate as compilation failures.

## Flash decode

The frontend annotates chunk-final merging and mask metadata as part of the
attention context. Chunk count is a workload parameter; it does not require a
different compiler policy. The production packer no longer has `HWSIM_SPILL_*`,
`HWSIM_META_EVICT_*`, `HWSIM_META_REFOLD`, or backedge-merge tuning switches.
Phase/group-ID override switches have been replaced by program annotations.
Historical diagnostic scripts may still mention retired overrides; the main
decode sweep drivers no longer inject them.

## Validation and performance limits

The scale-1, batch-16 flash-decode runs below use the same frozen hardware
model, 4x4 chiplet grid, one credit and default search budgets. No spill,
refold, phase-pinning or merge-phase overrides are used. Existing C=1/2/4
baseline input hex files match the newly generated workload inputs.

| Chunks | Existing baseline cycles | New packing/placement cycles |
| --- | ---: | ---: |
| 1 | 92,985 | 134,729 |
| 2 | 71,709 | 73,323 |
| 4 | 39,461 | 41,914 |
| 8 | Not measured | 33,603 |
| 16 | Not measured | 48,016 |

C=1 still has a performance regression: hardware traces show a typical
feedback interval of 53 cycles versus 36 in the baseline. Holding packing
identical and increasing only the fixed placement budget from 50,000 to
200,000 proposals reduces the interval to 43 cycles and execution to 110,002
cycles. This is an experiment, not a workload-specific default. The placement
objective minimizes congestion and wirelength; it does not explicitly minimize
recurrence latency. Increasing only packing to 100,000 proposals reduces C=1
from 147 to 129 groups, but takes 153,484 cycles: fewer groups do not guarantee
a faster recurrence. Defaults remain unchanged. C=16 also executes 11% more
padded KV tiles than C=8.

Hardware runs validate completion and stop-token behavior using mocked tensor
payloads, not numerical arithmetic. Separate flash-decode numerical tests cover
the arithmetic. Small GEMM hardware validation completes in 1,331 cycles;
explicit-phase GEMM compilation preserves its two declared phases. Separate
process checks compare generated BSV and channel maps, excluding timing and
visualization diagnostics.

## Batch-32 acceptance sweep

The default-policy DAM sweep covered scales 1/2/4, each with naive and
C=1/2/4/8/16. All 15 chunked cases and naive scales 2/4 completed without
placement retries or chunk-specific flags. Naive scale 1 exposed a separate
PMU reference-order bug: a fresh reference could overtake occupied lookahead.
The two-guard fix completes the identical program in 47,762 execution cycles.
Its sparse-arrival regression checks 768 outputs; the fast-arrival control
retains the same final-output timestamp as the original hardware.

The follow-up PMU throughput sweep uses the fixed GRID_N=1 DAM model, a 1x1
runtime fabric, and adjacent IO (1,3) / PMU (2,3). It was stopped by request
after 103 cases passed count and payload checks. L2B retile sizes 512 and
1024 exhausted storage; three remaining B2L cases were not validated. The
old plotted matrix excluded those large retile sizes. Completed measurements
broadly follow the historical curves, with baseline size 1024 throughput
12–17% lower. Historical curves used a larger monolithic fabric, so these
figures do not isolate the effect of the guard fix.
