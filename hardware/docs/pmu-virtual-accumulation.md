# Virtual accumulation: local off-chip milestone

Issues #73 and #54 describe an accumulator whose SRAM has been exhausted by
hosted neighbor pages or by its own unfinished partial. Waiting for local SRAM
can deadlock when the neighbor's consumer depends on the accumulator's output.

## Implementation scope

Nonparallel accumulation addresses its partial with an owner-qualified virtual
cursor and a captured virtual tail. It follows the existing payload chain,
rewinds at the configured sub-piece boundary, and resolves the mapping when
issuing an update. The local SRAM path retains its pipelined BRAM RMW and
same-address forwarding. Small reserved-stream reductions retain their existing
implementation.

Locally owned off-chip pages use a serialized latency/read/response/write
transaction. Both the read and write request memory credits and wait for grants.
No token exposes a partial before its final write commits. Publication has its
own state so a blocked token output does not retain the off-chip port. A forced
End updates the captured tail without adding another contribution.

Eviction cannot start while an accumulator RMW is pending. Explicit arbitration
serializes off-chip read and update admission, including requests arriving in
the same cycle; an ownership assertion checks this invariant. The existing
nonparallel fill residency policy is retained; this milestone does not add a
new active-workspace eviction policy. An off-chip result reader parks between
frames when its response queue approaches capacity, allowing later accumulator
updates to proceed while the consumer holds earlier results.

After publishing a result, a bounded grace period lets its reader reclaim
SRAM before a fresh page spills. The allocator promotes an already-prefetched
SRAM page over an unused off-chip spare. The grace lasts two resident-page times
plus eight pipeline cycles (24 cycles with the current geometry), including
any gap while the result token is in flight. It expires even when the consumer
never advances. An unused off-chip spare does not request write credits during
resident RMW or this grace period.

Nonparallel allocation falls back to local off-chip pages. It does not request
neighbor-owned storage yet. An unused remote lease inherited from a previous
context is returned before filling a partial; pages hosted for other PMUs are
preserved. Parallel accumulation retains its local addressing restriction.

The host reproduction also covers a release-on-End barrier whose last page is
remote and partially filled. The requester bounds that final burst using the
captured stream tail and terminates the response chain there. This prevents
replaying unused entries when the final store has no in-band stop token.

## Focused validation

From the repository root:

```sh
python3 elasticy/test/run_pmu_virtual_accum.py --suite host --output /tmp/accum-host
python3 elasticy/test/run_pmu_virtual_accum.py --suite wide --output /tmp/accum-wide
```

The host fixture derives from the isolated reproduction in issue #73. It checks
every accumulator output and every barrier replay value, physical/logical stop
tokens, and one End per output stream. Cases cover neighbor prefill on both
sides of the SRAM-capacity boundary, reconfiguration after lending, input gaps,
and throttled demand-driven memory credits.

The wide fixture adapts the nonparallel regression preserved in PR #42. It
checks 8-, 576-, and 1,152-tile partials with distinct payloads, normal/forced
termination, credit throttling, and output retention while a later group is
accumulated. Fill-only cases close before any subsequent contribution. The
fast repeated-capacity case checks sustained resident input throughput. A
held-token case requires a second oversized partial to finish ingesting before
any earlier result token is released. Overlap cases drain one off-chip result
while updating a second partial, with normal and throttled credits. The runner
records source and binary hashes and checks explicit verdicts, because Bluesim can return status zero after a hardware fatal.

These tests exercise simulator scalar arithmetic and address/metadata
correctness; they do not establish BF16 numerical accuracy.

Focused validation against main `dfe3ed80`:

- Host replay: all 14 cases pass, including `pre2048` and `pre3000`, with and
  without reconfiguration, plus throttled-credit cases. The original fixture
  stalls on main at the exhausted-SRAM boundary.
- Wide partials: all 25 cases pass, including pooled and fill-only forced End,
  repeated-capacity performance, held-token progress, and concurrent off-chip
  reads and updates.
  The 1,152-tile case stalls on main during the first fill (1,026 inputs
  accepted, no outputs); the candidate checks all 1,152 outputs and one End
  in 8,223 cycles.
- Existing small-accumulation suite: 94/94 pass on both revisions. Every input
  and output timing row matches exactly.
- Existing retention/capacity suite: all 69 general/hinted pairs pass on both
  revisions, with identical results.

Full DAM qualification passes all 120 throughput points and all 57 shuffle
cases. All shuffle results and 118 throughput points have identical timing to
main. The two 1,024-tile grouped-accumulation points finish 49 cycles earlier,
with input throughput increasing from 0.995111 to 0.996594 tiles/cycle. One
throughput case required an exact rerun after a Unix-socket collision before
simulation started; the rerun passes with timing identical to main.

[Checked-in evidence](../test/results/issue73/README.md) records the source/model
hashes, per-point timing comparison, focused cases, and startup retry. The
isolated issue #73 fixture has been replayed; the original full decode-layer
run has not.

## Remaining milestones

4. Owner-executed remote updates, including neighbor-owned off-chip pages,
   bounded completion capacity, and reciprocal-traffic progress.
5. Virtual traversal for parallel accumulation, retaining layout, repeat, and
   matrix-completion semantics.
6. Pipelined remote/off-chip execution with explicit dependencies and credits.

Each milestone requires resident performance comparisons and the full PMU
throughput and shuffle suites. Passing the issue #73 reproduction alone is not
evidence that these remaining milestones are complete.
