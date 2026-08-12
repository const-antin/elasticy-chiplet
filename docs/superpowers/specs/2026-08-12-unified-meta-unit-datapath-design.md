# Unified Meta-Unit datapath: one generic, single-cycle-processor-style core replacing 28 of the unit's 29 operator instantiations

## Motivation

`mkReconfigurableMetaUnit` (`elasticy/src/SCU/elements/ReconfigurableMetaUnit.bsv`) implements one
reconfigurable node by instantiating all 29 stream-manipulation operators from
`elasticy/src/SCU/Operators/` side by side (`mkBroadcast`, `mkCounter`, `mkPartition`, `mkReassemble`,
`mkSelect`, ...), then muxing every physical port to whichever operator's `recv`/`send` interfaces are
"active" this phase via `input_selector`/`output_selector`, decoded from a 29-way
`ReconfigurableMetaUnitConfig` tagged union. Only one operator is ever active per phase — the other 28
sit idle — but every operator's hardware exists in silicon regardless. `findOutput`, `deq_from`, and
`set_new_config`'s dispatch are giant hand-written `if`/`else` cascades naming every operator
individually, which is what makes the unit hard to extend (a new operator means a new `.bsv` module
*and* an edit to every cascade in this file).

This spec designs `mkUnifiedMetaUnit`: a single generic datapath, structured like a single-cycle
processor (decode → operand read → execute → writeback), that implements every one of those 28
operators' behavior purely through a resident configuration word ("microcode") it decodes combinationally
every cycle. No operator is named anywhere in the RTL. The motivation is threefold: area (28 modules'
worth of silicon collapses to one), maintainability (no more per-operator hand-wired cascades), and
extensibility (a new stream-manipulation behavior is a new microcode value, not new RTL, provided it
fits the primitive set below).

This was prompted by `elasticy/src/SCU/Operators/UnifiedMeta.bsv`, an existing unimplemented stub
sketching exactly this idea (a register file, an ALU, and an empty `fire` rule) — this spec is that
stub's design, worked out to completion.

## Scope

**In scope:** the 28 stream-manipulation operators currently instantiated inside
`mkReconfigurableMetaUnit`, *except* `AccumRetile` (see Non-goals): `Broadcast`, `HwSimCounter`,
`ExpandRef`, `Flatten`, `Partition`, `Printer`, `Promote`, `PromoteOuter`, `Reassemble`, `RepeatStatic`,
`RepeatRef`, `Reshape`, `Rotate`, `TiledReshape`, `TiledRetileStreamify`, `ParallelSync`, `Parallelize`,
`Deparallelize`, `Threshold`, `EagerMerge`, `FilterLastTile`, `StepParallelize`, `StepDeparallelize`,
`RowWiseAppend`, `ColWiseAppend`, `Select`, `Filter`, `TakeLast`.

**Interface contract:** `mkUnifiedMetaUnit` implements the existing `ReconfigurableMetaUnit_IFC`
verbatim — same `Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))` input/output ports, same
`set_new_config`/`all_outputs_end_token_dequeued` methods, one token processed per port per cycle, no
new internal buffering beyond what's specified below. It is a drop-in alternative to
`mkReconfigurableMetaUnit`; nothing upstream or downstream of this module changes.

## Non-goals (explicitly out of scope)

- **The arithmetic compute unit.** `UnaryMap`, `BinaryMap`, `Accum`, `AccumBigTile`, `GemmNode`, `Scan`
  live in a separate `ReconfigurableComputeUnit` with its own config union
  (`ReconfigurableComputeUnitConfig`) and are untouched by this design.
- **`AccumRetile`.** Its shift-OR tile-packing accumulator is a genuine multi-input reduction (not a
  duplicate of any live token), fundamentally arithmetic rather than stream-shape manipulation. Rather
  than special-case a wide accumulator register into this datapath for one operator, it moves to a
  future compute-unit design. `mkUnifiedMetaUnit` does not implement `retile`.
- **Compiler-side config emission.** The Rust/hwsim codegen that currently emits
  `ReconfigurableMetaUnitConfig` values (e.g. `hwsim/src/hwsim/elasticy/operators/*.rs`,
  `packed_codegen`) would need a follow-on change to emit `UnifiedMetaMicrocode` instead. Not designed
  here.
- **The 29 individual operator `.bsv` modules and their other call sites.** `Broadcast.bsv` and friends
  are used directly in several places outside `ReconfigurableMetaUnit` (test programs like
  `BroadcastWithPrinter.bsv`, `System/Synth/SynthResponseBroadcast.bsv`, etc.). Those files and call
  sites are untouched; `mkUnifiedMetaUnit` is a new, additional implementation of the
  `ReconfigurableMetaUnit_IFC` assembly, not a replacement for the operator library.
- **A known behavioral difference, accepted as a tradeoff:** `Parallelize`/`StepParallelize` currently
  hold one buffered flit per output lane, decoupling round-robin injection from per-lane drain rate. The
  unified datapath has no such buffer (see "Background" point 4 below) — it relies solely on withholding
  `accept` on the single physical input, so a backed-up lane stalls the whole distributor for that turn
  rather than being masked by a prefetch buffer. This is a deliberate area/throughput tradeoff, and it
  makes these two operators consistent with every other operator's "no internal FIFOs" discipline (they
  were the only two operators with an internal buffer in the first place).

## Background: why a flat, generic datapath is feasible

A research pass over all 29 operators' actual BSV source (state, per-cycle combinational logic, config
fields) found a small, recurring set of primitives underneath the apparent diversity:

1. A **compare-to-bound-then-transform** shape covers well over half the operators: `out = cmp(lhs,
   bound) ? f_true(lhs) : f_false(lhs)`, where `lhs` is a `StopToken`/`EndToken`/`TileSt` field, a
   register, or an operand's data payload; `f_{true,false}` is one of {`lhs+δ`, `0`, `lhs` unchanged,
   `bound`}. This is `Flatten`/`Promote`'s stop-token rewrite, `RepeatStatic`/`HwSimCounter`'s
   down/up-counters, `Threshold`'s boundary detection, `StepDeparallelize`'s clamp, and more.
2. A **bitmask fan-out/fan-in with barrier-accept and priority-encoding** covers `Broadcast`,
   `Partition`, `Reassemble`, `ParallelSync`.
3. A **lane arbiter** (priority-encode-lowest-active / round-robin / round-robin-with-lock) covers
   `Rotate`, `Deparallelize`, `Parallelize`, `StepParallelize`, `StepDeparallelize`, `EagerMerge`,
   `PromoteOuter`.
4. **Holding a token across cycles never requires dedicated storage** — every operator that needs to
   "hold and replay" (`RepeatStatic`, `ExpandRef`, `RepeatRef`, `TiledRetileStreamify`, `Reassemble`'s
   locked-port drain) does so by simply not asserting `accept` on that physical input; the input FIFO's
   head keeps presenting the same token combinationally. This is already the codebase's stated design
   philosophy (`Operators/README.md`: "No internal FIFOs... state updates gated on downstream ack").
5. Two operators (`Select`, `EagerMerge`) and two more (`Reshape`, `TiledReshape`) are qualitatively more
   stateful — closer to a tiny 2-4-phase microcontroller than a single combinational transform. They
   still decompose into the primitives above, just *chained* (check one condition, then another) rather
   than flat — no operator required an escape hatch naming it specifically.

Only one operator (`AccumRetile`) needed a resource (a wide multi-input accumulator) that didn't fit
this set at all — which is exactly why it's excluded from scope above.

## Architecture

```
                        ┌─────────────────────────────────────────────┐
                        │   RESIDENT MICROCODE WORD  (from config)     │
                        │  routing • lane/arbiter/ALU opcodes •        │
                        │  immediates • mux-select fields •            │
                        │  register-init / write-back map              │
                        └────────────────────┬──────────────────────────┘
                                              │ read-only every cycle;
                                              │ changes only on set_new_config
   ┌──────────────────────────────────────────┼──────────────────────────────────────────┐
   │                                          ▼                                          │
   │      ┌──────────────┐          ┌──────────────────────┐                             │
Phys│─────►│   OPERAND    │─────────►│   DECODE              │                             │
Input│     │   CROSSBAR   │          │  (combinational;      │                             │
Ports│     │ (phys port i │          │   mux-selects can be   │                             │
[0..3]│    │  → operand   │          │   fed by lane/arbiter  │                             │
   │      │  slot j;     │          │   results, not just     │                             │
   │      │  NUM_PORTS=4)│          │   static config)        │                             │
   │      └──────────────┘          └──────────┬────────────┘                             │
   │                          ┌───────────────────┼───────────────────┐                     │
   │                          ▼                   ▼                   ▼                     │
   │                 ┌────────────────┐  ┌──────────────────┐ ┌────────────────┐           │
   │                 │  STREAM ALU    │  │   PAYLOAD ALU     │ │  PORT ARBITER  │           │
   │                 │ 2 independent  │  │ slice-extract /   │ │ priority-lsb / │           │
   │                 │ compare+select │  │ priority-encode-  │ │ round-robin /  │           │
   │                 │ lanes (A, B)   │  │ lsb / mask-test /  │ │ round-robin +  │           │
   │                 │                │  │ range-bucket-decode│ │ lock+unlock    │           │
   │                 └───────┬────────┘  └────────┬──────────┘ └───────┬────────┘           │
   │                         └──────────┬──────────┴──────────┬────────┘                    │
   │                                    ▼                     ▼                             │
   │                          ┌──────────────────┐  ┌──────────────────────┐                │
   │                          │  MASK REG BANK   │  │  SCALAR REG BANK      │                │
   │                          │  2 × 128b         │  │  8 × 16b: counters,   │                │
   │                          │  write gated on   │  │  phase, rr/lock,      │                │
   │                          │  downstream ack   │  │  ended-flags          │                │
   │                          └────────┬─────────┘  └───────────┬───────────┘                │
   │                                   └──── read back as operands next cycle ───────────────┘
   │                                              │
   │                          ┌────────────────────▼────────────────────┐
   │                          │   RESULT CROSSBAR — per output port,     │
Phys│◄─────────────────────────┤   independent mux per field: data /     │
Output│                        │   stop_token / end_token / tile_st,     │
Ports│                         │   + per-slot dynamic valid-condition +   │
[0..3]│                        │   barrier-accept reduction                │
   │                          └───────────────────────────────────────────┘
   └──────────────────────────────────────────────────────────────────────────
```

Mapped onto single-cycle-CPU stages: **Decode** = operand crossbar + static field extraction from the
resident microcode word (there is no real "fetch" — the same microcode is decoded every cycle until
`set_new_config` swaps it). **Register read / Execute** = the three functional units, reading operand
values and register-file state combinationally. **Memory/Writeback** = the result crossbar (the
"outside world" interaction, gated by backpressure) and the register write-back, which — matching every
existing operator's own invariant — only commits inside the same cycle a downstream `ack()` fires.

The `configured`/`reconfiguring`/`rg_outputs_end_token_acked` bookkeeping that exists 29 times today (once
per instantiated operator) becomes a single instance wrapping this whole datapath.

## Functional units

### Register file

Two banks, sized to the *maximum simultaneous* state any single operator needs (only one microcode is
ever resident at a time, so this is not a sum across operators):

- **Mask bank**: 2 registers, `Bit#(128)` each (matches the existing `Selector` type in
  `Parameters.bsv`). Used only when state must outlive the input that produced it — e.g. `Reassemble`'s
  `rg_mask`, consumed bit-by-bit over many cycles after its producing selector token is long gone.
- **Scalar bank**: 8 registers, `Bit#(16)` each. Counters, phase/mode bits, round-robin/lock state,
  ended-lane flags. (`Reassemble`, the heaviest user, needs ~5 of these simultaneously; most operators
  need 0-3. `Partition`'s `min_sel_idx`/`hold_rank` are read-only-per-phase and live as immediates, not
  registers — see below.)

Nothing wider exists. Read-only-per-phase values (ranks, thresholds, `num_repeats`, `chunk_size`,
`pad_value`, `par_factor`, `switch_cycles[]`, partition `[lo,hi]` bounds, merge offsets, and `Select`'s
literal `init_data`/`init_st`/`init_t_st` Tile immediate) live directly in the resident microcode word,
wired straight into the functional units — they never occupy a register.

A register's write source can be: a lane's computed value, the Payload ALU's result, the arbiter's
winner index, or **an operand's data field reinterpreted as a small integer** (needed to latch a
runtime value out of a token's payload — `FilterLastTile`'s replay count, `RowWiseAppend`/
`ColWiseAppend`'s splice index). Every write is gated on the same downstream-`ack()` condition the
existing operators already use.

### Stream ALU — two independent lanes

Each lane (A, B) is configured with:

```
lhs:    OperandField(slot, {ST, ET, TILE_ST, DATA_AS_INT}) | ScalarReg(idx)
bound:  Immediate(value) | Immediate(vector, indexed_by: arbiter_winner) | ScalarReg(idx)
cmp_op: LT | LE | EQ | GE | GT
delta:  Int#(5)                      -- widened from the earlier ±1 sketch to cover Reassemble's rg_st_add
```

produces `(cmp: Bool, value: <lhs width>)`, where `value = cmp ? action_true(lhs, bound, delta) :
action_false(lhs, bound, delta)` and each `action_{true,false}` is one of `{lhs+delta, 0 (reset), lhs
unchanged (passthrough), bound (clamp)}`.

`cmp` and `value` from either lane are available as generic inputs anywhere downstream: an output
field's source, a register's write value, an operand's dynamic accept/dequeue condition, or an
arbiter's advance/unlock signal. Two lanes are provisioned because several operators need two live
conditions at once (`Reshape`: "have we hit chunk_size" *and* "did upstream stop early"; `EagerMerge`:
round-robin advance *and* force-unlock). Consumers may also **chain** through both lanes — check lane
A's `cmp`, and only if false, fall through to lane B — covering 3-way branches like `RepeatRef`'s
`==rank` / `>rank` / `<rank` split.

### Payload ALU

Operates on an operand's `Data` payload or a mask register:

- `SLICE_EXTRACT(src, position, width)` — variable-position/width bit-slice out of a `Tile` (needed by
  `TiledRetileStreamify`'s column extraction).
- `PRIORITY_ENCODE_LSB(mask)` — index of the lowest set bit (needed by `Reassemble`/`Partition`'s
  selector-to-port decode).
- `MASK_TEST(mask, pattern)` — bit-test / small literal-mask synthesis (`Threshold`'s predicate,
  `EagerMerge`'s companion index encoding, `StepDeparallelize`'s "all lanes ended" reduction).
- `RANGE_BUCKET_DECODE(index, [lo,hi] pairs)` — a small bank of parallel range comparators mapping a
  global index to a local port number (`Reassemble`/`Partition`'s partition-boundary mapping). This
  feeds the *operand crossbar's read side*, not just an output — the same "mux-select computed by a
  functional unit" principle used throughout.

### Port Arbiter

Policies: `NONE`, `PRIORITY_LSB`, `ROUND_ROBIN`, `ROUND_ROBIN_LOCKED`. Inputs: an active-lane mask
(immediate or register-sourced, so it can track runtime ended-flags — `StepDeparallelize` skips ended
lanes), a round-robin state register, an optional lock register (`EagerMerge`'s locked-continuation),
and an unlock condition (typically a Stream ALU lane's `cmp`). Produces a winner index consumed by the
operand crossbar (which input wins arbitration — `EagerMerge`, `Deparallelize`, `StepDeparallelize`) or
the result crossbar (which output receives this token — `Rotate`, `Parallelize`, `StepParallelize`).

### Crossbars and dynamic result validity

The operand crossbar (`operand_port: Vector#(NUM_PORTS, Maybe#(PortIdx))`) and result crossbar
(`result_port: Vector#(NUM_PORTS, Maybe#(PortIdx))`) are structurally identical to today's
`input_selector`/`output_selector` — this part of the encoding doesn't change, it's just centralized
once instead of recomputed per operator tag in `decodeMetaUnitIndices`.

New relative to the earlier sketch: each result slot has a **static** "is this slot wired at all"
flag (`result_active`, config-immediate, used for barrier-accept membership) *and* an independent
**dynamic** valid condition (`ALWAYS | lane A.cmp | lane B.cmp`) governing whether that slot actually
presents a token *this cycle*. These are different things: `Broadcast`'s active outputs are wired and
valid every cycle (static suffices); `Threshold`'s predicate port and `EagerMerge`'s companion index
port are wired throughout the phase but only valid on some cycles (needs the dynamic condition);
`Filter`/`TakeLast` need it too, to implement "drop" (input still accepted, but no token sent).

Each output field — `data`, `stop_token`, `end_token`, `tile_st` — is muxed **independently** per result
slot, from a palette of `{0, 1, operand_k.<field>, lane A/B.value, a register, the Payload ALU result,
the arbiter winner, a small fixed Data-tag immediate (e.g. a bare `Tag_EndToken`)}`.

Barrier-accept: an operand is only dequeued once every result slot it feeds has committed (`ack`'d) this
cycle — generalizing `Broadcast`'s "wait for all active consumers" and `ParallelSync`'s two-way barrier.
`Partition` needs the subset variant: only the *selected* active outputs must ack, except on `EndToken`
where all active outputs (selected or not) receive something and must all ack.

Because independent per-port backpressure means required outputs can ack on different cycles, the
barrier mechanism itself carries one small piece of inherent state: a `NUM_PORTS`-bit "already committed
this operand" mask, set bit-by-bit as each required output acks and cleared when the barrier fully
closes (the operand dequeues). This is infrastructure belonging to the barrier-accept block itself —
like the front-matter skeleton's end-token-ack `CReg` below, it doesn't consume a named scalar register,
and every barrier-using operator (`Broadcast`, `Partition`, `ParallelSync`) gets it for free rather than
needing its own copy.

### Shared front-matter skeleton (one instance, not 29)

`configured` gate, `reconfiguring` freeze, `rg_outputs_end_token_acked` 2-port `CReg`. One addition: an
`end_ack_source` mode (`FROM_SENT_RESULT | FROM_OPERAND_REGARDLESS`) — `Filter`/`TakeLast` must count a
dropped token's end-token as consumed even though nothing was sent that cycle.

## Worked examples

**`Flatten`** (simplest — flat single-lane passthrough): Lane A `lhs=operand0.ST, bound=rank, cmp=GE`;
`true→delta(-1)`, `false→passthrough`. `out_st = LaneA.value`; data/`et`/`tile_st` passthrough. No
registers, no arbiter, unconditional accept.

**`RepeatStatic`** (counter + "hold via undequeued input"): Lane A `lhs=scalar[0] (count),
bound=num_repeats-1, cmp=GE`; `true→reset(0)`, `false→delta(+1)`, written back into `scalar[0]` on every
result ack. The same `cmp` bit gates the input's `accept` (only dequeue on the final copy) and selects
`out_st`/`out_et` between `0` (mid-replay) and operand passthrough (final copy). Data always passes
through the (undequeued-until-final) operand.

**`Reassemble`** (hardest case, validating the primitives stretch far enough): mask register holds the
pending selector bitmask. Lane A tracks "mask exhausted" (via the Payload ALU's `PRIORITY_ENCODE_LSB`
over the mask register, `bound=0`) to trigger a fresh selector fetch. Lane B tracks "locked operand hit
its stop boundary" (`lhs=operand[locked].ST, bound=rank, cmp=GE`) to release the lock. The Payload ALU's
`PRIORITY_ENCODE_LSB` result feeds `RANGE_BUCKET_DECODE` to turn the winning global bit index into a
local operand slot — driving the *operand crossbar's* read-side selection, not just an output mux.

## Complexity tiers across the full operator set

Rather than force every operator into one flat formula, operators split into two groups by how many
chained decisions they need — this is useful information for implementers, not a hardware distinction
(both groups use exactly the same primitives):

**Tier 1 — single lane (or two independent, unchained, lanes), flat `cmp ? true : false`:**
`Flatten`, `Promote`, `ExpandRef`, `RepeatStatic`, `HwSimCounter`, `Rotate`, `Deparallelize`,
`ParallelSync`, `Threshold`, `RowWiseAppend`, `TiledRetileStreamify`, `TakeLast`, `Broadcast`, `Printer`,
`ColWiseAppend` (15).

**Tier 2 — chained/nested decisions across both lanes plus register state:**
`Partition`, `Reassemble`, `PromoteOuter`, `RepeatRef`, `Reshape`, `TiledReshape`, `Parallelize`,
`EagerMerge`, `FilterLastTile`, `StepParallelize`, `StepDeparallelize`, `Select`, `Filter` (13).

## Full per-operator mapping

Legend: `slotN` = operand/result crossbar slot N (routing is config-driven, not fixed per operator —
these names are descriptive only). `sN` = scalar register N. `mN` = mask register N. `LaneA`/`LaneB` as
defined above.

### Tier 1

| Operator | Operands → Results | Lane A | Registers | Output | Accept/notes |
|---|---|---|---|---|---|
| `Flatten` | data | `lhs=op0.ST, bound=rank, GE; T:δ(-1) F:passthru` | — | `st=LaneA.value`; data/et/tst passthrough | always |
| `Promote` | data | `lhs=op0.ST, bound=rank, GE; T:δ(+1) F:passthru` | — | `st=LaneA.value`; rest passthrough | always |
| `ExpandRef` | data, ref → data | `lhs=op1(ref).ST, bound=expand_rank, GE` | — | data=op0.data (held); st/et/tst=op1.* | ref: always. data: `LaneA.cmp` |
| `RepeatStatic` | data | `lhs=s0, bound=num_repeats-1, GE; T:reset F:δ(+1)` | s0=count | data=op0.data (held); st/et = `LaneA.cmp ? op0.{st,et} : 0` | data: `LaneA.cmp` |
| `HwSimCounter` | (trigger) → data | `lhs=s0, bound=max-1, GE; T:reset F:δ(+1)` | s0=cur_idx | data=Tag_Scalar(s0 pre-update); st=0; et=`LaneA.cmp` | mints own id (`mint_own_id`); trigger consumed once per run if triggered mode |
| `Rotate` | data → 2 outs | — (arbiter only) | — | arbiter=`ROUND_ROBIN` over 2 result slots; winner gets full passthrough | data dequeued when winning slot acks |
| `Deparallelize` | N ins → data | `lhs=arbiter.winner, bound=last_lane_idx, EQ` | s0=rg_lane (rr state) | arbiter=`ROUND_ROBIN`; `st/et = LaneA.cmp ? op[winner].{st,et} : 0` | winner dequeued on result ack |
| `ParallelSync` | A,B → 2 outs | — | — | out0=(A.data, B.st, B.et, A.tst); out1=B.* passthrough | full 2-way barrier: both operands dequeued only when both outputs ack |
| `Threshold` | data → data,pred | `lhs=s0, bound=threshold, GE` (evaluated at boundary) | s0=cur_count | data-slot: always valid, passthrough. pred-slot: dynamic-valid on boundary; value=`LaneA.cmp` | count reset via a 2nd, independent boundary check (`op0.ST≥rank`) |
| `RowWiseAppend` | tensor, vector, index → data | `lhs=op0.ST, bound=row_rank, GE; T:δ(+1) F:passthru` (drives `row_counter` write-back into s2) | s0=have_index, s1=index_val, s2=row_counter | data = `row_counter==index_val ? op1(vector).data : op0(tensor).data`; st/et/tst = op0.* passthrough | index operand accepted opportunistically, independent of main cadence |
| `TiledRetileStreamify` | data (Tile, held) → data | `lhs=s0, bound=TILE_SIZE-1, GE; T:reset+dequeue F:δ(+1), no dequeue` | s0=col_idx | data=`PAYLOAD_ALU.SLICE_EXTRACT(op0.data, pos=s0*SCALAR_W, width=SCALAR_W)`; st=`op0.ST≥1 ? 2 : op0.ST` | `filter_mask`/`split_row` config fields unused (dead in original too) |
| `TakeLast` | data → data | `lhs=op0.ET, bound=1, EQ` | — | dynamic-valid = `LaneA.cmp`; passthrough when valid | dequeue always; `end_ack_source=FROM_OPERAND_REGARDLESS` |
| `Broadcast` | data → up to 3 outs | — | — | all active result slots get full passthrough | barrier-accept over `result_active`-masked slots |
| `Printer` | data → (none) | — | — | `result_active` all false → vacuous barrier | always accept; debug-only `$display` tap on the operand bus, not a first-class microcode op (simulation artifact, no synthesized behavior) |
| `ColWiseAppend` | tensor, vector, index → data | `lhs=s0, bound=num_cols-1, GE; T:reset F:δ(+1)` (drives col position) | s0=col_counter, s1=have_index, s2=index_val | data = `col_counter==index_val ? op1(vector).data : op0(tensor).data`; st/et/tst = op0.* passthrough | index operand accepted opportunistically, independent of main cadence |

### Tier 2

| Operator | Operands → Results | Decision structure | Registers | Notes |
|---|---|---|---|---|
| `Partition` | selector, data → up to 3 outs | LaneA: `op1(data).ST ≥ hold_rank` gates whether `m0` reloads from `op0(selector)` this cycle or holds. `PAYLOAD_ALU.MASK_TEST` computes `local_mask = (m0 >> shift_imm) & active_imm`. Per active slot i: valid if `local_mask[i]` OR (`op1.ET` — broadcast a bare-`Tag_EndToken` to unselected active slots) | m0=pending selector mask | subset barrier: only selected active slots must ack, except on ET where all active slots must ack |
| `Reassemble` | selector, up to 3 data → data | See "Worked examples" above: LaneA (mask-exhausted → refetch selector), LaneB (locked port boundary → release lock), `PRIORITY_ENCODE_LSB`+`RANGE_BUCKET_DECODE` (global bit → local operand slot) | m0=pending mask, s0=locked port idx, s1=st_add (or immediate), s2..s4=ended/done flags | most complex operator; 3-phase behavior falls out of the two lanes + mask register, no escape hatch needed |
| `PromoteOuter` | 2 stream copies → data | Arbiter `ROUND_ROBIN` (no lock) over the 2 operands selects which is "current" vs "peek" each cycle (this *is* the `delayed_input` toggle). LaneA: `lhs=op[peek].ET, bound=1, EQ` → promote current operand's `ST` (`δ(+1)`) vs passthrough. LaneB checks current operand's own `ET` for the simultaneous-dequeue-both case | s0 = arbiter rr state | relies on upstream Broadcast+Rotate topology (unchanged — external to this unit) |
| `RepeatRef` | data, ref → data | Chained: LaneA `op1(ref).ST == rank` → re-emit data, `st=0`, no dequeue. Else LaneB `op1(ref).ST > rank` → advance, `st=+1`, dequeue data. Else (`<rank`) → drop ref, no output this cycle | — | 3-way branch from 2 chained lanes; ref always dequeued |
| `Reshape` (split_dim=0) | data → data | LaneA `s0 (elem counter) ≥ chunk_size-1` → chunk boundary, reset counter, else `δ(+1)`. LaneB (chained, only checked when LaneA false) `op0.ET` → early-stop detected → latch `pad_remaining=chunk_size-1-s0` into s1, set `is_padding` sticky flag s2. While `s2` set: emit `pad_value` immediate as data each cycle, `s1` counts down via the same LaneA shape reused for the countdown (microcode is static per phase; the *role* of "count up to chunk_size" vs "count down pad_remaining" is selected by which write-back path `is_padding` gates, not a change to LaneA's config) | s0=elem counter, s1=pad_remaining, s2=is_padding | genuinely the most state-chained Tier-2 case; documented as register inventory + decision tree rather than one flat formula |
| `TiledReshape` | data → data | Same shape as `Reshape`, but the counter is a 3-nested odometer (row, col, chunk) instead of one linear counter, reusing 3 scalar registers; same `is_padding`-gated pad-drip structure walks the same odometer until the grid is filled | s0=count-in-chunk, s1=row, s2=col, s3=is_padding | |
| `Parallelize` | data → up to `par_factor` outs | Arbiter `ROUND_ROBIN` over `par_factor` active result slots picks the target lane each cycle (this *is* the `rg_i`/`rg_j` odometer). On real `op0.ET`: `rg_flushing` sticky flag makes the arbiter sweep every lane once more, emitting a bare end-token to each, dequeuing `op0` only on the last flush cycle | s0=rg_flushing, arbiter rr state | no per-lane hold buffer (see Non-goals) — flush now takes `par_factor` sequential cycles instead of being latency-hidden by a buffer; accepted tradeoff |
| `StepParallelize` | data → up to `par_factor` outs | Same as `Parallelize`, but the arbiter only advances lanes when `LaneA: s0 (hits) ≥ switch_cycles[arbiter.current], GE` — `switch_cycles` is an immediate array indexed by the arbiter's current winner | s0=hits (reset on advance) | |
| `StepDeparallelize` | N ins → data | Arbiter `ROUND_ROBIN`, active-mask sourced from `NOT(s_ended registers)` so ended lanes are skipped. Same dwell-count gate as `StepParallelize` (`s0 (hits) ≥ switch_cycles[winner]`). `st` clamped via LaneB `BOUND` action (`min(st,rank)`). Real `ET` only once `PAYLOAD_ALU.MASK_TEST` confirms all `s_ended` bits set | s0=hits, s1..s4=per-lane ended flags | |
| `EagerMerge` | 2 data (+2 optional selectors) → data, index | Arbiter `ROUND_ROBIN_LOCKED`: `arb_lock_reg` holds locked winner, `arb_rr_reg` holds rr state, active-mask = `NOT(ended flags)`. LaneA `lhs=op[locked].ST, bound=rank, GE` → release lock (unlock condition). Degenerate all-ended case detected via `PAYLOAD_ALU.MASK_TEST` on the ended-flags register, forcing a final combined end-token. `index`-slot dynamic-valid = "first token of a locked run" | s0=locked idx, s1=rr bit, s2-s3=ended flags, s4=any_data_output | second-hardest Tier-2 case alongside `Reassemble` |
| `FilterLastTile` | data → data | LaneA `lhs=s1 (emit_idx), bound=s0 (num_tokens, register bound) - 1, GE; T:reset F:δ(+1)` | s0=num_tokens (write-back sourced from `op0.data` reinterpreted as int — latched once), s1=emit_idx | `out.data = LaneA.cmp ? MARKER_LAST : MARKER_NOT_LAST` (small fixed immediates); real input dequeued only on `LaneA.cmp` |
| `Select` | trigger, ctr_max, feedback → data | Phase register `s2` (`AwaitingDiscard`/`ReadyForTrigger`) selects, via the mux network (not a separate control path — same "mux-select driven by register state" principle as everywhere else), whether the output data source is the config-literal `init_data` immediate (step 0) or the `feedback` operand passthrough (steps 1..max-1). LaneB `lhs=s0 (cur_idx), bound=max_idx (immediate or s1), GE` sets `s4 (truly_done)` sticky, which then gates the whole node's `configured` combinationally | s0=cur_idx, s1=max_idx (if mutable), s2=phase, s3=captured_trigger_et, s4=truly_done | only operator whose config carries a literal `Tile` value (`init_data`/`init_st`/`init_t_st`, all immediates per earlier decision, not registers); mints own id like `HwSimCounter` |
| `Filter` | data, ctr → data | LaneA `lhs=op1(ctr).DATA_AS_INT, bound=0, GT`. LaneB `lhs=op1.DATA_AS_INT, bound=tc-1, LT`. `keep = inclusive_imm ? LaneB.cmp : LaneA.cmp` | — | dynamic-valid = `keep`; both operands always advance regardless of `keep` (dropped tiles still consume input); `end_ack_source=FROM_OPERAND_REGARDLESS` |

## Verification strategy

The existing per-operator testbenches (`elasticy/test/SCU/Operators/*Test.bsv` and similar) are mostly
outdated and not a reliable oracle. Verification instead needs a **new unified test harness** built
specifically for `mkUnifiedMetaUnit`: for each of the 28 microcode configurations in the tables above,
drive representative token sequences (including edge cases per operator: empty streams, back-to-back
end-tokens, backpressure on every port combination) directly through the generic node's
`ReconfigurableMetaUnit_IFC`, and check output sequences against hand-computed expected behavior derived
from this spec's per-operator mapping (not from re-running the old individual modules, since those are
the thing being replaced and their tests aren't trusted as ground truth). This harness is new
implementation work, scoped into the follow-on plan, not designed further here.

## Open follow-on work (explicitly not part of this spec)

- Rust/hwsim codegen migration to emit `UnifiedMetaMicrocode` instead of `ReconfigurableMetaUnitConfig`.
- A future compute-unit design that gives `AccumRetile` (and any other wide-accumulator arithmetic
  operator) a proper home.
- The new unified test harness itself (verification strategy above defines *what* it must check, not
  its implementation).
