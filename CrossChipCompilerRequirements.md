# Cross-Chip Credit-less Streaming - Compiler Requirements

Requirements the (external) compiler must implement to support **credit-less cross-chip
streaming** on the multi-chip fabric. This is the companion to the hardware plan
(passthrough bufferize + egress/ingress edge nodes). Hardware provides the primitives;
the compiler is responsible for detecting cross-chip edges, inserting nodes, rewiring
targets, and respecting the per-edge resource budget.

Status: draft checklist. Items marked **(non-obvious)** are easy to forget.

---

## 0. Context / model the compiler must encode

- Chiplet grid is `CHIPS_X x CHIPS_Y`; each chip is a `HETERO_IC_WIDTH x HETERO_IC_HEIGHT`
  fabric offset into one absolute coordinate space. Chip index of a unit =
  `(abs_y / chip_h) * CHIPS_X + (abs_x / chip_w)`.
- Each chip edge (N/S/E/W) has a small **fixed pool** of dedicated I/O ports:
  - an **egress** port (always-online, no per-stream config) that drives the dedicated
    cross-chip link to the neighbor,
  - an **ingress bufferize** (a scheduler-configurable passthrough PMU) that receives from
    the link and forwards into the local fabric.
- The cross-chip link is **credit-less**: it carries only data, no credits, no handshake/
  control packets. Everything else (config load, scheduling, handshake) stays on-chip.
- Default pool size = **1 egress + 1 ingress per edge** (4 each per chip). Pool size may be
  a parameter `K`; treat it as a compile-time constant the compiler reads from the fabric
  model.

The compiler needs a **fabric topology model**: for every chip and edge, the physical
location + logical port ID of each egress and ingress-bufferize tile, and which neighbor
chip each edge connects to. (Mirrors the coordinate functions in
`src/System/ModernHeteroSystemImports.bsv` and the checks in `res/validate_program.py`.)

### Concrete HW realization (current)

The **ingress bufferize is not a new module type** - it is realized by an ordinary
edge-placed **PMU tile drawn from the existing per-chip PMU pool**, configured as:

- `pmu1 = Tag_Bufferize BufferizeConfig{ passthrough = True, ... }`,
- meta stages (`mu1..mu3`) and compute (`cu1`) left **Invalid** -> they pass data straight
  through to the group output (see `ReconfigurableMetaUnit`'s `not_for_unit_i` branch), and
- `ready = True` so the scheduler brings it online immediately and it never makes the
  producer wait on the final consumer.

So "insert an ingress bufferize" = "reserve one PMU tile near the destination-chip edge and
emit a passthrough config for it," using the same placement/scheduling/handshake machinery
as any other instance. The source reaches it exactly the way instances already send to each
other: put the ingress tile's absolute coordinate in the source's `TargetLoc`; the existing
fabric (including the cross-chip edge links) routes the data there.

A dedicated always-online **egress** tile on the source chip (section 6) is the full-realism
target so the source's readiness handshake stays fully local. The minimal working demo in
`test/Programs/OverlapMultiChip.bsv` skips the separate egress and has the source target the
ingress bufferize's coordinate directly across the boundary; because the ingress is
`ready:True`, the handshake still resolves without waiting on the final consumer. Chain:
`IO(chip0) --cross-chip--> ingress passthrough bufferize(chip1, abs (7,3)) --> printer(chip1, abs (7,1))`.

---

## 1. Detection

- For every stream (dataflow edge source -> target), compute the source chip and target
  chip from absolute placements. Only rewrite edges where **source chip != target chip**.
- Leave same-chip streams untouched.
- **(non-obvious)** Handle **fan-out**: a source with multiple targets where only some are
  remote. Rewrite each remote target independently; local targets are untouched.
- **(non-obvious)** Determine crossing **direction(s)**: which edge(s) the stream traverses,
  from the relative chip coordinates.

## 2. Node insertion + target rewrite (single hop)

For a cross-chip stream from `src` (chip A) to `tgt` (chip B), B adjacent to A:

- Insert an **ingress bufferize** config on chip B's edge facing A:
  - `passthrough = True`.
  - target = the real `tgt` (physical location pre-resolved).
  - stop-token/rank/repeat/parallel/accum all **disabled/irrelevant**.
- **Rewrite `src`'s target** to the **egress port on chip A** facing B (physical location
  pre-resolved, so the source needs no cross-chip handshake and streams immediately).
- Emit the ingress bufferize as a normal scheduled node (placement = the ingress tile,
  appropriate `ready`/`order_index`).

## 3. Multi-hop transit **(non-obvious - easy to miss)**

When A and B are **not adjacent** (more than one hop in the chiplet grid):

- The stream must be relayed through **every intermediate chip** on a chosen path:
  `src -> egress(A) -> ingressBuf(T1) -> egress(T1) -> ingressBuf(T2) -> ... -> ingressBuf(B) -> tgt`.
- Each **transit chip** consumes **an ingress bufferize (from prev hop) AND an egress
  (to next hop)** - i.e. an edge-pair on that transit chip, counted against its budget.
- The compiler must **choose the chiplet-level path** (e.g. dimension-order at chiplet
  granularity) and **reserve** the egress/ingress ports along it.
- Each transit ingress bufferize is configured `passthrough`, target = the next egress port.
- **End-token must propagate through the entire chain** so every hop's edge resource frees.
- **(non-obvious)** Path choice interacts with the per-edge budget on transit chips: a
  transit stream competes with that chip's own cross-chip streams for the same ports.
- **(non-obvious)** Prefer placements that **minimize hop count** - each hop adds latency
  and consumes transit-chip resources.

## 4. Resource budgeting + constraints **(non-obvious)**

- **Bufferizes cannot be time-multiplexed within a phase.** Never assign two concurrent
  streams to the same physical ingress bufferize / egress.
- **Per-edge capacity:** at most `K` (default 1) concurrent cross-edge streams per edge per
  phase, counting **both** locally-originated/terminated crossings **and** multi-hop transit.
- **Phase awareness:** the constraint is on *concurrent* streams. Streams in different phases
  may reuse the same edge resources. The compiler must know phase boundaries (end-token
  driven reconfiguration) to compute concurrency correctly.
- **(non-obvious)** **Fan-out to multiple remote consumers on the same edge** needs one
  ingress bufferize each -> can exceed the edge budget even for a single source. Account
  for this; may force different edges, extra phases, or a placement change.
- **(non-obvious)** Reserve the **fabric tile** occupied by each inserted ingress bufferize
  so no other config is placed there in the same phase.
- If a valid budget-respecting path/placement doesn't exist, the compiler must **fail
  compilation with a clear error** (don't silently oversubscribe).

## 5. Correctness / semantics **(several non-obvious)**

- **End-token semantics are load-bearing.** Passthrough disables stop-token/rank, so the
  end token is the *only* signal that tears down the bufferize and frees the edge. Ensure
  every rewritten stream carries proper end-token semantics end to end (and through all
  transit hops).
- **Do not rely on the bufferize's stop-token/rank/token emission for cross-chip streams** -
  those are disabled in passthrough. Any rank/token-based behavior the original edge needed
  must be provided by the **real target**, not the inserted bufferize.
- **(non-obvious)** **Unbounded buffering => storage pressure.** A slow target makes the
  passthrough bufferize accumulate a lot of data (spilling on-chip sets -> neighbor -> off-
  chip) on the target/transit chip. The compiler should estimate/bound this and avoid
  starving that chip's other workloads (or cap depth if HW later supports it).
- **(non-obvious)** **Deadlock / cyclic-resource check.** Credit-less + unbounded spill can
  interact badly if transit streams and local workloads contend for the same spill
  hierarchy. Verify no cyclic buffer dependency across chips (e.g. two crossing streams each
  waiting on the other's spill space).
- **(non-obvious)** **Ordering / phase placement.** The inserted bufferize must be scheduled
  in the same phase as the stream and torn down before its edge is reused; carry over the
  original stream's `order_index`/dependencies so the scheduler sequences it correctly.

## 6. Handshake / scheduling wiring

- Source targets a **local, always-ready egress** -> its readiness handshake resolves
  immediately, no cross-chip control. Emit the source config with the egress's physical
  location as target.
- The ingress bufferize does its readiness handshake with the real target **locally on the
  destination chip**. Emit its config with the target's physical location.
- The scheduler allocates the real target as usual; the bufferize and egress are just
  ordinary/always-ready resources from the scheduler's perspective.
- **(non-obvious)** No cross-chip config traffic: each chip's configs (including inserted
  bufferizes) are loaded into **that chip's** scheduler. The compiler must route each config
  to the owning chip (as the multi-chip runner already does by placement).

## 7. Performance considerations **(non-obvious)**

- Only one link per edge (default) -> all cross-edge streams sharing an edge are effectively
  **serialized across phases**. Prefer placements that co-locate producer/consumer and
  minimize the number of boundary crossings.
- Multi-hop multiplies latency and transit-chip resource use; minimize hops.
- Balance crossings across the 4 edges rather than funneling everything through one edge.

## 8. Validation (compiler-side or `res/validate_program.py`)

- Reject programs that exceed `K` concurrent cross-edge streams on any edge in any phase
  (including transit).
- Reject programs where no budget-respecting multi-hop path exists.
- Reject cross-chip streams lacking clean end-token semantics.
- Verify every inserted ingress bufferize has a reserved, non-conflicting tile.

---

## Open questions / to revisit

- Should transit-stream storage be **bounded/prioritized** vs the unbounded default, to
  protect transit chips? (HW currently only offers unbounded passthrough.)
- Is `K > 1` per edge worth supporting, and if so how are multiple concurrent streams on one
  edge demultiplexed to distinct ingress bufferizes?
- Chiplet-level routing policy (dimension-order vs adaptive) and how it's reserved.
- Interaction with future bufferize refactor (the passthrough "elastic FIFO" abstraction).
