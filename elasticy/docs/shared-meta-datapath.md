# Shared meta datapath

The MU stores **no payloads**. The old operator instances are replaced by one
`mkUnifiedMeta`: narrow control chooses a source, output mask, metadata edits
and input consumption; one common payload path performs the transfer.

AccumRetile is now a CU mode of `mkAccum`, sharing its accumulator register.
RowWiseAppend, ColWiseAppend and RetileStreamify/extraction are CU operators.
Counter, Select, Reshape and TiledReshape remain in the MU: their generated
indices or scalar-filled tiles are constructed combinationally, not retained.

```mermaid
flowchart TB
    CFG["Legacy operator config or native MetaInstruction"] --> DEC["Configuration-time lowering"]
    DEC --> INS["Instruction register • narrow controls and parameters"]
    IN["4 existing upstream FIFO heads"] --> PAY["Common payload source selection / multicast"]
    IN --> HEAD["Header + narrow index / selector extraction"]
    HEAD --> CTL["Routing, predicates, counters, stream sequencing"]
    INS --> CTL
    STATE["8 narrow counters • selector mask • context/End/ack bits"] <--> CTL
    CTL --> GEN["Combinational index / scalar-fill generation"]
    GEN --> PAY
    CTL --> META["st / t_st / reference flag / ID edits"]
    PAY --> OUT["4 existing downstream FIFOs"]
    META --> OUT
    OUT --> ACK["Partial-ack mask and commit"]
    ACK --> STATE
    ACK --> POP["Per-input consume / retain"]
    POP --> IN
    CU["CU: Accum + retile packing, row/column patch, extraction"]
```

There are no tile registers, internal flit FIFOs, payload-holding pipeline
stages, or tile arithmetic in the MU. A stalled/repeated payload stays at its
upstream FIFO head. A multicast remembers which outputs accepted it using
bits. A selector or index may be consumed into narrow control state while its
associated data stays upstream.

The control packages deliberately do not import `Types`: their interfaces
cannot accept a `Tile`, `Data` or `ChannelMessage`. `MetaHeader` exposes only
validity/type bits, stop tokens, a 32-bit value, a 128-bit selector and an ID.
Only `UnifiedMeta.bsv` reads the full input payload and renders an output.

For full port wiring, CU resources and acknowledgement paths, see
[the detailed hardware graph](shared-meta-wiring.md).

## Instruction representation

`MetaInstructions.bsv` defines a fixed typed control bundle. This is not a
multi-cycle bytecode interpreter. The configured controls operate together on
each token; changing a routing counter or phase does not fetch an instruction
or introduce an acknowledgement-reset cycle.

| Field | Encoding | Purpose |
| --- | --- | --- |
| `flow` | 4-bit enum, 10 values | Transfer, counted source/repeat, reference-driven progression, chunk/grid padding, mask gathering, merge arbitration, context loop, marker source |
| `route` | 4-bit enum, 10 values | Single/multicast, alternating input/output, grid/step scatter, round-robin/step gather, pair, selector partition |
| `stop_op` | 2-bit enum | Copy, conditional promote, conditional flatten, clamp |
| `predicate` | 2-bit enum | Keep, logical-last test, paired index filter |
| `rank` | `StopToken` | Boundary/predicate threshold |
| Five flags | 5 bits | Triggered, dynamic count, inclusive filter, padding enabled, reference skip |
| `fill` | `Scalar` | Initial/padding scalar; broadcast only as combinational wires |
| `initial_st`, `initial_tst` | Stop-token widths | Independent initial metadata |
| `parameters` | 8 × 32 bits | Limits, dimensions, lane thresholds, selector ranges/offsets |
| `inputs`, `outputs` | 4 × `Maybe PortID` each | Logical-to-physical bindings |

With the checkout's 4-bit scalar, 4-bit stop tokens and four ports, the native
bundle is 313 bits. It uses Bluespec's derived `Bits` representation, not a
second manually maintained bit-offset table. `Tag_MetaInstruction` carries
this native bundle in the meta configuration union. `set_instruction` also
accepts it directly in a standalone core.

Legacy configurations remain supported. `MetaDecode.bsv` lowers each one to
the bundle once at configuration time. There is no legacy operator tag in
streaming state. hwsim emits the legacy descriptors and now places/emits the
migrated payload operators as CU configurations in both Bluespec codegen paths.

Composition is bounded by the implemented resources. Transfer routing,
filtering and stop-token editing compose; single-result sequencers support
multicast and final stop-token editing. Multi-result Merge/Select retain their
separate data/index outputs. `validMetaInstruction` rejects unsupported field
combinations and duplicate physical output bindings instead of ignoring them.
This is not an arbitrary general-purpose instruction set.

For example, the following is multicast plus conditional stop promotion,
without a dedicated operator implementation:

```bsv
MetaInstruction ins = defaultMetaInstruction;
ins.route = MetaMulticast;
ins.stop_op = MetaPromote;
ins.rank = 1;
ins.inputs[0] = tagged Valid 0;
ins.outputs[0] = tagged Valid 0;
ins.outputs[1] = tagged Valid 1;
dut.set_instruction(tagged Valid ins, sid);
```

## Shared state and operator coverage

One `MetaState` holds eight 32-bit control registers, a 128-bit selector mask,
256 context bits, four input-End bits, phase/lock bits and saved narrow
metadata (677 bits total in this configuration). The same registers are reused by mutually exclusive sequencers.
`MetaDecode.bsv` documents each parameter assignment; control source comments
document the register assignments. Counter limits and reference fields are
read narrowly; no full input tile is captured for them.

| Existing operators | Shared behavior |
| --- | --- |
| Broadcast, Rotate, ParallelHelper | Multicast or rotating output routing |
| Promote, Flatten | Conditional stop-token edit |
| PromoteOuter, ParallelSync | Alternating/joined input routing and header selection |
| Partition | Selector-window output mask, stop clamp, selector hold until boundary |
| Reassemble | Selector priority/range mapping, narrow mask and locked input |
| Parallelize, Deparallelize | Grid/round-robin lane recurrence |
| StepParallelize, StepDeparallelize | Boundary-hit counter and lane thresholds |
| Counter, FlatMapCounter | Narrow generated index and invocation count |
| RepeatStatic, RepeatRef, ExpandRef | Upstream retention and boundary-controlled consumption/free flag |
| Reshape, TiledReshape | Chunk/grid counters and combinational padding |
| EagerMerge | Stable arbitration plus optional selector/index join |
| Select | Context bits, narrow cursors/counts, initial fill and feedback routing |
| FilterLastTile | Narrow marker count and generated marker bits |
| Filter, TakeLast | Paired-index or logical-stop predicate; consume discarded tokens |
| Printer | Consume-only transaction and simulation trace |

Parallelizers forward immediately because their payload and output metadata
are already known on arrival. Their old held flits were emitted unchanged.
End is a separate token, so they need no payload lookahead or data flush.

A transaction commits after its required output recipients acknowledge,
including acknowledgements remembered from earlier cycles. A zero-recipient
transaction can consume input without output space. All acknowledgements in
one cycle permit a new transaction next cycle. Narrow independent End drains
and Select feedback discards can progress without waiting for an unrelated
output. A selected merge lane remains frozen under backpressure.

Reassemble can load a fresh selector, choose a lane and transfer its first
payload in the same cycle. Select can discard stale feedback and initialize
the next invocation concurrently when they use different input ports. Select's
linear index uses an incrementing counter instead of a per-token multiply;
grid scatter uses a wrapping lane counter instead of division/modulo.

The wrapper retains FIFO/passthrough arbitration and filters StreamID before
presenting a selected input to the core. Foreign data/End cannot modify the
configured operator or complete it prematurely.

## Validation and limits

Every remaining MU node now has shared-core runtime coverage, and all migrated
CU configurations have runtime tests. See the [per-node audit, negative tests
and remaining contract limits](shared-meta-test-coverage.md).

The shared Partition regression measures 64 data tokens plus End in 65 cycles
for both rank-zero selector changes every token and rank-one selectors held
for four-token blocks. With independent output stalls, it finishes in 165
cycles with no loss, duplicates or premature End. Tests include zero/all/sparse
masks, nonzero selector offset, metadata and changing source IDs.

Other dedicated tests cover native multicast/promotion composition, singleton
Reassemble II=1, Select singleton II=1, split data/index acknowledgements,
late feedback End, triggered/dynamic counters including zero counts, references
and repeat deallocation, routing, CU packing and foreign-stream passthrough.
Both CU append operators also emit 64 singleton matrices in 64 cycles with
a fresh index per cycle, and 64 tiles from multi-tile matrices in 64 cycles.
The expanded suite contains 38 positive and 8 expected-error Bluesim tops.
Run `res/test_shared_meta.sh` for these and the structural no-payload-storage
audit, and `res/test_generated_meta_cu.sh` for Rust-generated config integration.

The architectural target is approximately 1 GHz ASIC operation. There is no
process library or synthesis/place-and-route flow in this task. Bluesim II=1
and BSC schedules prove cycle behavior, not clock timing closure or measured
area savings.

The 33 focused Rust tests cover placement, configuration, emission and scalar
behavior, including generic width-four retile/extraction layout checks. From
the paired `hwsim` worktree, reproduce them with:

```sh
cargo test --offline --lib hwsim::passes::nodetype::
cargo test --offline --lib hwsim::passes::codegen_config::tests::
cargo test --offline --lib hwsim::passes::packed_codegen::tests::
cargo test --offline --lib hwsim::elasticy::elements::scalar::tests::
```

The broader Rust pass suite aborts with SIGABRT; the broader
fabric suite also has an interconnect assertion failure outside the changed
code. Neither broad suite is claimed clean.

The old standalone operators remain as references/tests; production MU code
instantiates none of them. Old generated programs that place the migrated
operators in MU slots must be regenerated with the updated hwsim codegen.
The Rust fabric simulator still explicitly rejects row/column append execution,
which was already unsupported before this migration. Its high-level MU model
is a semantic model, not a register-allocation specification for this BSV core.
