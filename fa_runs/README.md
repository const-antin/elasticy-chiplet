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

Fixtures using `SelectGen` read real data files (`N.hex`) from the working directory;
a missing one aborts the run with `SELECTGEN: cannot open N.hex`. `*.hex` is
gitignored, so the sweep's only such input, `4.hex`, is force-added to keep these
fixtures reproducible from a clean checkout.

## Results

Before and after the two fixes described below. All 9 fixtures now drain.

| Fixture | Before | After | Cycles | End-token acks |
|---|---|---|---|---|
| tc1 | drained | drained | 2667 | 5 |
| tc2 | drained | drained | 2669 | 5 |
| tc4 | drained | drained | 2693 | 5 |
| tc6 | drained | drained | 2657 | 5 |
| tc8 | drained | drained | 2703 | 5 |
| tc12 | drained | drained | 2796 | 5 |
| tc1024 | drained | drained | 26074 | 5 |
| multiinv | deadlock @ 6744 | **drained** | 2797 | 5 |
| multictx_s4 | deadlock @ 7101 | **drained** | 3139 | 5 |

The seven single-invocation fixtures are unchanged to within a few cycles, which is
the regression signal that matters: the new absolute test reproduces the old
behaviour exactly on streams that close only once.

`multictx_s4` now completes at 3139 cycles with all 5 end tokens acked. Its
remaining `AW_STUCK` traces all report `in0_ne=0` (writer idle, waiting for data)
and there are **zero** `AW_STUCK_HEAD` lines, i.e. no message ever sits at a
blocked port head — the surplus tile is gone rather than merely late.

The two original failures were **two different bugs at two different sites**, not one
shared root cause. What separated them from the seven passes is the
invocation/context count, and nothing else: every passing fixture has
`Counter max: 1` and `num_contexts: 1`, so none of them exercises a repeated or
interleaved Scan at all. `multiinv` has `max: 2` with 1 context; `multictx_s4` has
`max: 4` with 4 contexts.

| Fixture | Stuck stream | Fed by | Cause |
|---|---|---|---|
| multictx_s4 | 7 | the `TakeLast` tap | `TakeLast` judged boundaries on `st` — operator fix |
| multiinv | 5 and 6 | the `Select` output broadcast | selector trip counts exceeded the reader length — fixture fix |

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

## How both deadlocks present

In both cases a producer emits **more tiles than the consuming `AW_Linear`'s
`tensor_shape` declares**, and the surplus tile permanently plugs that writer's
input port with the trailing end token stranded behind it:

1. The writer consumes exactly its declared tiles and latches `doneWriting`.
2. `rule compute` is guarded on `!doneWriting`, so it is now permanently disabled.
3. A surplus valid `Tag_Data`/`Tag_Tile` arrives. Nothing consumes it, so nothing
   pulses `input_used`, so `recv_data.accept()` never asserts.
4. That tile head-of-line blocks the port. The end token, already delivered as far
   as `filtered_port0_fifo`, can never reach the unit.
5. `all_outputs_end_token_dequeued()` stays false, the group never reports done,
   and the fabric watchdog trips.

Deliberately *not* adding a surplus-drain to `mkAW_Linear`: that would hide the
producer bug and silently discard real output in runs that happen not to deadlock.

## Root cause of multictx_s4: TakeLast judged boundaries on `st`

The stuck unit is `config_14` at placement (5,0). Its `tensor_shape (1,2,2)` gives
`totalNeeded = 4`, and **4 is correct** — this is the `TakeLast` tap, which reduces
the Scan's 12 output tiles to the final logical tile. (An earlier revision of this
file called the shape wrong by comparing it against its `(3,2,2)` siblings, which
carry the unreduced stream. That claim was wrong and is retracted.)

The bug was in `TakeLast` itself. It used to hold each tile and emit it when the
successor arrived with a strictly smaller `st`, on the theory that a drop in `st`
marks an invocation close. `st` counts how many innermost **physical** dimensions
roll over together, so for this fixture's downtiled `out_shape (1,3,2,2)` the 12
tiles carry:

```
step 0:  (st 0, t_st 0)  (1, 0)  (0, 0)  (2, 0)
step 1:  (st 0, t_st 0)  (1, 0)  (0, 0)  (2, 0)
step 2:  (st 0, t_st 2)  (1, 2)  (0, 2)  (4, 2)
```

Each step is one 2x2 logical tile delivered as 4 physical sub-tiles, one control
context each. So `st` drops *inside* every step, and the lookahead read those
interior drops as six invocation closes, emitting 6 tiles where the writer declared
4. The 5th of those is what plugs the port — and the recorded stuck head is exactly
it, the `st=1` sub-tile of the final `t_st=2` group:

```
ETTRACE IO3M_FWD_P0 loc=(5,0) EndToken -> filtered_port0     <- token arrives
(no matching IO3M_FWD line)                                  <- never forwarded on
ETTRACE IO3M_FIFOS loc=(5,0) fic0_ne=0 filt0_ne=1 in0_ne=1 int00_ne=1
ETTRACE AW_STUCK unit=0 in0_ne=1 grant=1 wr_bp=0 sel0_valid=1
ETTRACE AW_STUCK_HEAD unit=0 ChannelMessage { body: tagged Tag_Data
    <tagged Tag_Tile 'h...93, 1, 2>, id: ... StreamID { id: 7 ... } }
```

`TakeLast` now tests `t_st >= rank` instead, with `rank` a static config field.
`t_st` closes logical levels only, so it is constant across a logical tile's
sub-tiles (the `t_st 2` column above) and selects all four of them — which is
required, since each sub-tile is an independent loop carry. Because `t_st` excludes
the dims downtiling appends, the rank needs no downtiling correction either, unlike
`Promote`'s. The held register is gone entirely: the alternative that keeps
per-invocation emission working under interleaving would have to hold one tile per
context, and a `Tile` is 256 bits with `MAX_SCAN_CONTEXTS` at 64.

The same change is mirrored in dfsim (`hwsim-df/operators/take_last.rs`) and rustsim
(`Cfg::TakeLast`), each with a regression test built from the table above.

## Root cause of multiinv: selector trip counts exceeded the reader length

`multiinv` was a **different** bug, in the fixture's own input data rather than in any
operator. Both `Select` and `TakeLast` are exonerated.

`config_3`/`config_4` are each `SelectGen` + `Counter{max: 2}` + `Select` +
`Broadcast`, and the broadcast's second leg feeds the stuck writers (IO streams 5
and 6) straight from the `Select` output — not through `TakeLast`, which instead
feeds the `DIV` into stream 7. `SelectGen`'s `tensor_shape (2,)` makes it read the
first 2 entries of its data file as per-invocation trip counts. It used to point at
the shared `2.hex`, whose first entries are `0xc` and `0xd`:

```
$ head -2 2.hex
0000000000000000000000000000000c     <- invocation 0: 12 steps
0000000000000000000000000000000d     <- invocation 1: 13 steps
```

But each `AR_Linear` supplies only **12 tiles total**. So invocation 0 alone consumes
the entire input stream and exactly fills the 12-tile writers, which latch
`doneWriting`. `Select` then opens invocation 1 and emits its init value as a 13th
tile, which nothing can consume, and it head-of-line blocks the port with the end
token behind it. Invocation 1's fold then starves for reader data, which is why
`sched_compute` and `sched_pmu` also report unfinished here (in `multictx_s4` only
`sched_io` did).

The blocking head identifies itself as that init on all three fields — `data
0x0000`, `st=1`, `t_st=0` against `Select`'s configured `init_data: 16'h0000`,
`init_st: 1`, `init_t_st: 0`. It cannot be a fold result: `mkAR_Linear` synthesizes
an incrementing counter tile and the stub ALU adds, so no fold lands on zero.

`2.hex` could not simply be edited: `LinearLayer.bsv` has three `SelectGen`s reading
`1.hex`/`2.hex`/`3.hex` for 32 entries each, so those bytes are live data for another
program. (The cascade's *readers* also name `file_path_id` 1 and 2, but `mkAR_Linear`
synthesizes and never opens the file, so `SelectGen` is the only real consumer.)

The fix is a selector file of `multiinv`'s own: the three `SelectGen`s now use
`file_path_id: 4`, and `4.hex` holds a trip count of 6 in every entry, so 2
invocations of 6 steps consume the readers' 12 tiles exactly. That is self-consistent
with all three declared shapes — readers 12, `Select`-fed writers 12, `TakeLast`-fed
writer 1 — whereas 12 and 13 would need 25-tile readers and writers. All 64 entries
carry the same count because `SelectGenHelper64` always loads 64 lines, so the file
stays valid if the fixture's `Counter max` is ever raised.

With that, `multiinv` **drains at cycle 2797** with all 5 end tokens acked and zero
`AW_STUCK_HEAD` traces.

`TakeLast` is not implicated here even though `multiinv` is a multi-invocation
fixture: its tap stream is flat (`out_shape (12,1,1)`), so `t_st` reaches 1 only on
the last tile and the rank test emits exactly the 1 tile stream 7 declares — which
is also what the old `st` lookahead did, a flat stream having no `st` drops to
misread. `multictx_s4` has no `SelectGen` at all, so it never read `2.hex`.

### Theories ruled out along the way

- **Off-chip write credit.** `aw_linear.recv_data.datain` is gated on `oc_wr_grant`,
  which looked like a circular dependency against `offchip_write_credit_wanted`.
  Disproven: the arbiter grants ~every cycle through the deadlock window
  (`wr_grants` 73 -> 1051 -> 2075 -> 3099 -> 4123 per 1024-cycle sample) and the
  stuck unit reports `grant=1`.
- **An unconsumable non-data tag at the port.** Disproven: the blocking head is an
  ordinary valid `Tag_Data`/`Tag_Tile`.
- **A wrong `tensor_shape` on the `multictx_s4` writer.** Disproven: 4 is the
  correct reduced count; the producer was over-emitting.
- **One shared root cause for both deadlocks.** Disproven: the two stuck sites sit
  on different taps of the broadcast and block on different kinds of tile.
- **Interconnect backpressure.** Disproven: a flow-balance tally over both FA logs
  finds 0 stuck flows and 0 trapped flits, so the consumer is plugged rather than
  the fabric. (This is what distinguishes these from the `rs1_crash` deadlock of
  issue #15, where flits were visibly trapped in the interconnect.)

## Do multiple scan contexts actually hide the loop recurrence?

Yes. Measured on compiled `tc=1024` cascades whose *logical* state tile grows while
the hardware tile stays at 4, so the context count comes from the program rather
than from shrinking the fabric (`test/fa_cascade_tc1024_state{8x8,16x16}`,
generated by `step_tl/tests/gen_flash_attention_bigtile_cascade.py`).

| state | fold | contexts | loop tiles | loop II | in flight | total cycles |
|-------|------|----------|-----------:|--------:|----------:|-------------:|
| 4x4 (`tc1024_manual`) | 1 | 1  |  1,024 | 23 | 1.0 | ~26,000 |
| 8x8                   | 2 | 4  |  4,096 |  2 | 11.5 |  28,011 |
| 16x16                 | 4 | 16 | 16,384 |  4 |  5.8 |  80,306 |

The single-context loop runs at II 23, which `loop_breakdown.py` accounts for as
5 transit + 6 in-unit + 5 transit + 7 in-unit. With contexts the same loop turns
over every 2-4 cycles, i.e. 6-12 iterations resident at once, so the recurrence is
fully hidden and is no longer the limit.

What limits these runs instead is the `pv = exp_term @ v` matmul, and it is not
subtle: both of its operand edges land on a *single* MMU at II 1 for the entire
run (`(6,1)->(5,3)` and `(6,3)->(5,3)`, n=65,536 each on 16x16). The whole matmul
is serialized onto one unit at one tile-matmul per cycle. Since a `TxT` state needs
`fold^3` tile-matmuls per step but only `fold^2` loop emissions, that MMU imposes

    loop II  =  matmul ops per emission  =  fold

which is exactly the measured II at both sizes (fold 2 -> II 2, fold 4 -> II 4), and
the tile counts hit `1024*fold^2` and `1024*fold^3` on the nose. So total runtime
here tracks `fold^3`, not the loop.

Two consequences. Growing the state tile is not a clean knob for context scaling in
*this* graph, because it raises matmul work faster than context count; the isolating
experiment is the cascade with an elementwise `pv` (upstream `step_tl` uses `Mul()`
rather than `Matmul()`), which would leave contexts as the only variable and should
drive II toward 1. And the unparallelized matmul placement is worth pursuing on its
own -- 16 MMUs were available and one did all the work.

20x20 (25 contexts) was generated and compiled but deliberately not run: at fold 5
the model puts it at II 5 and ~128,000 cycles (~30 min) with no new information.
