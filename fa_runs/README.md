# Flash attention cascade — Bluesim structural sweep

First hardware-level (Bluesim) validation of the flash attention cascade under the
trailing `Tag_EndToken` semantics.

## Running it

The fabric binary is **fixture-independent**: it is built once (~40 min) and then
replays whichever instruction stream is on disk. Each fixture is ~50 s after that.

```
# stage 1 -- encode a fixture's instruction stream to ./instructions.hex
make TOPFILE=test/<fixture>/PackedConfigs.bsv TOPMODULE=mkPackedConfigsSmoke b_all

# stage 2 -- replay it on the fabric
./build/bin/mkModernHeteroSystemTest_b_sim
```

`sweep.sh` automates both stages over all cascade fixtures.

Fixtures using `SelectGen` read real data files (`1.hex`, `2.hex`, ...) from the
working directory; a missing one aborts the run with `SELECTGEN: cannot open N.hex`.

## Results

| Fixture | Result | Cycles | End-token acks |
|---|---|---|---|
| tc1 | drained | 2663 | 5 |
| tc2 | drained | 2664 | 5 |
| tc4 | drained | 2629 | 5 |
| tc6 | drained | 2675 | 5 |
| tc8 | drained | 2721 | 5 |
| tc12 | drained | 2813 | 5 |
| tc1024 | drained | 26089 | 5 |
| multiinv | deadlock @ 6744 | - | 2 |
| multictx_s4 | deadlock @ 7101 | - | 4 |

The whole Tc sweep drains cleanly with every end token acked and no watchdog trip.
Both remaining failures are deterministic and share one root cause.

## Scope: Bluesim cannot check numerics

Bluesim validates *structure* only — draining, end-token propagation, tile and
stop-token counts. It cannot check values, because:

- `mkALU` is a stub: `compute_unary` returns its input and `compute_binary` always
  adds, ignoring the opcode. So `MUL_BF16` in the matmul unit performs addition.
- `mkAR_Linear` synthesizes an incrementing counter tile rather than reading its file.
- `AR_Dynamic`, `KvCacheRead` and `AR_Random` emit a constant `mkHelloIOTile()`.
- The cascade fixtures' `AW_Linear` writers use `file_path_id` 20/21/22, which
  `pathForId` does not map, so no output file is produced.

Numeric coverage therefore stays in dfsim and rustsim.

## Root cause of the two deadlocks

A producer emits **more tiles than the consuming `AW_Linear`'s `tensor_shape`
declares**, and the surplus tile permanently plugs that writer's input port with
the trailing end token stranded behind it.

In `multictx_s4` the stuck unit is `config_14` at placement (5,0), whose
`tensor_shape (1,2,2)` gives `totalNeeded = 4`. Its two siblings are `(3,2,2)` = 12
tiles and both complete. Sequence of events:

1. The writer consumes exactly its 4 tiles and latches `doneWriting`.
2. `rule compute` is guarded on `!doneWriting`, so it is now permanently disabled.
3. A 5th valid `Tag_Data`/`Tag_Tile` arrives (`st=1`, continuing the same 1,2,1,2
   pattern as the first four). Nothing consumes it, so nothing pulses `input_used`,
   so `recv_data.accept()` never asserts.
4. That tile head-of-line blocks the port. The end token, already delivered as far
   as `filtered_port0_fifo`, can never reach the unit.
5. `all_outputs_end_token_dequeued()` stays false, the group never reports done,
   and the fabric watchdog trips.

Instrumented evidence at the stuck group (`ETTRACE`, gated by `ifndef SYNTHESIS`):

```
ETTRACE IO3M_FWD_P0 loc=(5,0) EndToken -> filtered_port0     <- token arrives
(no matching IO3M_FWD line)                                  <- never forwarded on
ETTRACE IO3M_FIFOS loc=(5,0) fic0_ne=0 filt0_ne=1 in0_ne=1 int00_ne=1
ETTRACE AW_STUCK unit=0 in0_ne=1 grant=1 wr_bp=0 sel0_valid=1
ETTRACE AW_STUCK_HEAD unit=0 ChannelMessage { body: tagged Tag_Data
    <tagged Tag_Tile 'h...93, 1, 2>, id: ... StreamID { id: 7 ... } }
```

The fix belongs in whatever generates the cascade config: a writer should never be
sent more tiles than its `tensor_shape` accounts for. A wrong shape also means the
writer silently drops real output in runs that happen not to deadlock. Deliberately
*not* adding a surplus-drain to `mkAW_Linear` — that would hide the producer bug.

### Two theories ruled out along the way

- **Off-chip write credit.** `aw_linear.recv_data.datain` is gated on `oc_wr_grant`,
  which looked like a circular dependency against `offchip_write_credit_wanted`.
  Disproven: the arbiter grants ~every cycle through the deadlock window
  (`wr_grants` 73 -> 1051 -> 2075 -> 3099 -> 4123 per 1024-cycle sample) and the
  stuck unit reports `grant=1`.
- **An unconsumable non-data tag at the port.** Disproven: the blocking head is an
  ordinary valid `Tag_Data`/`Tag_Tile`.
