# Historical pull request: const-antin/elasticy #25

<pre>Replace MU operator bank with a shared bufferless datapath</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/25

Author: const-antin  
State: merged  
Created: 2026-09-10T05:28:26Z  
Updated: 2026-09-11T17:16:16Z  
Closed: 2026-09-11T17:16:16Z  
Merged: 2026-09-11T17:16:16Z

## Description

<pre>Replace the MU's bank of legacy operator instances and its input/output/acknowledgement fanout with one shared `mkUnifiedMeta` datapath. Payloads remain in the existing upstream FIFOs; only narrow counters, masks, context bits and acknowledgement state are stored inside the core. For example, Partition now routes fresh selectors and data at II=1 without an internal payload buffer.

## Hardware and configuration changes

- Introduce a typed 313-bit `MetaInstruction` bundle: flow, route, stop-token operation, predicate, flags, parameters and port bindings. BSV lowers legacy MU descriptors once during configuration; the streaming datapath does not retain legacy operator tags. Native instruction bundles are also accepted, with validation for unsupported compositions and port maps.
- Reuse one 677-bit `MetaState` plus partial-output-acknowledgement bits. Repeated/stalled payloads stay upstream. Generated counters and padding are combinational.
- Keep Counter, Select, Reshape and TiledReshape in MU. Move AccumRetile, RowWiseAppend, ColWiseAppend and RetileStreamify/extraction to CU.
- AccumRetile shares `mkAccum`'s existing accumulator register. It uses a shift/OR packing path; arithmetic accumulation continues through its ALU. Append operators remove index/seek bookkeeping bubbles without adding tile storage.
- Preserve metadata, reference ownership, IDs, End handling and partial acknowledgements in exercised cases. Add wrapper StreamID isolation, stable merge arbitration and overlapping Select discard/initialization.
- Retain standalone legacy MU modules as references/tests; production `ReconfigurableMetaUnit` instantiates none of them.

## Wiring

These are functional wiring diagrams, not pipeline stages. The CU still contains separate configured compute resources; only the MU legacy operator bank is replaced with one shared core.

### Shared MU: payload, control and acknowledgement paths

```mermaid
flowchart TB
  CFG["MU configuration"] --&gt; PM["Input/output port-map registers"]
  CFG --&gt; LOWER["MetaDecode + native-instruction validation"]
  LOWER --&gt; IR["313-bit MetaInstruction register"]
  PI["4 physical input FIFOs: existing storage"] --&gt; CLASS["StreamID and message-tag classification"]
  CLASS --&gt; MAP["4 logical input heads: input_bits DWires"]
  PM -.-&gt; MAP
  CLASS --&gt; BYPASS["Unclaimed traffic passthrough"]

  subgraph CORE["One mkUnifiedMeta — no payload registers or FIFOs"]
    MAP --&gt; HDR["metaHeader: st, t_st, ID, kind, low32, selector128"]
    MAP --&gt; FWD["Forward source candidates: payload wires only"]
    IR -.-&gt; CTRL["metaControl + metaComplexControl"]
    HDR --&gt; CTRL
    S["677-bit MetaState: 8 counters, selector mask, context bits, End/lock/phase, saved metadata"] --&gt; CTRL
    CTRL --&gt; RES["Per-output MetaResult: source lane, payload kind, generated bits, st/t_st/ID, reference action"]
    CTRL --&gt; TRANS["MetaDecision: offers, consume, next state, idle state/consume, terminal"]
    IR -.-&gt; FILL["Combinational scalar-to-tile fill"]
    RES --&gt; GEN["Generated low-bit index / selector or End"]
    FWD --&gt; MUX["4 metaRender output lanes: select input / fill / generated payload"]
    FILL --&gt; MUX
    GEN --&gt; MUX
    RES -.-&gt; EDIT["Per-lane header and reference-free-flag edits"]
    MUX --&gt; EDIT
    EDIT --&gt; OFFER["Offer only valid recipients not already acknowledged"]
    TRANS -.-&gt; OFFER
    TAKEN["4-bit partial-ack register"] -.-&gt; OFFER
    ACK["Current output ack bits"] --&gt; COMMIT["Commit when every offered recipient has accepted"]
    TAKEN --&gt; COMMIT
    TRANS --&gt; COMMIT
    COMMIT -.-&gt; TAKEN
    COMMIT -.-&gt; S
    COMMIT --&gt; POP["idle_consume OR committed consume mask"]
    COMMIT --&gt; DONE["Configured/completed bits; terminal completion"]
  end

  OFFER --&gt; OM["Logical-to-physical output mapping"]
  PM -.-&gt; OM
  OM --&gt; ARB["Existing output/passthrough arbitration"]
  BYPASS --&gt; ARB
  ARB --&gt; PO["4 physical output FIFOs: existing storage"]
  ARB -. "successful output enqueue" .-&gt; ACK
  POP --&gt; DEQ["Map logical consumption to physical input dequeue"]
  PM -.-&gt; DEQ
  ARB -. "passthrough accepted" .-&gt; DEQ
  DEQ -.-&gt; PI
```

### CU: migrated operators and existing arithmetic resources

```mermaid
flowchart TB
  CFG["CU configuration: selects one active operator and port maps"]
  FI["4 physical CU input FIFOs"] --&gt; DEMUX["Logical input mapping"]
  CFG -.-&gt; DEMUX
  DEMUX --&gt; L0["Logical input 0: primary / tensor"]
  DEMUX --&gt; L1["Logical input 1: operand B / patch vector / PMU return"]
  DEMUX --&gt; L2["Logical input 2: patch index"]

  subgraph ACC["One mkAccum instance"]
    AREG["Shared Maybe Tile accumulator register"] --&gt; ARITH["Arithmetic compute_binary"]
    AREG --&gt; PACK["Retile packing: acc OR shifted input"]
    ARITH --&gt; AMUX["retile_mode selects next accumulator"]
    PACK --&gt; AMUX
    AMUX --&gt; AREG
    AMUX --&gt; AOUT["Rank/capacity closure: result and metadata"]
    COL["Narrow column pointer"] -.-&gt; PACK
  end
  L0 --&gt; ARITH
  L0 --&gt; PACK
  AA["Dedicated accumulator ALU"] --&gt; ARITH
  CFG -.-&gt; AMUX

  L0 --&gt; ROW["mkRowWiseAppend: tensor / vector / index"]
  L1 --&gt; ROW
  L2 --&gt; ROW
  L0 --&gt; COLAPP["mkColWiseAppend: tensor / vector / index"]
  L1 --&gt; COLAPP
  L2 --&gt; COLAPP
  L0 --&gt; EX["mkTiledRetileStreamify: full row/column extraction into row zero"]
  L0 --&gt; BIG["mkAccumBigTile: external + PMU input"]
  L1 --&gt; BIG
  BA["Dedicated big-accumulator ALU"] --&gt; BIG
  L0 --&gt; UN["mkUnaryMap"]
  UA["Dedicated unary ALU"] --&gt; UN
  L0 --&gt; BIN["mkBinaryMap"]
  L1 --&gt; BIN
  BIA["Dedicated binary ALU"] --&gt; BIN

  AOUT --&gt; O0["Logical output 0 selection"]
  ROW --&gt; O0
  COLAPP --&gt; O0
  EX --&gt; O0
  BIG --&gt; O0
  UN --&gt; O0
  BIN --&gt; O0
  BIG --&gt; O1["Logical output 1: send_to_pmu"]
  O0 --&gt; OUTMAP["Physical output mapping + passthrough arbitration"]
  O1 --&gt; OUTMAP
  FI --&gt; PASS["Existing unclaimed-traffic passthrough"]
  PASS --&gt; OUTMAP
  OUTMAP --&gt; FO["4 physical CU output FIFOs"]
  CFG -.-&gt; OUTMAP
  OUTMAP -. "enqueue acknowledgement to selected producer" .-&gt; AOUT
  OUTMAP -. "ack" .-&gt; ROW
  OUTMAP -. "ack" .-&gt; COLAPP
  OUTMAP -. "ack" .-&gt; EX
  OUTMAP -. "ack" .-&gt; BIG
  OUTMAP -. "ack" .-&gt; UN
  OUTMAP -. "ack" .-&gt; BIN
  AMUX -. "input accept" .-&gt; CONSUME["OR accepts per logical input, map to physical dequeue"]
  ROW -.-&gt; CONSUME
  COLAPP -.-&gt; CONSUME
  EX -.-&gt; CONSUME
  BIG -.-&gt; CONSUME
  UN -.-&gt; CONSUME
  BIN -.-&gt; CONSUME
  CONSUME -.-&gt; FI
```

The [detailed wiring document](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-wiring.md) also shows Rust configuration/placement and maps every legacy MU operator to its shared controls. [Instruction encoding and architecture](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-datapath.md).

## Validation and fixes exposed by expanded coverage

**All 26 remaining legacy MU operator types now receive actual shared-core runtime stimulus.** All four migrated CU configuration types have actual CU-wrapper runtime tests.

- **38 positive Bluesim tops and 8 expected-error tops pass**, plus the structural audit requiring one shared MU core and no internal payload registers/FIFOs. Run `res/test_shared_meta.sh`.
- Added Printer/FilterLastTile execution, count/repeat/rank boundaries, inclusive Filter, Partition ranks 2/4 and high selector bits, factors 3/4 and unequal streams, input skew/starvation and asymmetric reference Ends.
- Added higher-dimension Reshape, End-triggered/no-pad grid reshape, multi-hot/multi-token/early-End Reassemble, external-selector merge, and larger/no-index Select contexts.
- CU tests now cover complete row/column extraction vectors, progression/wrap/reset, stalls, metadata, End and II=1; capacity-only retile closure; and larger/ragged append grids and bounds.
- **Rust-generated integration passes** with `res/test_generated_meta_cu.sh`: emit a complete 11-node `PackedConfigs.bsv`, compile the package/serializer, validate all migrated CU tags and both extraction axes, then run generated Counter → AccumRetile configs and routing through actual wrappers. Checks payloads, metadata, IDs, stalls and End. This is not a full chiplet/fabric scheduler run or concurrent execution of all 11 nodes.
- **33 focused Rust tests pass**, plus the explicitly invoked generated-config fixture (normally ignored).

The expanded tests exposed and fixed capacity-only retile stop-rank underflow, scalar-only extraction that ignored `split_row`, and a Rust/BSV physical packing-layout mismatch hidden by Rust's default tile width of one. Generic width-four Rust tests verify full vector extraction and packing layout. Malformed zero/unequal Select trip counts, missing required reshape padding and detectable append bounds now fail explicitly. Masked extraction is unused and has no mask/offset input in the CU interface; BSV and Rust reject it explicitly.

See the [per-node coverage matrix](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-test-coverage.md) for exact cases and contract limits. Finite tests are not exhaustive verification or a universal per-configuration II=1 proof. Logical append extents inside padded tiles are not encoded by the interfaces.

## Standalone Bluesim measurements

These measurements predate the coverage-driven fixes and were not rerun. Exact before/after source snapshots: `7c9e364` and implementation commit `eb564c2`. Identical standalone FIFO wrappers with externally visible runtime configuration retain the whole MU; no constant-config specialization.

| Measurement | Before | After | Change |
| --- | ---: | ---: | ---: |
| Unstripped Bluesim `.so` | 5,333,408 bytes | 850,144 bytes | 84.1% smaller |
| Approximate initial build elapsed | 60.7 s | 18.0 s | 3.4x shorter observed elapsed |
| Broadcast, 1,000,000 inputs | 31.52 s | 20.89 s | 1.51x faster |
| Simulated cycles | 1,000,004 | 1,000,004 | Identical |

BSC 2025.07, macOS arm64, repository-default C++ `-O0`, 16x16 tiles/4-bit scalars. Runtime is one timed sample per revision. Build durations are inferred from log timestamps and builds overlapped. Old Select heartbeat logging remains enabled; these are checked-in-revision measurements. The old Partition benchmark did not complete and is excluded. This MU-only comparison includes operators moved to CU; whole-fabric performance remains unmeasured. [Benchmark method and harness](https://github.com/const-antin/elasticy/blob/codex/shared-meta-datapath/docs/shared-meta-benchmark.md).

## Compatibility and integration

Companion PR: https://github.com/stanford-ppl/hwsim/pull/6 . It moves node classification, compute/meta configuration collection and both Bluespec emission paths to the new CU placement; Rust continues emitting legacy MU descriptors for BSV to lower. Existing generated programs/configuration binaries containing the moved MU tags must be regenerated.

33 focused Rust placement/configuration/emitter/scalar tests and the generated-config fixture pass. Broader Rust passes abort with SIGABRT and broader fabric tests retain an interconnect assertion failure; no clean whole-suite claim. Rust row/column append simulation remains explicitly unsupported as before. The approximately 1 GHz target has no synthesis/process/physical timing flow or timing-closure result.

This PR targets `codex/dam-bluesim-backend`, the exact hardware starting branch, so unrelated ancestor work is excluded from the diff. The paired hwsim change must be integrated with this hardware configuration migration.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T17:16:16Z — const-antin — merged

- 2026-09-11T17:16:16Z — const-antin — closed

## Raw data and patches

- [comments.json](comments.json)
- [commits.json](commits.json)
- [events.json](events.json)
- [files.json](files.json)
- [patch-provenance.json](patch-provenance.json)
- [pull.json](pull.json)
- [review-comments.json](review-comments.json)
- [reviews.json](reviews.json)
- [source.diff](source.diff)
- [source.patch](source.patch)


`source.diff` is a binary-capable, full-index merge-base-to-head diff. `source.patch` contains commit patches for the same range. `patch-provenance.json` records exact source SHAs. Original JSON preserves additional metadata.

## Detailed timeline

- 2026-09-10T05:07:54Z — Konstantin Hoßfeld — committed
- 2026-09-10T05:26:28Z — Konstantin Hoßfeld — committed
- 2026-09-10T05:29:57Z — const-antin — cross-referenced
- 2026-09-10T05:57:13Z — Konstantin Hoßfeld — committed
- 2026-09-10T15:26:58Z — const-antin — cross-referenced
- 2026-09-11T17:16:16Z — const-antin — merged
- 2026-09-11T17:16:16Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
