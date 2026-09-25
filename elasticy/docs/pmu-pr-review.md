# Review and resolution: PRs 70, 71 and 74

## Current resolution

- PR70: already implemented in dfe3ed805b1fe79a17b05bc5ab35bceab91bebf3;
  closed as incorporated.
- PR71: incorporated in 52c3f95b and published through 6c78eb01; closed.
  All 120 throughput and 57 shuffle cases preserve measured hardware behavior.
- PR74: its idle-request problem is fixed with queued-tile demand gating rather
  than the proposed one-credit bank. See [the measured results](pmu-demand-gating.md).
  The bank is not included. The separate arbitration starvation bug is fixed by
  independent read/write cursors in a5f216c0. Eviction write credits and owner
  neighbor-read admission credits are enforced by 02a4a6e6.

The historical findings below describe the earlier accumulation checkout, not
current main. Their unresolved items are addressed by the follow-up fixes above.
Detailed evidence is in [the follow-up record](pmu-credit-followups.md).

## Original review (before follow-up fixes)

Reviewed against origin/main 387899b1 and the frozen step 6 candidate (production
source unchanged since its qualification freeze). Steps 5 and 6 remain priority.
No code from these PRs was applied to the accumulation candidate. PR71 is tested
in separate baseline and patched review worktrees based on main c3a09e35.

## PR 70: already implemented; closed

The production correction is in dfe3ed805b1fe79a17b05bc5ab35bceab91bebf3:
HandshakeInput retires on forwarded End regardless of always_active, retaining
`state == Active || always_active` admission. This fixes a real reconfiguration
stall without reducing normal data admission. Main includes a different fixture,
HandshakePassthroughReconfigureTest, rather than the PR's test files verbatim.
That current fixture passed again on the step 6 checkout; log:
/private/tmp/pmu-pr70-current-handshake.log.

Closed at the user's request with the incorporation commit and scope explained:
https://github.com/const-antin/elasticy-integrated/pull/70#issuecomment-5822112608

## PR 71: absent; reproduced fix, focused performance preserved

Current ReconfigurableMemoryUnit still has separate pt_bypass_forward and
ordinary dequeue_and_pass rules. Dynamic FIFO selection makes the reported
cross-lane scheduling conflict credible. The patch combines them, reserving
only the selected bypass output; the ordinary forwarding arm excludes the
configured data input, preventing a second dequeue there. It also suppresses
external-token classification in self-draining passthrough, including an alias
with the data port.

Independent before/after testing on main c3a09e35 now confirms the starvation:
unmodified hardware transfers 0 ordinary-lane and 1024 cut-through tiles in the
1024-cycle window. With only this PR applied, both lanes transfer1024 in all
three scenarios (same-port, remapped output, token aliasing), with all2048 tiles
per lane ordered and End/reconfiguration checked. Source hashes confirm only
ReconfigurableMemoryUnit differs. Evidence: [two-lane comparison](../test/results/pr-review/pr71-two-lanes.json).

Fresh before/after single-lane comparisons all pass with identical measurements:
256 cycles for throughput, 343 for backpressure, and 261 for a single stall.
Order and boundary errors remain zero, and pre/post-stall rates are unchanged.
Evidence: [single-lane comparison](../test/results/pr-review/pr71-single-lanes.json).
The review runner compiles the three synthesized tops once per source version,
then links each separately; the redundant earlier rebuild was stopped deliberately.

The focused results establish a real problem and a working fix without observed
performance harm in these cases. They do not establish full memory-mode or fabric
performance. Keep broader performance qualification as a merge gate; no PR71
production changes are in the accumulation candidate.

## PR 74: valid remaining problem; unsuitable as written

Current snapshot_oc_credit_wanted suppresses idle preallocated-page requests
for accumulation, but its nonaccumulating path still requests whenever the next
local mapping is off-chip. Thus the general idle-wanter problem is not already
fixed. This is source-level confirmation; the PR's decoder starvation numbers
have not been independently reproduced here.

The single-credit bank explicitly regresses the PR's uncontended 500-tile burst
from 659 to 786 cycles (19.3% more cycles), so it fails the user's requirement
that a valid fix preserve performance. Its unconditional-credit regressions do
not exercise the refill round trip.

It also needs integration with current owner accumulation: accum_owner_write
consumes fresh write grants, while the proposed bank's spent pulse exists only
in phase7_store. A naive port can bank a grant already spent by owner execution.
Any replacement must account for every consumer and preserve the owner's write
want as well as ordinary stores. A bounded bank with outstanding-grant accounting
or a demand-driven request scheme needs measured validation with registered
arbitration, mixed owner/store traffic, and idle periods.

Separately, current sim/dam/runtime/src/fabric.rs OffChipPool::arbitrate scans
writes from state.rr but advances that pointer only on read grants. With no read
grants, write priority stays fixed. This is visible in current code and explicitly
left out of PR 74. Fixing idle requests alone does not guarantee fairness among
multiple continuously active writers. Treat arbitration fairness as a distinct
follow-up; no runtime changes are included in steps 5/6 by this review.

### Additional off-chip accounting limitation

Source inspection also finds a third off-chip data-write path:
`do_eviction_finish_step` writes `oc_bram.portA` without testing
`oc_wr_grant_w`; neither eviction admission nor credit-want generation reserves
those write credits. This is present on published main c3a09e35 as well as the
step6 candidate. Ordinary stores and owner RMW writes do check grants.

Thus credit-throttled tests establish correctness of the credit-controlled paths,
not a global bandwidth cap including eviction copies. This is a preexisting
bandwidth-accounting limitation, not evidence of incorrect accumulation values.
PR74 does not cover this path. Keep any change to eviction bandwidth accounting
separate, with a stated model contract and performance rebaselining; do not fold
it into the frozen accumulation qualification.
