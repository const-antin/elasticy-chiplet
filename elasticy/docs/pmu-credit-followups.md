# PMU forwarding and off-chip credit follow-ups

These follow-ups do not reopen the completed accumulation issue54. Unexplored
neighbor/off-chip throughput opportunities are recorded in
[the accumulation design](pmu-accumulation-pipeline.md#further-performance-opportunities).

## Qualification in progress

- Independent forwarding: PR71's scheduling correction is applied in 52c3f95b.
  Its three sustained-lane scenarios pass on current main. Full shuffle57 passes
  with every result field unchanged; throughput120 is still running. Artifacts:
  `/private/tmp/pmu-forwarding-{throughput,shuffle}`.
  The forwarding source remains frozen in `/private/tmp/elasticy-pmu-forwarding`.
- Write arbitration: a5f216c0 separates the DAM pool's read and write cursors.
  New write-only/sparse-refill and mixed-direction tests reproduce starvation
  on the old cursor and pass after the fix. The full Rust suite passes when run
  with its required Unix-socket access. Evidence: `test/results/pmu-credit-followups/arbitration.json`.
- Eviction credit accounting: the negative control completes eviction without
  write credits. The correction holds the SRAM response/mapping until a write
  grant and advertises the pending copy. Initial stalling and data checks pass;
  the final four-case fixture is still being qualified.
- Neighbor off-chip reads: the user authorized this additional correction after
  the fixture exposed readback without owner read credits. A corrected fixture
  reproduces that bypass; its earlier timeout was a testbench scheduling cycle
  fixed by separating the watchdog from the cycle-counter rule. The production
  correction gates owner admission on a read credit and advertises queued remote
  reads. A parked burst retains its paid admission. Final qualification is pending.

The credit worktree is `/private/tmp/elasticy-pmu-credits`. It is separate from
the frozen forwarding sweeps. Do not publish the combined change until eviction
correctness and final integration/performance checks pass.

## Idle nonaccumulating write requests (item2 / PR74)

The existing predicate can advertise an off-chip spare without an input tile.
Avoiding those requests is desirable, but request-to-grant latency must be part
of the design. Simply stopping requests when a single banked credit is present
can introduce a refill bubble for each subsequent write; PR74 reports such a
regression. A grant bank also must account for every consumer, including owner
RMW and eviction, and for grants still in flight after demand drops.

First evaluate demand gating with continuous bursts, intermittent arrivals,
blocked input/output, idle preallocation and competing PMUs under registered
arbitration. Measure both first-tile latency and sustained throughput. Only add
banking if those measurements justify it, with explicit capacity and in-flight
grant accounting. No PR74 credit bank is included in these fixes.

## Accounting contract

Ordinary reads consume a credit per admitted burst, matching local PMU reads.
Owner RMW consumes its own read/write credits; ordinary stores and eviction
copies consume one write credit per tile. Metadata copied with the tile belongs
to that transaction. The requester does not pay for another PMU's off-chip work.
Correctly enforcing previously bypassed credits can increase measured latency
under a binding bandwidth limit; report that separately from regressions in
resident or uncontended execution.
