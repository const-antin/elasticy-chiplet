# Bounded accumulation pipelines

This extends the serial owner protocol described in [the step 4 design](pmu-remote-accumulation.md).
The local resident BRAM path remains direct. Two independent mechanisms improve
nonresident execution: a four-entry issuer window and bounded SRAM owner bursts.
Off-chip reads and writes remain serialized and require their normal credits.

## Issuer ordering

Each issuer tracks at most four outstanding updates by owner-qualified virtual
address. No two live entries may address the same location. An acknowledgement
must match a live entry and its owner; a duplicate completion is rejected.
Responses can arrive out of order, but entries retire in issue order. A final
update cannot publish a reference until every earlier update has retired.
Forced End waits for outstanding work before issuing its final update.

Admission advances early only at a known rewind or recorded parallel-layout
head boundary. It does not predict page links, frame successors, or physical
locations. If the successor is unknown, further admission waits for the owner's
response and ordered retirement. Consequently, this implementation does **not**
generally pipeline consecutive frames of one remote page. A transition back to
resident execution also waits for outstanding slow updates to retire.

The four slots are reusable after retirement. Context reconfiguration and End
completion remain gated by outstanding work. Virtual mappings are resolved at
owner admission, so an issuer never retains a physical SRAM address across
an eviction or contribution.

## Owner execution

An owner can read the next queued SRAM update while writing the current result,
for bursts of at most four updates. Consecutive same-address operations forward
the full tagged result to avoid dependence on BRAM read-during-write behavior.
Completion uses a non-bypass queue, becoming visible after the write edge.

The next queued request must have a valid local mapping and committed successor
metadata when its operation needs a successor. Otherwise the current burst ends
and normal admission handles the request. Off-chip execution retains its
latency, credit, read, write and completion stages.

A yield between foreign bursts admits ordinary local memory work. Local and
remote slow requests alternate when both are queued. Mapping and link metadata
lookups are multiplexed between mutually exclusive owner and resident stages,
retaining the existing metadata read-port limit.

## Bounded progress

Issuer waiting never prevents serving incoming owner requests. Owner request
and compact completion queues have four slots per PMU in the NoC domain; local
completion buffering has four slots. This covers the entire outstanding issuer
bound, including a network that temporarily refuses all acknowledgements.
An owner releases memory execution after committing and depositing a completion;
it does not hold memory while waiting for the network to accept that reply.

## Verification and performance scope

The corrected slot-occupancy candidate passes all33 End-retirement timings and
reproduces the pipeline measurements below. Both full performance sweeps pass:
all120 throughput cases and all57 shuffle cases match published step4/step5
performance, with no correctness differences. All279 prior regression cases
also pass with unchanged result rows. See [the correction checkpoint](pmu-window-end-schedule.md)
for exact source versions and qualification history. Corrected-source evidence uses
the `*-slots.json` files in `test/results/issuer-window`; earlier results remain
historical comparisons.

`release-source.json` records the final source hashes. After qualification, two
full-line comments were corrected to describe window-sized reply buffering and
burst yielding; every non-comment source line remains identical to the tested
version.

`PMUAccumContentionTest` exercises same-address owner forwarding with replies
withheld. `PMUAccumPipelineTimingTest` accepts replies continuously: the serial
owner took 213 cycles for 35 updates; the owner pipeline took 65, with correct
readback. This is an owner contention microbenchmark, not a claim about general
single-issuer remote throughput.

`PMUAccumWindowFullTest` reserves issuer SRAM through the public lease interface,
places four one-tile heads on a real peer, withholds all four completions, then
returns them backwards. Three/four contributions test slot reuse, and forced-End
variants test final retirement. All four variants pass. The broader reordered
spill, reciprocal traffic, prior regression and performance sweeps also pass;
final results are in [the qualification checkpoint](pmu-window-end-schedule.md).

The identical `PMUAccumWindowTimingTest` fixture measures the interval from first
remote update to last returned completion with continuously accepted replies.
Three contributions take 93 cycles on serial step 5 and 27 on step 6; four take
141 and 44. Forced-End variants take 105 versus 41 and 153 versus 58. All eight
runs check four output values, boundaries and End. This measures overlap across
four known one-tile B2L heads, not arbitrary consecutive-frame pipelining.
Serial comparison: `test/results/issuer-window/timing.json`. Corrected-source
rerun: `test/results/issuer-window/timing-slots.json`.

## Further performance opportunities

The correctness work for issue54 is complete. Neighbor and off-chip performance
have not been exhaustively optimized. The four-entry issuer window and four-update
owner burst are conservative bounds, not demonstrated optima. Possible follow-ups
include tuning those bounds independently, discovering successors early enough to
stream consecutive frames within a set, and overlapping independent off-chip
reads/RMW operations. Their benefit has not been established on real decode
workloads. Profile stalls and memory utilization before choosing an extension;
retain committed-update ordering, bounded reply capacity, fairness and the resident
fast path. These opportunities do not reopen issue54 or imply a correctness gap.

## Reproducing focused checks

From `elasticy/`, run:

```sh
python3 test/run_pmu_accum_pipeline.py --output /tmp/pmu-pipeline
python3 test/run_pmu_end_retirement.py --build-root /tmp/pmu-end-retirement
python3 test/run_pmu_parallel_accum.py --suite storage --output /tmp/pmu-storage
python3 test/run_pmu_parallel_accum.py --suite neighbor --output /tmp/pmu-neighbor
python3 test/run_pmu_parallel_accum.py --suite reorder --output /tmp/pmu-reordered
```

The pipeline runner checks four reverse-completion cases, four issuer timing
cases, owner contention and owner timing. It rejects failure text even when the
simulator exits zero, requires actual owner pipelining/forwarding, and records
source and binary hashes. The default builds each fixture. `--no-build` reuses
existing binaries and labels their build provenance as unverified by that run;
it is useful for rerunning a separately qualified build.

## Issue 54 acceptance map

All evidence below is under `test/results/issuer-window`. The production source
hashes distinguish the corrected implementation from earlier pipeline candidates.

| Requirement | Implementation and evidence |
| --- | --- |
| Partials larger than resident SRAM; all four storage tiers | Owner-qualified virtual traversal, with physical mapping resolved only at owner admission. `storage-slots.json` and `neighbor-slots.json` cover crossings, spill, and owner-evicted off-chip updates. |
| Eviction, reclamation, metadata and reuse | Owner execution excludes conflicting memory admission; the accumulator retains virtual heads. Targeted suites cover reused matrices, metadata, throttled credits and owner off-chip access; the prior remote suite adds eviction overlap and delayed links. |
| Publication and End after committed updates | Non-bypass completion queues, ordered retirement and final-update barriers. `end-slots.json`, `full-window-slots.json`, `reordered-slots.json` and `extras-slots.json`. |
| Backpressure and reciprocal progress | Serving owner requests is independent of issuer waiting; reply capacity covers all issuer slots. `extras-slots.json` includes reciprocal held replies and credit throttling; prior reciprocal regression also passes. |
| Required parallel modes and boundaries | B2L accumulation, 1/2/3/4 contributions, subblocks, repeated output, reused matrices, forced/empty End and 128-head boundary cases in the targeted and extra suites. Historical stop-rank interpretation is preserved. |
| Bounded pipelined execution | Four independent issuer slots, known-successor admission, bounded owner SRAM bursts and full-tag forwarding. `full-window-slots.json`, `timing-slots.json` and `micro-slots.json` demonstrate actual overlap and correct outputs. |
| Preserve ordinary performance | `throughput-slots.json`: all120 unchanged. `shuffle-slots.json`: all57 unchanged. Remote improvements are reported separately in the focused timing fixtures. |

The full prior regression runner passes all279 cases (`focused-slots.json`),
including eviction-overlap, delayed-link and resident/neighbor coexistence checks.
Four-bit scalar simulations validate addressing, ordering and metadata;
these results do not constitute a new BF16 arithmetic qualification. General
current-compiler/downtiling equivalence is outside the archived stream replay's
scope, as documented in [the parallel semantics](pmu-parallel-accumulation.md).
