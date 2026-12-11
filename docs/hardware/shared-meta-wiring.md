# Hardware wiring after the shared MU refactor

These diagrams describe the instantiated hardware. Boxes inside the shared
controller are combinational functions and reused state, not independently
instantiated legacy operators or pipeline stages. Logical ports are mapped to
physical FIFO ports by configuration. Solid arrows carry values; dotted arrows
carry configuration, selection or acknowledgement control.

## Configuration and placement

```mermaid
flowchart LR
  GRAPH["Rust graph nodes"] --> PLACE["NodeTypeVisitor / placement"]
  PLACE --> MC["MU descriptors: remaining stream operators"]
  PLACE --> CC["CU descriptors: arithmetic plus packing / append / extraction"]
  MC --> EM["Rust emit_meta_union"]
  CC --> EC["Rust emit_compute_union"]
  EM --> MUCFG["ReconfigurableMetaUnitConfig"]
  EC --> CUCFG["ReconfigurableComputeUnitConfig"]
  MUCFG --> PORTS["decodeMetaUnitIndices: logical-to-physical bindings"]
  MUCFG --> DEC["decodeMetaInstruction: one-time lowering"]
  NATIVE["Optional BSV Tag_MetaInstruction"] --> DEC
  PORTS -.-> MU["ReconfigurableMetaUnit: one mkUnifiedMeta"]
  DEC -.-> MU
  CUCFG -.-> CU["ReconfigurableComputeUnit: configured CU operator"]
```

Rust currently emits legacy MU descriptors, not native instruction bundles or
fused multi-node compositions. Both legacy and native BSV configurations reach
the same core. The migrated CU tags are AccumRetile, RowWiseAppend,
ColWiseAppend and RetileStreamify (both Rust extraction node classes).

## MU: FIFO shell, narrow control, payload rendering and acknowledgements

```mermaid
flowchart TB
  CFG["MU configuration"] --> PM["Input/output port-map registers"]
  CFG --> LOWER["MetaDecode + native-instruction validation"]
  LOWER --> IR["313-bit MetaInstruction register"]
  PI["4 physical input FIFOs: existing storage"] --> CLASS["StreamID and message-tag classification"]
  CLASS --> MAP["4 logical input heads: input_bits DWires"]
  PM -.-> MAP
  CLASS --> BYPASS["Unclaimed traffic passthrough"]

  subgraph CORE["One mkUnifiedMeta — no payload registers or FIFOs"]
    MAP --> HDR["metaHeader: st, t_st, ID, kind, low32, selector128"]
    MAP --> FWD["Forward source candidates: payload wires only"]
    IR -.-> CTRL["metaControl + metaComplexControl"]
    HDR --> CTRL
    S["677-bit MetaState: 8 counters, selector mask, context bits, End/lock/phase, saved metadata"] --> CTRL
    CTRL --> RES["Per-output MetaResult: source lane, payload kind, generated bits, st/t_st/ID, reference action"]
    CTRL --> TRANS["MetaDecision: offers, consume, next state, idle state/consume, terminal"]
    IR -.-> FILL["Combinational scalar-to-tile fill"]
    RES --> GEN["Generated low-bit index / selector or End"]
    FWD --> MUX["4 metaRender output lanes: select input / fill / generated payload"]
    FILL --> MUX
    GEN --> MUX
    RES -.-> EDIT["Per-lane header and reference-free-flag edits"]
    MUX --> EDIT
    EDIT --> OFFER["Offer only valid recipients not already acknowledged"]
    TRANS -.-> OFFER
    TAKEN["4-bit partial-ack register"] -.-> OFFER
    ACK["Current output ack bits"] --> COMMIT["Commit when every offered recipient has accepted"]
    TAKEN --> COMMIT
    TRANS --> COMMIT
    COMMIT -.-> TAKEN
    COMMIT -.-> S
    COMMIT --> POP["idle_consume OR committed consume mask"]
    COMMIT --> DONE["Configured/completed bits; terminal completion"]
  end

  OFFER --> OM["Logical-to-physical output mapping"]
  PM -.-> OM
  OM --> ARB["Existing output/passthrough arbitration"]
  BYPASS --> ARB
  ARB --> PO["4 physical output FIFOs: existing storage"]
  ARB -. "successful output enqueue" .-> ACK
  POP --> DEQ["Map logical consumption to physical input dequeue"]
  PM -.-> DEQ
  ARB -. "passthrough accepted" .-> DEQ
  DEQ -.-> PI
```

The input FIFO retains a repeated or stalled payload. A partial multicast
acknowledgement stores only recipient bits. Reassemble may latch a narrow
selector/selected lane; Select may drain stale feedback independently of a
current output. No arrow through this core denotes a payload-holding pipeline
stage. Generated padding is combinational. The existing wrapper FIFOs remain.

## Which legacy operators select which shared controls

| Shared flow / route | Legacy operators |
| --- | --- |
| Transfer + single/multicast | Broadcast, Printer; Promote/Flatten stop edits; Filter/TakeLast predicates |
| Transfer + alternating output/input | Rotate, ParallelHelper / PromoteOuter |
| Transfer + paired outputs | ParallelSync |
| Transfer + selector output mask | Partition |
| Transfer + grid/step scatter | Parallelize, StepParallelize |
| Transfer + round-robin/step input | Deparallelize, StepDeparallelize |
| Count / marker generation | Counter, FlatMapCounter / FilterLastTile |
| Repeat / reference progression | RepeatStatic / ExpandRef, RepeatRef |
| Chunk / grid chunk | Reshape / TiledReshape |
| Gather / merge / contexts | Reassemble / EagerMerge / Select |

These are configurations of one shared implementation. None of the legacy MU
operator modules are instantiated by the production MU wrapper.

## CU: exact logical input fanout and output selection

```mermaid
flowchart TB
  CFG["CU configuration: selects one active operator and port maps"]
  FI["4 physical CU input FIFOs"] --> DEMUX["Logical input mapping"]
  CFG -.-> DEMUX
  DEMUX --> L0["Logical input 0: primary / tensor"]
  DEMUX --> L1["Logical input 1: operand B / patch vector / PMU return"]
  DEMUX --> L2["Logical input 2: patch index"]

  subgraph ACC["One mkAccum instance"]
    AREG["Shared Maybe Tile accumulator register"] --> ARITH["Arithmetic compute_binary"]
    AREG --> PACK["Retile packing: acc OR shifted input"]
    ARITH --> AMUX["retile_mode selects next accumulator"]
    PACK --> AMUX
    AMUX --> AREG
    AMUX --> AOUT["Rank/capacity closure: result and metadata"]
    COL["Narrow column pointer"] -.-> PACK
  end
  L0 --> ARITH
  L0 --> PACK
  AA["Dedicated accumulator ALU"] --> ARITH
  CFG -.-> AMUX

  L0 --> ROW["mkRowWiseAppend: tensor / vector / index"]
  L1 --> ROW
  L2 --> ROW
  L0 --> COLAPP["mkColWiseAppend: tensor / vector / index"]
  L1 --> COLAPP
  L2 --> COLAPP
  L0 --> EX["mkTiledRetileStreamify: full row/column extraction into row zero"]
  L0 --> BIG["mkAccumLogicalTile: external + PMU input"]
  L1 --> BIG
  BA["Dedicated big-accumulator ALU"] --> BIG
  L0 --> UN["mkUnaryMap"]
  UA["Dedicated unary ALU"] --> UN
  L0 --> BIN["mkBinaryMap"]
  L1 --> BIN
  BIA["Dedicated binary ALU"] --> BIN

  AOUT --> O0["Logical output 0 selection"]
  ROW --> O0
  COLAPP --> O0
  EX --> O0
  BIG --> O0
  UN --> O0
  BIN --> O0
  BIG --> O1["Logical output 1: send_to_pmu"]
  O0 --> OUTMAP["Physical output mapping + passthrough arbitration"]
  O1 --> OUTMAP
  FI --> PASS["Existing unclaimed-traffic passthrough"]
  PASS --> OUTMAP
  OUTMAP --> FO["4 physical CU output FIFOs"]
  CFG -.-> OUTMAP
  OUTMAP -. "enqueue acknowledgement to selected producer" .-> AOUT
  OUTMAP -. "ack" .-> ROW
  OUTMAP -. "ack" .-> COLAPP
  OUTMAP -. "ack" .-> EX
  OUTMAP -. "ack" .-> BIG
  OUTMAP -. "ack" .-> UN
  OUTMAP -. "ack" .-> BIN
  AMUX -. "input accept" .-> CONSUME["OR accepts per logical input, map to physical dequeue"]
  ROW -.-> CONSUME
  COLAPP -.-> CONSUME
  EX -.-> CONSUME
  BIG -.-> CONSUME
  UN -.-> CONSUME
  BIN -.-> CONSUME
  CONSUME -.-> FI
```

The CU retains separate compute resources; this change does not claim a shared
CU ALU. Accum and AccumRetile select the same `mkAccum` instance and register;
packing bypasses the arithmetic ALU through its shift/OR path. Append operators
receive all three logical inputs and store only narrow progress/index state.
Four ALU instances remain to respect Bluespec method-port constraints.
