# Hybrid private/E2E transport integrated with link establishment

Status: approved design, implementation in progress; full system/chiplet integration and application throughput proof are not complete. Current component evidence is in `docs/validation/hybrid-vc/component-status.md`.

Base: local `main`, commit `baec1452fb3843de6bd30368575e1ea9f27a7c88`, branch `codex/interconnect-optimization`.

Inputs: `Hybrid_VC_Protokoll_Spezifikation.md` version 0.1 and the subsequent design interview. The decisions below supersede the source document where explicitly stated.

## 1. Accepted requirements

- One transport protocol covers single-chip and chiplet meshes immediately. A chip boundary changes link timing/bandwidth, not connection semantics.
- Initial establishment extends existing `Tag_Request`/`Tag_Response`. Both transport readiness and existing target-configuration readiness are required before data admission.
- A stream uses either private VCs for its entire path or protected shared E2E VCs for its entire path. No mixed path, mid-route promotion, preemption, or private-to-E2E demotion.
- Failed private setup releases its entire tentative prefix. A local pending request remains at the blocking router. Resource changes trigger internal attempts; the source handshake does not retry.
- Arbitration for private resources is locally oldest-first. There is no fabric-wide availability map, coordinator, or guarantee of globally optimal allocation.
- Promote as soon as a complete private path is ready, using an arrival fence to preserve exact order. Cancel pending promotion when closing begins.
- Source-port reuse waits for transport close acknowledgment. Destination data and application state survive until normal retirement.
- Decouple source-port identity from hop-local VC index. Start with four data VCs per directional input: three private and one protected E2E. Counts and depths are compile-time parameters.
- Preserve default data-buffer capacity. Destination buffer depth is independently configurable for later reduction.
- Preserve sustained capacity of one token/cycle on each directed N/S/E/W link and four tokens/cycle in each direction across the four unit ports, under the eligibility conditions in section 10.
- Expand the existing separate credit network for transport control, explicitly accounting for its queues and metadata.

## 2. Repository mapping and existing policies

Paths in this document are relative to the repository root.

| Component | Observed behavior | Required integration |
|---|---|---|
| `elasticy/src/Handshake/HandshakeOutput.bsv` | First pending token issues `Tag_Request`; `WaitingForResponse` gates data; physical target comes from configuration. | Track endpoint and transport readiness separately; add promotion fence and acknowledged close. |
| `elasticy/src/Handshake/HandshakeFabricBridge.bsv` | Requests go directly to the target's embedded scheduler; responses dispatch by `requester_port`. | Carry existing handshake events over independent control; preserve source-port dispatch. |
| `elasticy/src/Scheduler/Scheduler.bsv` | Initial requests can make a configuration runnable; pending requests are stored per target SID/port; resource order constrains dispatch. | Preserve initial scheduling effects and ordered dispatch. Transport promotion must not schedule a second activation. |
| `elasticy/src/Handshake/HandshakeInput.bsv` | Readiness response requires the matching configured SID; early requests may be cached. | Preserve that gate, independent of transport-mode response and grants. |
| `elasticy/src/SCU/Groups/Reconfigurable_*.bsv` | Requests are intercepted for local scheduling; configuration applies to input/output handshakes; completion can originate from operator end-token dequeue. | Deliver control outside data FIFOs; keep port lifetime until close; gate configuration reuse on all required endpoint lifetimes. |
| `elasticy/src/Interconnect/InterconnectTypes.bsv` | `VCID` derives from `NUM_PORTS`; `vc` is source output port and router lane; `eject_port` is destination input port. | Independent endpoint and VC types plus connection generation/epoch metadata. |
| `elasticy/src/Interconnect/VCInterconnect.bsv` | Four fixed lanes; source E2E counter; destination acknowledgment returns credit using `data.vc`. Only response egress has a separate lane. | Locally allocated VCs, hop flow control, real destination reservations, eligibility-aware arbitration, independent control throughout the path. |
| `elasticy/src/System/ChipletSystem.bsv` | Separate credit links; boundary data staging and bandwidth permission. | Same protocol across boundaries; preserve bandwidth accounting and isolate stalled VCs through staging. |
| `elasticy/src/System/MultiChipSystem.bsv` | Legacy off-chip data is E2E-credit-exempt; credit edges are not connected. | Connect control/credit edges and remove that exemption for hybrid traffic. |

The directory READMEs are stale in relevant places: they describe address discovery and dual data lanes, while inspected code uses configured physical targets and one lane. Implementation and tests are the baseline.

## 3. Identities, tokens, and parameters

`ConnectionKey = (source_location, source_port, target_location, target_global_port, generation)`. A physical source port has at most one live transport connection until close completes. Target logical SID distinguishes successive configurations on the same physical port.

Add `source_port` explicitly to data transport metadata. Keep destination port (`eject_port`) separate. `vc` identifies only the buffer allocation at the current hop and may change at every hop. E2E grants address `ConnectionKey`, never a VC index. Hop credit returns address local VC plus allocation epoch.

Each admitted `ChannelMessage` occupies one fabric data-flit slot, including its existing full tile payload. Outer `Tag_EndToken` is ordered transport data. Inner data end markers retain their existing application semantics. Configuration fragments remain separate application/control traffic with their own ordering requirements; they must not be mistaken for stream closure or made unbounded by a credit exemption.

Carry or unambiguously recover `setup_id`, `mode_epoch`, `allocation_epoch`, and `seq`. Initial reference implementation uses checked 64-bit generation/attempt/epoch/sequence counters; overflow is an explicit diagnostic before reuse, not silent wraparound. Buffer counters use widths derived from maximum representable occupancy, including capacity itself. Later metadata compression needs an equivalent lifetime proof.

Proposed parameters:

| Parameter | Default/constraint |
|---|---|
| Endpoint port count | Preserve existing four ports; independent of VC count. |
| Private / E2E VC count | 3 / 1 per directional ingress; at least one protected E2E VC. |
| Directional data-slot budget | Preserve eight entries per directional ingress (four current two-entry `mkFIFOF`s). |
| Per-VC depth | Default two; custom depth vector must satisfy the configured total budget. |
| Destination data depth | 24 per physical input port, preserving current `14 + 10`. |
| E2E window | Default at most 14; also bounded by actual reserved destination capacity. |
| Control queues and pending records | Independent explicit parameters; never silently charged to data capacity. |

Verify standard FIFO depths against the actual BSC library during implementation. Changing VC count under fixed capacity requires a legal repartition of entries; it must not automatically multiply total storage. Preserve the existing bridge and per-port injection buffering as well. Report payload slots, full flit storage bits, and new control/ownership state separately: unchanged token capacity does not imply unchanged silicon area or metadata bits.

## 4. Initial establishment and destination admission

An initial `Tag_Request` has two effects: normal target scheduler notification and a private allocation attempt along the configured deterministic XY data path. Preserve delivery of scheduler notification even if private allocation fails at an intermediate hop. These are parts of one identified connection, not two application handshakes.

The destination can report transport mode independently of compute configuration. `Tag_Response` variants identify endpoint readiness, initial mode decision, or promotion readiness and carry the connection/attempt identity. Initial data admission requires endpoint readiness AND a completed mode decision; E2E additionally needs a grant and local injection space. The mode response must succeed even with zero grants.

Private setup reserves receiving VC banks along every directed hop, installs next-hop mappings, and commits before responding ready. Failure rolls back all tentative entries before E2E admission. A successfully prepared private path can remain reserved while awaiting endpoint readiness; it must not hold control packets at FIFO heads. Local/self connections have no transit reservations but retain endpoint, ordering, and close semantics.

One ordered destination data queue per physical input port is shared by both modes of that connection. No extra data queue is added for promotion. Admit a new destination activation only when its predecessor's queue and endpoint state permit normal retirement/reconfiguration; do not overbook the same physical queue for different generations.

For each destination pool: `occupied + outstanding_reservations <= capacity`. Outstanding reservations include grants in flight, unused grants, and E2E tokens in transit. Arrival converts a reservation to occupancy. Private arrivals can use only unreserved capacity. Grant issuance and queue-slot accounting are atomic; actual dequeue frees space, whether or not a grant can be transmitted that cycle.

Use cumulative `grant_total` and `sent_total` per connection/epoch. Duplicate or late grants cannot manufacture credits. Remove coordinate-only credit reset/filtering and corner/off-chip data exemptions from hybrid traffic. Retain any separate configuration-injection functionality through explicitly bounded control handling.

## 5. Local pending promotion and reservation ownership

Each router owns its receiving VC banks and finite pending-request storage. Requests name source, target, generation, attempt, original age, and blocking resource. A pending record is management state outside the control FIFO. Pending storage exhaustion cannot consume all resources needed for rollback, grants, fences, or close.

Bound the supported live connections by physical source ports. A simple correctness-first bound permits each router to hold that many pending records, covering the worst case where all wait at one router; a smaller configured table requires an explicit admission policy, not dropped requests. The reference design uses the full bound. Report this potentially significant control-state cost separately.

1. At each hop, allocate a free private VC tentatively after older locally waiting contenders have had their turn. Record owner, attempt, and reverse-path context.
2. At the first blocking hop, register the pending request before completing rollback. Release the tentative prefix; continue E2E-mode establishment to the target if this is the initial attempt.
3. Once rollback is acknowledged, the blocker may service that record when local capacity is available. It requests a new attempt through the source-side transport engine, which restarts traversal from the path origin. The application handshake never retransmits its initial request; existing E2E traffic and grants remain active.
4. Atomically remove the old pending record when retaining its internal retry notification. If another hop blocks, register the request there, preserve age, and release the new tentative prefix. At most one attempt per connection is active; no old eligible queue entry coexists with the new attempt.
5. On full success, return promotion-ready. Keep the complete private path reserved until the fence or a cancellation/close cleanup finishes.

Implementation refinement: the source transport serializes attempts and disables new retries once closing. Cleanup waits for the outstanding attempt's result, then traverses the connection's fixed XY route, cancelling pending records and clearing reservations before reverse acknowledgement. This replaces the originally proposed owner locator and forwarding-tombstone chain. A popped but delayed retry is harmless because closing/reused sources reject its qualified identity. Cost: cleanup visits the full route and serialized source management can delay opportunistic promotion; there is still no fabric-wide availability or ownership lookup.

Service is locally oldest-first, skipping records whose local resource is unavailable. Preserve original age across handoffs; ties use source location/port/generation. Age can use a checked source timestamp in the current common-clock simulation. It is a priority label, not an availability broadcast.

Register unarmed, arm only after rollback reaches the source, and recheck local availability as a level after arming so a release before arm cannot be lost. Queue service is bounded and fair among eligible records. An XY path never revisits its blocking receiving bank, so releasing its own prefix cannot free that blocking bank and create a self-triggered retry storm. Availability already present when armed is serviced once; atomically popping the record prevents repeat notifications while the attempt is active.

This policy does not guarantee immediate discovery of every newly feasible full path, globally oldest selection, or eventual private service under adversarial competition. E2E remains valid throughout. No partial path is retained indefinitely while waiting. Instrument missed opportunities and internal attempts rather than claiming optimality.

## 6. Data path, control network, and chiplets

Maintain four independent source-port queues and four independent destination-port queues. E2E classification must not merge all source ports into one single-write queue. At each router, independent output arbitration selects eligible transfers from the input banks. Eligibility includes downstream capacity, destination admission rules at ejection, and chiplet bandwidth permission where applicable. Fairness applies to executable candidates, including E2E; a blocked private head cannot win ahead of a runnable E2E head.

Data dequeue and local credit consumption occur only on committed transfer. Use per-hop counters/availability feedback with atomic return/consume handling. Hop returns travel on bounded local feedback resources independently of global grant traffic; do not route every local credit through an arbitrated end-to-end control path. Allocation epochs reject returns from former owners.

Expand the separate credit fabric into bounded control classes. Forward allocation requests use XY. Exact reverse-path commit/rollback/release uses a separate YX class; ordinary addressed grants/responses use an appropriate separate XY class. Consuming a request deposits local management state rather than waiting for a condition at a FIFO head. Class transitions, local queue dependencies, and injection/egress capacities require an explicit dependency argument before claiming progress. Merely assigning packet tags is insufficient isolation.

Keep four parallel endpoint control-accounting paths. Cumulative grants can coalesce, but the control fabric must replenish sustained E2E windows fast enough for the tested offered load. Local retirement never waits for an immediately free control injection slot.

Chiplet boundary staging needs special care: its existing single shared FIFO can hold a blocked private flit ahead of eligible E2E traffic. Reserve downstream VC capacity before a flit enters that shared stage, so it cannot later wait for that VC's space at the stage head. Count stage occupancy and downstream reservations exactly once; respect order between same-VC flits. Preserve the existing stage capacity and bandwidth accounting. Shared bandwidth permission may delay a staged flit, but must not depend on consumer computation. Test this path under adversarial backpressure.

Both multi-chip wrappers connect control/credit edges. Remove the legacy off-chip E2E exemption. Configured chiplet bandwidth budgets remain intentional limits; the transport protocol does not override them.

## 7. Promotion fence and ordering argument

After a full private path is prepared, atomically stop new E2E admission and capture `k`, the last admitted sequence number, or an explicit empty boundary. Admission is the point where the source accepts a token into E2E transport and spends a grant; tokens still waiting in bridge/NIC pipelines after that point count toward `k` and continue draining.

Send `FENCE(connection, old_epoch, k, next_epoch)`. The destination registers it and waits until its contiguous arrival watermark reaches `k`. It need not consume those tokens. Then it closes the old grant epoch, reclaims only unused reservations, and returns `FENCE_ACK`. The source may admit private token `k+1` only after that acknowledgment. Old grants are ignored by epoch; an old data flit after confirmed drain is a protocol violation.

Ordering argument, conditional on lossless ordered forwarding within each mode:

1. Sequence numbers are assigned monotonically at admission, including stream end.
2. Fence completion establishes that every old-mode token is already enqueued in the single destination queue.
3. No new-mode token can be admitted before that completion is acknowledged.
4. Therefore every new-mode token enters behind every old-mode token. Consumer stalls do not change FIFO order.

Hop mappings remain fixed within a mode, and E2E lane selection is stable for each connection if multiple fallback VCs exist. Never stripe a connection across lanes without an ordering mechanism. No resequencing storage is assumed.

## 8. Close, cancellation, and configuration lifetime

Outer `Tag_EndToken` occupies a sequence position and obeys the same data path as payload. On its admission, stop further admissions and initiate close. Cancel queued promotion and clean tentative/prepared resources; do not send end through an unacknowledged private path.

Serialize the end/promotion race in the source transport state machine. If end is admitted first, close wins. If a fence freezes admission first, an unadmitted end waits and is subsequently sent privately after fence acknowledgment. Never abandon a fence in a way that strands old admitted data or loses the prepared path.

`CLOSE` may overtake data on control. Destination acknowledgment waits for contiguous arrival through the last sequence, then invalidates unused E2E reservations. For private paths, reverse release verifies owner/epoch and empty data state; in-flight old hop returns cannot credit new owners. The source's final `CLOSE_ACK` additionally certifies completion of promotion cancellation/rollback and reservation release. Only then can its physical output port be reconfigured/reused.

Arrival is not application retirement. Destination queues and handshake/configuration contexts persist until queued data/end markers are consumed according to existing rules. Group completion and configuration application must include the transport lifetime guard, including groups that currently call `scheduler.put_done()` upon internal end-token dequeue. Do not let a group overwrite source metadata while close is outstanding.

## 9. Capacity and throughput proof obligations

Freeze a baseline inventory before implementation: 16 directional data FIFOs of depth two per router, four local injection FIFOs of depth two, existing per-port NIC/bridge stages, four destination queues of depth 24, and existing boundary stages. Confirm instantiated library capacities. The hybrid default must match each data-storage budget; control state is a separate published ledger. There is no additional payload queue hidden in management or promotion logic.

Structural requirements:

- Four directional outputs can each commit one token in the same cycle, when supplied by independent eligible input heads.
- Four source ports can admit independently; four ejection ports can enqueue/dequeue independently. Shared counters, arbiters, or control FIFOs must not serialize those operations in BSV scheduling.
- Simultaneous enqueue/dequeue and credit return/consume must sustain steady service without alternating-cycle bubbles.
- If a bank holds `D` credits and credit reuse takes `L` cycles, sustaining rate `r` requires at least `D >= r*L` under the precise measured update convention. With depth two, long feedback pipelines cannot be hidden by adding buffers. Use sufficiently short local feedback or counted existing boundary slots and demonstrate the resulting timing.
- For E2E, sustained rate is bounded by `min(link capacity, window / grant round-trip latency, consumer rate)`. Unchanged finite windows cannot guarantee one token/cycle over arbitrary distances. Private traffic removes the E2E-window bound but still obeys local flow control.

These are cycle-throughput obligations, not a proof of unchanged clock frequency. Synthesis timing/critical-path results must be reported separately. A globally saturated output or stalled consumer cannot be promised unbounded service to every stream.

## 10. Validation and measurable acceptance

Use real repository token encodings, outer/inner end semantics, BSV commit behavior, and instantiated queue depths. The current `VCInterconnectThroughputTest.bsv` only drives one port toward credit-exempt `(0,0)` and exits zero even after printing a throughput failure. Replace that evidentiary gap with strict failing assertions; do not treat its output as proof.

| Test family | Required observation |
|---|---|
| Mesh capacity | Saturated independent eligible traffic sustains one token/cycle on each N/S/E/W output concurrently after warmup, including non-corner endpoints. |
| Unit capacity | Four source admissions and four destination deliveries per cycle in parallel for compatible routes; verify private, E2E, and mixed cases with sufficient grants. |
| Cross-chip capacity | Same test across horizontal/vertical boundaries with bandwidth unrestricted, and expected configured ceilings with budgets enabled. |
| Backpressure isolation | Block private consumers indefinitely; eligible E2E traffic and independent private traffic still receive fair service, including boundary stages. |
| Fixed storage | Elaborated inventory matches baseline payload-slot budgets; report metadata/control additions separately. |
| Setup/rollback | Failure at first/middle/last hop, zero grants, different per-hop VC IDs, simultaneous requests: no leaks or double ownership; no early data. |
| Local queue | Oldest-first contention, blocked-record skipping, ownership movement, registration/release races, no self-triggered retry storm, explicit capacity handling. |
| Grant accounting | Shared physical destination reuse, delayed/duplicate grants, simultaneous arrival/dequeue, no overgrant or coupling of retirement to control injection. |
| Fence ordering | Delay old E2E tokens in every source/link stage; deliver fence first; stall consumer; test empty boundary. Exact sequence/payload scoreboard throughout promotion. |
| Close/reuse | Close overtakes end; promotion/end races; cancellation during handoff; delayed old credits/responses; no source reuse until complete cleanup. |
| Existing application policy | Initial request still triggers target scheduling under order constraints; promotion never triggers reconfiguration; outer/inner end handling remains correct. |
| Randomized stress | Multi-chip routes, stalls, contention, repeated generations: exact per-connection delivery, no residual reservations after completed close. |

For a single-lane no-stall measurement of `N` consecutive tokens require `last_cycle - first_cycle == N - 1`. For four-port tests assert all four accepts/deliveries on each measured cycle, rather than averages that hide serialization. Clearly identify warmup, eligibility, consumer readiness, grants, and chiplet budgets. Stress fairness and throughput separately from peak-rate tests.

Inspect BSC schedules for simultaneously required rules and method conflicts. Record latency of local credit reuse and E2E grants. Tests report concrete wait reasons: local space, grants, target readiness, bandwidth, arbitration, allocation, fence, close, or pending-management capacity.

Instrument mode traffic, setup/internal-attempt counts, blocking hop, tentative/bound occupancy, pending age, fence duration, stale messages, and leaks. Later destination-depth sweeps keep all other capacity fixed and report private/E2E throughput separately.

## 11. Implementation sequence and evidence status

1. Establish the capacity inventory and strict baseline throughput harness for one chip and chiplets; record current limitations without silently enlarging buffers.
2. Build a small executable protocol model with local queue ownership, rollback, grant accounting, fence/close races, and per-connection scoreboards.
3. Separate port/VC identities; build protected E2E and independent control paths with true destination reservations, including both chiplet wrappers.
4. Add private reservation/mappings, rollback, close cleanup, and locally queued promotion with no endpoint retry.
5. Integrate fences and scheduler/group lifecycle guards; run adversarial protocol tests and applicable existing application regressions.
6. Verify sustained cycle rates and elaborated capacity; report synthesis timing, control overhead, and remaining progress assumptions.

This design was checked against the named source paths before implementation. The ordering argument is a protocol argument; actual scheduling, credit timing, boundary isolation, and control-network progress require the separately recorded implementation evidence. Claims of universal application deadlock freedom or guaranteed promotion under arbitrary contention are explicitly outside this contract.

## 12. Approved Bluesim/DAM boundary exception (September 18–19)

The user subsequently approved a small extra boundary FIFO and approximately
one cycle of extra latency if sustained throughput is retained, and explicitly
selected Bluesim rather than Verilator. This exception applies only to the
registered split-worker boundary; it does not enlarge interior/router banks,
source-port buffers or destination queues. The original raw boundary remains
available with its unchanged single stage and reservation semantics.

The candidate registered receiver adds `HybridDataVCs` shared skid-pool payload
slots (four at defaults), with oldest-eligible removal rather than head-only
service. Its per-VC outstanding allowance is bank depth plus one, including
forward in-flight data. Credits return on actual receiving-bank dequeue and
are reusable after one reverse communication cycle. The physical forward
transport stage remains separately counted. A shared pool replaces the first
per-VC-slot candidate because mixed-VC arbitration could leave a VC's slot
occupied while that VC still had valid outstanding credits.

The implementation must show every valid arrival fits, strict per-VC ordering,
fair service after blocked VCs recover under continuing competition, and one
token/cycle on eligible data links. Report physical slots and latency explicitly;
do not infer full-system or promotion/close correctness from the isolated data
adapter. Receiver-local empty is not an in-flight drain or rebind fence.

## 13. Interim connection-metadata compile limit

The user requested a grid-independent storage-table limit starting at 20 to
reduce compilation cost. `HYBRID_DESTINATION_CONNECTIONS` now bounds the
destination's tracked physical source records per input, clamped to the
topology source count. Unlike a payload buffer, these records cover both
private/E2E modes and retain completed-generation history. Exceeding the bound
is an explicit simulation failure; transparent waiting, eviction and record
reclamation are not implemented. A workload using more distinct sources per
input must compile with a larger limit. This interim checked restriction was
disclosed during implementation; it is not a claim of a general 20-live-E2E
admission policy. Setup pending storage still covers the full topology.
