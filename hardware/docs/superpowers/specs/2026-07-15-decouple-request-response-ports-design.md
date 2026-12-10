# Decouple request/response (and data) ports in the VC interconnect

**Date:** 2026-07-15
**Branch:** `decouple-request-response-port` (based on merge of `origin/multichip-example` @ `3e86c68` into `main`)
**Status:** Design — awaiting review before implementation plan

## Problem

Today a connection from a producer's output port `i` to a consumer's input
port `j` requires `i == j`. The user wants to remove this restriction: a
producer output port should be able to feed *any* consumer input port,
independently. Concretely, one unit must be able to drive `(s1, p0)` and
`(s2, p0)` **concurrently from two different output ports** — two connections
that both target input port 0 but on different streams, each with its own
independent flow control.

## Where the restriction actually lives

Investigation on the merged basis shows the same-port coupling exists in exactly
**two** places. The BSV control/data logic is already port-agnostic.

1. **Interconnect hardware** (`src/Interconnect/VCInterconnect.bsv`). Every flit
   injected at ext-port `p` is stamped `vc = p` (`mkVCInterconnect`, the
   `vc = truncate(pack(p))` line), and each router ejects a VC-`k` flit onto
   ext-port `k` (`route_to_ext_0..3` pull only from their own VC's buffers). So
   a flit injected at source port `i` can only ever be ejected at destination
   port `i`. This applies to **both data and control** flits, and symmetrically
   to the credit-return network.

2. **Compiler validator** (`res/validate_program.py`, `check_ports`,
   documented as check #2). It rejects any program where a target's `pid`
   differs from the source output-port index: `targets[i].pid must equal i`.

Everything else is already keyed on the **target** `GlobalPortID = {sid, pid=j}`
and does not assume `i == j`:

- The group stamps outgoing data with the target's gpid:
  `attach_out` enqueues `ChannelMessage { ..., id: tgt.gpid }`
  (`Reconfigurable_*` groups), so `data.id.pid == j` already, sourced from the
  config target.
- The output handshake's request (`request_id`), its `current_config`, and its
  response match all follow that same target gpid.
- Every input handshake `input_handshakes[k]` of a unit is configured with the
  unit's `sid` (`reconfigure({sid, pid: k})` for all `k`), so a request/data
  landing on any port `k` matches on `sid`.
- The fabric bridge redispatches responses to the correct waiting output
  handshake by `requester_port`, and the scheduler ingress reads all ext-ports
  at the corner and arbitrates — both are already port-agnostic at their
  consumers.

## Model

Reframe the VC as a **connection identity**, splitting the two roles that the
port index currently conflates:

- **VC = source outbound connection = source output port `i`.** Owns the
  source-side credit counter and the mesh buffer lane. A unit therefore has
  `NUM_VCS` (= `NUM_PORTS` = 4) independent **outbound** connections, each with
  its own credit channel. `(s1, p0)` from output port `i1` and `(s2, p0)` from
  output port `i2` occupy VC `i1` and VC `i2` — distinct credit counters, never
  coupled, even though both target `pid = 0`.

- **`eject_port` = destination inbound port `j` = target `gpid.pid`.** Governs
  which ext-port a flit is ejected on at its destination node, delivering it to
  `input_handshake[j]`. Independent of `i`. A unit likewise has `NUM_VCS`
  independent **inbound** connections.

- **Credit return** goes back to the source's port `i` (owner of the counter),
  carried by stamping the returning credit's `eject_port` with the incoming data
  flit's source port `i`.

`i` and `j` are now independent dimensions carried on every flit: `vc` (= `i`)
governs the source side; `eject_port` (= `j`) governs the destination side.

## Design changes

### A. Interconnect — the enabling change (`src/Interconnect/`)

1. **`VCFlit` gains an `eject_port` field** (VCID width) in
   `InterconnectTypes.bsv`. It propagates automatically to `VCDataFlit`,
   `VCCreditFlit`, and `WideVCFlit`.

2. **`mkVCInputUnit.get_next`** stamps `eject_port = unpack(data).id.pid` (the
   target input port `j`); `vc = vc_id` stays unchanged (source port `i`).

3. **`mkVCRouter4` ext-ejection** (`route_to_ext_0..3`): select head flits by
   `gE(flit) && flit.eject_port == portindex`, scanning **all** VC buffers,
   instead of by VC == portindex. The `dispatch_deq(sel)` deq mechanism is
   unchanged (it already deqs by physical FIFO index). Because a FIFO head has a
   single `eject_port`, exactly one ext-port considers it — the partition by
   `eject_port` value is clean, no new cross-port contention on a FIFO head.

4. **`mkVCOutputUnit` credit emission** stamps the returning credit's
   `eject_port = <incoming data flit>.vc` (the source port `i`), so the credit
   ejects at the source's ext-port `i` → `input_units[src][i]`, the counter that
   sent the data.

   Both the data router and the credit router are `mkVCRouter4`, so they eject
   uniformly by `eject_port`. Credits carry `eject_port = i`; data carries
   `eject_port = j`.

### B. Compiler validator (`res/validate_program.py`)

5. **Remove `check_ports` (check #2)** and its call site — the `pid == port_idx`
   rule no longer holds.

6. Ensure the **dataflow check (#4)** seeds a consumer's input port from the
   target `pid` (`j`), not from the source output-port index, so it still
   correctly flags unfed input ports and dead units after decoupling.

### C. Program / test

7. Add a test program exercising `j != i` — the
   `(s1, p0)` + `(s2, p0)`-from-two-output-ports scenario — asserting correct
   delivery and completion. Keep existing programs (which use `j == i`) working.

## Correctness argument

- **Behavior-preserving when `j == i`.** For all existing programs `eject_port`
  == `vc` == `i`, so ejection is bit-identical to today. Existing tests must
  pass unchanged — this is the primary safety property and the first thing to
  verify.
- **Credit isolation.** Each source output port `i` is a distinct VC with its
  own credit counter. Two connections from different output ports never share a
  credit counter, even when both target `pid 0` on different `sid`s — which is
  exactly the scenario the user requires.
- **Credit return correctness.** Data (`vc = i`) → dst port `j`; dst emits credit
  (`eject_port = i`) → ejects at source port `i` → `input_units[src][i]`. The
  `put_credit` acceptance check is location-based (unchanged), and the credit
  arrives from the dst node, which matches `last_target`.
- **Per-port request/response independence preserved.** Each output handshake
  still issues and matches its own request against the full target gpid; the
  bridge delivers each readiness-ack to the specific waiting handshake by
  `requester_port`. No collapsing to `sid`-only matching.

## Non-goals / accepted trade-offs

- **Transient head-of-line blocking.** Two *different* sources both using output
  port index `i` toward the same region share VC-`i` router buffers near that
  node. This is a throughput effect, not a correctness or starvation one (they
  never share a credit counter). Eliminating it would require per-`(i, j)`
  buffering (≈4× the router FIFOs) and is out of scope.
- No change to response/request matching semantics, scheduler placement logic,
  or the config-fragment reconfiguration path.

## Risks to resolve during implementation

- **Response ejection port.** A response flit carries `id = request_id`
  (`pid = j`), so with the uniform rule it ejects at the requester's port `j` and
  reaches the waiting output handshake via the bridge's existing
  `requester_port` redispatch. Verify this redispatch covers every case; if not,
  thread an explicit `eject_port` for responses (set to `requester_port = i`)
  rather than deriving it from `id.pid`.
- **Router ejection rewrite** is the single largest edit. Verify BSC accepts the
  widened selection (each `route_to_ext_j` now considers all VC buffers) and
  that liveness holds: a backpressured consumer port `j` should stall only flits
  whose `eject_port == j` (head-of-line within a shared VC buffer is expected and
  no worse in kind than today).
- **Cross-chip / tiled interconnect.** Adding a field to `VCFlit` changes
  serialized widths on cross-chip edges (`VCInterconnectTiled.bsv`,
  `MultiChipSystem.bsv`). Verify these still build and connect.
- **Dataflow validator** must model delivery to port `j` (item 6).

## Verification plan

- Build and run the existing suite (especially `Overlap`, GEMM, and PMU tests):
  all must pass unchanged (the `j == i` preservation property).
- Add and run the new `j != i` test (item 7): assert correct operand delivery
  and program completion.
- Run `res/validate_program.py` against a `j != i` program: must pass after the
  check #2 removal, and must still reject a genuinely unfed input port.
