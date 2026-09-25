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
  The host regression suite and four full-window pipeline cases have passed.
  The broader host/remote regression runner and remaining pipeline cases are
  supplementary checks still running at publication; a complete combined DAM
  throughput/shuffle sweep has not been run. The full sweeps above qualify the
  forwarding change, not the subsequently added credit corrections.

Committed evidence is in `test/results/pmu-credit-followups/`: arbitration,
credit-negative-controls, owner-credit, single-lanes, forwarding-throughput and
forwarding-shuffle. Each records test results and source/log provenance.
Owner accumulation RMW already checks read/write grants; these fixes leave that
path unchanged. A dedicated delayed-owner-write RMW extension is not part of
this release's new credit fixture.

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
