# Secondary review: PRs 70, 71 and 74

Reviewed against origin/main 387899b1 and the frozen step 6 candidate (production
source unchanged since its qualification freeze). Steps 5 and 6 remain priority.
No code from these PRs was applied during this review.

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

## PR 71: absent; promising, qualification incomplete

Current ReconfigurableMemoryUnit still has separate pt_bypass_forward and
ordinary dequeue_and_pass rules. Dynamic FIFO selection makes the reported
cross-lane scheduling conflict credible. The patch combines them, reserving
only the selected bypass output; the ordinary forwarding arm excludes the
configured data input, preventing a second dequeue there. It also suppresses
external-token classification in self-draining passthrough, including an alias
with the data port.

The PR reports a before/after two-lane reproduction and preserved single-lane
throughput/backpressure timings. Those are author-reported measurements, not
new review runs. Its three scenarios check same-port, remapped output and token
aliasing, ordered payloads, End and reconfiguration. They do not establish full
memory-mode or fabric performance. The change appears reasonable on inspection;
a final correctness/performance endorsement needs an isolated current-base
build, the reported reproducer, existing passthrough regressions and broader
performance comparison. Do not merge on the strength of this preliminary review.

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
