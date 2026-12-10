# PMU forwarding and off-chip credit follow-ups

These follow-ups do not reopen the completed accumulation issue54. Unexplored
neighbor/off-chip throughput opportunities are recorded in
[the accumulation design](pmu-accumulation-pipeline.md#further-performance-opportunities).

## Release qualification

- Independent forwarding: PR71's scheduling correction is applied in 52c3f95b.
  Its three sustained-lane scenarios pass on current main. All 57 shuffle cases
  retain every result field; all 120 throughput cases retain hardware timing,
  throughput and correctness measurements (host simulation time is excluded).
- Write arbitration: a5f216c0 separates the DAM pool's read and write cursors.
  Write-only/sparse-refill and mixed-direction negative controls reproduce
  starvation on the old cursor; the full Rust suite passes after the fix.
- Eviction and neighbor read credits: all four focused cases pass with sparse,
  continuous, registered and continuous registered grants. They withhold owner
  credits, verify stalled operation, then check payloads, metadata and actual
  off-chip transactions after release. Both original bypasses have failing
  negative controls. Ordinary parked read bursts retain their paid admission.
- Combined source: all three single-lane checks retain 256/343/261 cycles.
  The supplementary regressions that were running at publication have finished:
  all 279 focused cases and all 10 pipeline cases pass on the 6c78eb01 production
  source. Evidence: `completed-credit-regressions.json`. These runs precede
  demand gating; a complete combined DAM throughput/shuffle sweep has not been run. The full sweeps above qualify the
  forwarding change, not the subsequently added credit corrections.

Committed evidence is in `test/results/pmu-credit-followups/`: arbitration,
credit-negative-controls, owner-credit, single-lanes, forwarding-throughput and
forwarding-shuffle. Each records test results and source/log provenance.
Owner accumulation RMW already checks read/write grants; these fixes leave that
path unchanged. A dedicated delayed-owner-write RMW extension is not part of
this release's new credit fixture.

## Idle nonaccumulating write requests (item2 / PR74)

Ordinary stores now request credits only for a queued tile with a local off-chip
mapping. Owner RMW and eviction retain independent demand. There is no grant
bank. The registered-arbiter regression shows zero idle requests/grants and
correct data at grant intervals 1/4/16; all 500 writes in its second burst retain
exactly the baseline spacing, with a one-time 3/4/16-cycle startup shift.

See [demand-gating measurements and qualification](pmu-demand-gating.md) for
before/after results and limits. The depth-one bank proposed in PR74 is superseded
by this implementation; it is not included. Independent read/write arbitration
cursors address the separate starvation mechanism.

## Accounting contract

Ordinary reads consume a credit per admitted burst, matching local PMU reads.
Owner RMW consumes its own read/write credits; ordinary stores and eviction
copies consume one write credit per tile. Metadata copied with the tile belongs
to that transaction. The requester does not pay for another PMU's off-chip work.
Correctly enforcing previously bypassed credits can increase measured latency
under a binding bandwidth limit; report that separately from regressions in
resident or uncontended execution.
