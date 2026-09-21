# Storage and conditional throughput

Implementation evidence is still in progress; this is not a physical timing/area signoff.

## Payload storage

With the default parameters, each router has 32 directional slots (4 directions ×4VCs ×2) and8 local-injection slots (4ports ×2). Every mesh coordinate retains4 source NIC slots and96 destination slots (4ports ×24), just as the original interconnect did. Each connected unit retains4 bridge slots. Each existing directed chiplet boundary retains one stage. No promotion/reordering payload buffer is introduced.

The destination depth is `HYBRID_DESTINATION_SLOTS`, independent of endpoint-port count and `HYBRID_DATA_VCS`. Default24 preserves the old14+10 allocation; this implementation does not silently increase it. A future reduction changes available E2E reservation/window space, not wire capacity. Default per-VC depth2 is important: the tested conservative local readiness convention sustains II=1 with2 entries, while depth1 produced II=2.

Default elaborated widths from the node probe: ChannelMessageBits1058, legacy data flit1088, hybrid data flit1364, hybrid control472. Constant payload-slot count does not mean constant storage bits, wire width, or area.

The initial long-wire program's generated Bluesim constructors corroborate the inventory: `mkVCChannelMessageRouter.cxx` instantiates16 directional FIFOs and4 local FIFOs with depth2; `mkHybridVCRouterCore.cxx` instantiates16 `banks_d_v` and4 `injection_p` FIFOs with depth2. `mkLongWireDestination.cxx` instantiates `n_payload` with width1058 and depth24. Source/bridge pipeline/bypass FIFOs each use one valid+payload register; CReg access ports are scheduling views of that single slot, not additional queue entries. Generated artifacts are retained in `/tmp/long-wire-{baseline,hybrid}-long` and reproduced by the benchmark driver. Full-system/boundary inventory is a separate integration check.

## Additional control state

The correctness-first reference is deliberately metadata-heavy:

For comparison, the elaborated legacy credit router has40 slots ×30bit credit flits =1,200 message bits per node. Each legacy destination additionally has a24-entry privileged response-only queue using full1088bit flits (104,448bits across four ports), plus one30bit return-credit stage per port. Each connected legacy bridge has one1070bit control stage. These response-only queues are control storage, not additional legal payload slots.

- Router control: 3 planes ×(4mesh+5local) queues ×2 entries =54 control slots, or25,488 stored message bits (excluding queue pointers).
- Pending record: connection111 +attempt64 +age64 +direction3 +armed1 +control472 +valid1 =716bits per supported source port, per router.
- Allocation bank:12 private slots, each307bits optional allocation +64bits epoch =4,452bits per router. Data-router mapping mirrors add12×242=2,904bits, plus occupancy/reservation/arbitration counters.
- Setup queue message storage:28×472bits for network/source commands/events, plus2×719bits continuation/update slots; queue bookkeeping is additional.
- Destination:327bits per supported source port per destination port;4,452bits of ingress/output/original-request/response/termination message queues per port, plus fixed lifecycle/grant counters and queue bookkeeping.
- Source: four2-entry management queues =8×472bits per port; the original readiness-response queue currently uses2 full-width ChannelMessageBits entries even though it carries only control. Fixed source lifecycle/identity/counters and pending control records are additional.
- Transport statistics:8×64=512bits per node. Bridge: one registered occupancy bit plus location/age/control metadata; its one payload stage is unchanged.

Pending storage covers all physical source ports across the topology. With full-sized destination tables too, a GRID_N=4 single-chip topology with320sources would cost `(716 + 4*327)*320 = 647,680` metadata bits per router, before fixed state. The interim compile configuration now limits destination records with `HYBRID_DESTINATION_CONNECTIONS=20`, independently of topology; pending storage remains full-sized. At the current N2 2×2-chiplet bound384, the corresponding table accounting is `716*384 + 4*327*20 = 301,104` bits per router rather than777,216. These are logical record bits, not synthesized area estimates. The cap counts distinct physical sources per destination input, including private mode and completed-generation records; excess distinct sources fail explicitly, not transparently wait. Payload capacity remains unchanged.

For a node with a connected four-port unit, the message bits in payload-carrying storage (excluding valid bits/pointers) are156,528 legacy versus165,864 hybrid: router40 slots, NIC4, bridge4, destination96. The payload count remains144; the9,336-bit difference is transport metadata. This excludes the separately enumerated control tables, which dominate the additional footprint at the full production source bound.

## What one token/cycle means

After setup and warmup, an eligible private head can move on each directed mesh link every cycle. Readiness depends only on the neighboring receiving bank; there is no fabric-wide availability signal. The default depth2 feedback test, four independent injection/ejection tests, turning-route test, and private transport tail all assert exact consecutive cycles, not an average rounded up to1.

At a chiplet boundary, a token reserves a receiving slot before entering the unchanged one-entry shared stage. Once staged, it waits only for bandwidth permission, not for consumer-created space. Reservations count against the receiving bank exactly once. Budgeted boundaries intentionally cap throughput; they cannot promise1/cycle when their configured allowance is lower.

E2E fallback retains a finite credit window. Its rate remains bounded by `min(link capacity, window / grant round-trip latency, consumer rate)`. Private paths remove this end-to-end window limit, not output contention or consumer stalls. Ordering follows the arrival fence: all earlier E2E tokens must be in the shared destination FIFO before the next private token can be admitted.

Cycle-throughput simulation is not evidence of unchanged maximum clock frequency. Wider flits, arbitration and associative management tables may affect area and critical paths; no place-and-route frequency result is claimed.

## Registered Bluesim/DAM boundary exception

The user approved extra boundary-only storage to retain cycle throughput across
separate Bluesim workers. Unlike the unchanged raw boundary described above,
the registered receiver has four shared oldest-eligible skid slots at defaults,
in addition to the unchanged receiving router banks and the one forward
transport stage. This exception does not enlarge interior or destination queues.
Each VC's outstanding allowance is bank depth plus one (three at defaults).
Credit returns come from actual receiving-bank dequeue and may be reused when
their registered feedback arrives; the shared pool preserves same-VC order.

The production DAM transport uses depth-one channels and two host scheduling
subphases per hardware cycle. These subphases avoid artificial host-channel
feedback bubbles; they are not two hardware cycles or added hardware queues.
An actual two-Bluesim-worker test observed128ordered payloads in127hardware
cycles, plus all three independent control classes under backpressure.
That test does not by itself validate setup, promotion, close or unit4port rate.
