# FlashAttention on Elasticy — status and checklist

Living doc. Numbers here are measured on Bluesim unless marked otherwise.

## Reference numbers

**Masked FlashAttention decode layer RUNS (2026-08-25):**
```
Test complete at cycle 136,216   fatals 0   end tokens 219   log 352 MB
seed HWSIM_PLACER_SEED=20260825  phases 4 (unchanged)  groups 136 -> 140
graph 192 -> 200 nodes           config 180,235 -> 184,228 bytes
```

| run | cycles | seed | comparable? |
|---|---|---|---|
| naive | 40,663 / 40,183 / 34,896 | **unseeded** | no -- see [T10] |
| FA (unmasked) | 156,111 / 156,071 / 155,893 | **unseeded** | no |
| **FA (masked)** | **136,216** | 20260825 | to each other only |

**Do not read 136,216 vs 155,893 as a masking speedup.** Those runs used
different placements (the masked one is the first seeded run), and [T10] records
a case where placement alone moved naive by 13%. A real mask cost needs an
**unmasked FA run at the same seed** -- that is the missing measurement, and it
is cheap now that the seed is pinned.

The masked layer being *faster* than the unmasked one despite 8 extra nodes is
itself the tell that placement dominates here.


## Done and committed (`a202dd1` + submodule commits)

FlashAttention runs end-to-end in the decode layer. Five defects, each at the
node that actually failed:

1. `Sub(qkt, m_next)` stuck in strict-match — the provenance pass only handled
   `Scan` `prior` taps, not `next` taps
2. `st_from_input` silently dropped on the MMU path (`packed_codegen.rs`
   hardcoded both flags off) — a matmul's token choice was unrepresentable
3. **Root cause:** the `Scan` loop never emitted the logical level it adds
   (`T_ST.md` rule 2), so `TakeLast` saw `t_st >= 1` on all 20,328 tiles and
   reduced nothing. Fixed in `Select` (marks the level) + `BinaryMap` (takes
   `max` of both operands' `t_st` so the fold preserves it)
4. `TakeLast` rank 1 → 2
5. Self-inflicted: the `TakeLast` provenance rule over-applied to the
   post-attention residual `ADD`, starving the MLP path. Now matmul-only, with
   a hermetic regression test verified to fail when the guard is removed

Why the suite missed all of it: every cascade oracle runs a **single**
invocation, where "keep the last tile" and "keep every tile" are
indistinguishable; the multi-invocation ones hand-mark `t_st` with
`close_last_logical`. The decode layer is the first case that is both
multi-invocation (256) **and** fed by real reader-generated `t_st`.

## Validated, not yet committed

- [x] **32-way parallel heads** (`elasticy`) — `typedef 32 MAX_PARALLEL_HEADS`.
      Three independent bounds, each masking the next:
      | # | bound | symptom |
      |---|---|---|
      | 1 | `Vector#(8, VPStorageLoc)` (storage) | config rejected by validation |
      | 2 | `UInt#(4)` head counter (couldn't *count* to 16) | `Tiles: 0/256` |
      | 3 | `for (i = 0; i < 8)` (couldn't *populate* past 8) | B2L exactly 8 tiles, any `n` |
      All 4 unit tests pass (B2L n=16 256/256, n=32 1024/1024, both L2B).
      Cost ~1,516 flops/PMU. Naive unaffected.
- [x] **`storage_limit` parallel floor** (`hwsim`) — cleared 4 real validation errors
- [x] **II 2.5 → 1.997** (`abeeb3f` PMU half re-landed) — **safe on both layers**
      (naive 40,183 / FA 156,071, zero errors, o_proj still 128/128). The
      cycle-36,153 failure that forced the original revert does not reproduce.
- [x] Test watchdog scaled with tile count (was a flat 50k tuned on 64-tile cases)
- [x] `scripts/compile_layer_step23.py` — CompileLayer steps 2–3, was manual
- [x] **Merge verified**: II=**1997** on the merged tree (histogram `1=192,
      3=191` -- alternating 1,3, i.e. mean 2, not a uniform 2), with 32-head
      coexisting (`mkPMUParL2B_16x16_16heads` and `mkPMUParB2L_32x32_n32`
      both PASSED).

### Compile-pending (edited 2026-08-24, not yet built)
- [ ] **Logging value-test conversion**, 61 sites -- see [T8]. ~41% fewer log
      lines. PMU logging untouched.
- [ ] **PMU stall diagnostics reachable** -- see [T1]. `oom_stall_cycles`
      20000 -> 3000 (was above the 5000-cycle watchdog, so the OOM report
      could never print) plus a one-shot non-fatal `PMU[..] STALLED` dump.
- [ ] **Reverted**: the `logicalTileStop` exclude-zero-dims change, in both
      `ReconfigurableIOUnit.bsv` and `address_readers.rs`. Diagnosis was
      wrong -- see [T1].

## Open

### [T1] Full model deadlock — localized to one barrier refusing input

`DEADLOCK DETECTED at cycle 21243`. **No end token is ever received anywhere**
(verified not a logging artifact: `Reconfiguring input handshake`, from the same
`DEBUG_HANDSHAKEINPUT` macro, appears 76 times in the same log). Working layers
receive their first end token at cycle **~680**; the full model ran 30x past
that with zero. Most of the fabric goes idle at cycle **641**; real interconnect
traffic stops at **16,248**.

**The blocking unit: `PMU[1,7]` = sid 83, a release-on-end-token barrier.**
It ingested 25 tiles across **5 sets** and stopped, with **123 of 128 sets
free** and no space request outstanding (`in_flight=0`, `has_next_free=1`).
Its three feeders each released exactly **24** tiles, it consumed them, then
quit accepting. Since the fabric is **push**-driven (tokens feed back into the
PMU and it pushes data out until backpressure stops it -- consumers do not
request), a barrier that stops accepting backs up everything upstream.

Config of a barrier (all 9 identical in shape):
```
id: StreamID{ id:83, compute_type: ComputeType_PMU }   placement: (3,8)
rank: 15                evict_priority: Valid 15      storage_limit: 5
data_input_idx: 1       data_output_idx: 1
token_input_idx: 0      token_output_idx: 0       <- token self-loop to itself
repeat_cfg: { count: 0, rank: 15, promotes: False }
```

**Feeder group structure is exact.** The three rank=2 feeders each store 5,119
tiles with `st>=2` at positions **1023, 2047, 3071, 4095** -- a close every
**1024 tiles**, exactly local capacity (128 sets x 8 frames). Their st
distribution is `{0: 5080, 1: 35, 2: 4}`.

**`storage_limit` default is a hardcoded 5** (`codegen_config.rs:1083`,
`b.storage_limit.unwrap_or(5)`), taken by **41 of 47** Bufferizes. Since
`storage_limit` is "max concurrent streams terminated at this rank", a uniform
5 is a guess, and the full model has 16 heads. Suspicious on its own merits.
The striking coincidence is the barrier stopping at exactly **5 sets** with
`storage_limit = 5`.

There is exactly **one** `storage_limit` gate, `ReconfigurableMemoryUnit.bsv:223`:
`is_for_tile_in && rank_count_r <= storage_limit`. It *should* not fire for a
barrier: `rank_count_r` only increments on `st >= rank` (line ~254) and
`rank == 15` while max observed `st` is 2 -- so the counter never rises. Two
open possibilities, and a run is in flight to decide:
1. The gate does fire -> a `rel_on_et` barrier must be **exempt** from
   `storage_limit`, because no stream terminates at rank 15 so the credit can
   never be refunded.
2. It does not fire -> the barrier is blocked by an implicit guard on the input
   path and the 5-sets match is coincidence.

**RESULT: the gate never fires.** `RMU_GATE_BLOCK` count is **0** over the whole
run, so `storage_limit` does **not** block the barrier and the "5 sets vs
storage_limit 5" match was coincidence. Possibility (1) above is dead.

The codegen exemption (`9adfa54`, barriers exempt from `storage_limit`) is
therefore **not the fix for this deadlock**. It is still defensible on its own
terms -- a barrier's credit can never be refunded, so the limit is meaningless
for that node kind -- but it must not be described as the deadlock fix. Note it
*does* change naive (6 barriers) and FA (7) configs too, so it forces a
re-baseline regardless.

Caveat on the null: the one-shot only fires when `is_for_tile_in` is true **and**
the gate refuses, so a zero cannot distinguish "never refused" from "no tile
reached that branch". Combined with the increment logic (`st >= rank` with
rank=15 unreachable) the conclusion holds, but **the next instrumentation
belongs on the barrier's input path**, not the gate -- specifically why
`pmu.data_in.datain` stops being reached while 123 sets are free.

**Ruled out, each by evidence:**
- `rank=15` as a bug -- intentional release-on-end-token sentinel
  (`isReleaseOnEndTokenRank(r) = (r == maxBound)`, `Configs.bsv:809`), correctly
  detected (`rel_on_et=1`), with its own test `PMUReleaseOnEndTokenTest.bsv`.
- **Capacity / allocation / off-chip.** An experiment preferring off-chip once
  local sets were exhausted did allocate (`oc_alloc=150`, `oc_w=1198`) and still
  deadlocked, with 362 of 512 off-chip sets free and `in_flight=0` everywhere.
  **Reverted** -- it is bad policy (neighbours must come first) and it was a
  probe, not a fix.
- Space protocol -- the responder has an unconditional `else -> msgRspNo`, so
  every request is answered; and after the experiment nobody was waiting.
- Same-port token self-loops -- normal; the *working* FA layer has 15 of them.
- `phase6d` spinning on partial responses -- line 3106 decrements correctly.
- `logicalTileStop` / `t_st` -- both flags False on the stalled units.

### [T1b] RETRACTED: the selector .hex files are NOT the problem

**RETRACTION (2026-08-25).** The decisive check: both layers' SelectGens carry
the **same** `tensor_shape` -- `[32, 1, 1]` -- so the committed `1/2/3.hex`
(31/32/64 lines) are as correct for the full model as for the FA decode layer
that works. Stale selectors are **not** the deadlock cause. The reasoning below
(different `num_contexts`/`Counter max` implying different selector data) looked
sound but the emitted shapes say otherwise.

Also corrected: the `SelectGen_*.npy` sidecars **do** get written --
`sim/__init__.py:1268` does `np.save` exactly as MetadataGen does. They land in
`./step_tl/` (`SelectGen_2.npy`, `SelectGen_34.npy`, `SelectGen_124.npy`)
because the path is **relative**, so they go to whatever CWD the compile ran
from rather than into `example/out/<stem>/step/` where `run_flow -x` looks. That
is a real flow bug worth fixing on its own, but it is not this deadlock.

What still stands from the investigation below: the barrier is **starved, not
blocked** (`STATE_PROBE` `lbuf_ne=0` against the feeders' `1`), it stops at cycle
703 after exactly 25 tiles, and its producer is IO sid 0 at (3,9) which never
finishes with all FIFOs empty despite an `out_shape` implying 256 tiles. **That
producer is where tomorrow should start.**

**The failure is DETERMINISTIC and placement-independent (2026-08-25).** The big
layer was re-placed with a pinned seed *and* given the 8-node mask chain, and it
deadlocked with a byte-identical signature at different PMU coordinates:

```
unmasked, unseeded (cycle 21,243)      masked, seed 20260825 (cycle 22,771)
PMU[1,7] rel_on_et=1 served=0  st=25   PMU[0,0] rel_on_et=1 served=0  st=25
PMU[0,0] rank=2      served=24 st=1024 PMU[1,7] rank=2      served=24 st=1024
PMU[3,7] rank=2      served=24 st=1024 PMU[3,1] rank=2      served=24 st=1024
PMU[0,3] rank=2      served=24 st=1024 PMU[0,3] rank=2      served=24 st=1024
oc_alloc=0  gate=0  end tokens=0       oc_alloc=0  gate=0  end tokens=0
```

**exactly 25** tiles into the barrier and **exactly 24** served by each feeder,
both times. So the cause is structural -- neither placement, nor resource
pressure, nor timing, nor the mask. A deterministic stop at a fixed tile count is
consistent with a config/shape limit, which narrows tomorrow's search
considerably: look for what makes 25 and 24 the specific numbers.

Also eliminated (2026-08-25): a **cross-phase** explanation. The full model
places into 4 phases (`order_index` distribution 0:65, 1:47, 2:26, 3:5), and the
barrier (PMU sid 83), its producer (IO sid 0) and all three stalled feeders
(PMU sid 9/11/13) are **all `order_index=0`** -- the same phase. So the barrier
is not waiting to be fed across a phase boundary.

Found by mining existing logs (no rebuild). The chain runs **upstream** of every
buffer hypothesis previously chased:

1. The barrier `PMU[1,7]` (sid 83) is **starved, not blocked**. Existing
   `STATE_PROBE` output, previously overlooked:
   ```
   barrier PMU[1,7]:      lbuf_ne=0  pf_valid=1  nf_valid=1   <- load buffer EMPTY
   feeders (0,0/0,3/3,7): lbuf_ne=1  pf_valid=0  nf_valid=1   <- staged, blocked
   ```
   Its last real activity is cycle **703** (`NK_NONE_APPLY_ON addr=0..24`, i.e.
   exactly 25 tiles).
2. Its producer is **IO sid 0 at (3,9)**, which never finishes (`io1=0`) with
   **all FIFOs empty** -- not backpressured, simply not producing. Its
   `out_shape` implies **256** tiles.

**The selector files are hand-maintained, committed, and NOT regenerated per
layer:**

| file | tracked | mtime | regenerated per run? |
|---|---|---|---|
| `1.hex` (31 lines), `2.hex` (32), `4.hex` (64) | **yes** | Aug-20 | **no** |
| `3.hex` (64 lines) | **yes** | Aug-21 | **no** |
| `127.hex` (16) | no | per-run | yes |
| `instructions.hex` | no | per-run | yes |

Both layers point their SelectGens at the same `1.hex`/`2.hex`/`3.hex`, but need
very different things from them:

| | Counter max | `num_contexts` |
|---|---|---|
| FA decode (works) | 256, 256, 256 | **1** |
| full model | 512, **4096**, 512 | 1 and **8** |

`SelectGen` `$fatal`s on a missing file (`SelectGenHelper.bsv:133`) but a
*short/wrong* selector is silent. There is direct precedent for this class of
bug: `c385771 "Restore 3.hex: ac7f121 clobbered the SelectGen selector with a
half-width copy"`.

**So the answer to "could one of the .hex files be wrong?" is: very likely yes
for the full model.** They were written for the small layer and are reused
unchanged. `AR_Linear` is unaffected because `127.hex` regenerates and it
synthesizes payloads anyway.

**Regenerating them is not obviously easy.** `mkSelectGenEncoder`
(`SelectGenHelper.bsv:25-55`) is an in-BSV encoder driven by a harness, not by
the layer flow, and its `write` method opens with `"w"` (truncating) on every
call -- so repeated `write`s cannot produce a multi-line file. The existing
31/32/64-line files were therefore produced some other way. Establish how before
planning a regeneration.

**Not the cause:** `tensor_shape` containing a `0`
(`[1, 0, 1, 2, 128]`). The *working* configs have the same `0`
(`[1, 0, 1, 2, 8]`), so it is a marker (dynamic/ragged extent), not the
differentiator -- worth confirming separately but it cannot explain a
small-works/large-fails split.

**Reader data volume is also not the cause:** the working layers' readers need
16-64 entries against a 16-entry `127.hex` and work fine, so `AR_Linear`
overruns harmlessly. Full model needs 256-16,384.

### [T1c] How the .hex files are generated (traced 2026-08-25)

Two different mechanisms, and the distinction is the whole answer.

**1. Reader hex, generated per layer.** `scripts/emit_dfsim_reader_hex.py`,
driven by `run_flow.py -x` ("hex: refresh dfsim reader {id}.hex from .npy
sidecars"). It writes into `example/out/<stem>/step/` and handles three reader
kinds:

| kind | source sidecar |
|---|---|
| `address_reader` | `LinearOffChipLoad_{id}.npy` (or random placeholders) |
| `select_gen` | `SelectGen_{id}.npy` |
| `metadata_gen` | `MetadataGen_{id}.npy` |

Its own docstring is the key: `select_gen` and `metadata_gen` "carry
control-flow data ... with **no safe placeholder value**, so they ALWAYS load
the real compile-time `.npy` sidecar" and the script "exits nonzero if that
sidecar is missing". Requires `-d` first, which writes
`dfsim_reader_hex_plan.json`.

**2. Selector hex, produced by a BSV run.** `SelectGenHelper.bsv`'s
`mkSelectGenEncoder` *writes* selector files (`$fopen(pathForId(file), "w")`),
and it is instantiated from
`elasticy/test/SCU/elements/ReconfigurableIOUnitTests.bsv` -- a test harness.
So selectors come out of running BSV, not out of the compile flow.

**Current state for our layers:**
```
SelectGen_*.npy   sidecars: 0   (neither FA decode nor the full model)
MetadataGen_*.npy sidecars: 3   (both)
step/*.hex                 : 0
dfsim_reader_hex_plan.json : absent (never ran -d)
elasticy/1.hex 31 lines, 2.hex 32, 3.hex 64  -- TRACKED, Aug 20-21
```

So `-x` **cannot** regenerate the selectors: it would exit nonzero on the
`select_gen` entries for want of sidecars. The `1/2/3.hex` in `elasticy/` are
committed outputs of an earlier BSV encoder run, sized for the small layer, and
`compile_layer_step23.py` remaps the SelectGens' `file_path_id` 90/91/92 -> 1/2/3
so every layer reads exactly those three files.

**Why that matters for the full model.** FA decode needs
`Counter max 256, num_contexts 1`; the full model needs
`Counter max 512/4096, num_contexts 8`. Same three selector files for both. A
*missing* selector `$fatal`s (`SelectGenHelper.bsv:133`), but a *short or
wrong-shaped* one is silent -- and `c385771` ("Restore 3.hex: ac7f121 clobbered
the SelectGen selector with a half-width copy") is direct precedent for that
failure mode.

**Two ways forward, both untried:**
1. Produce `SelectGen_*.npy` sidecars at compile time so `-d -x` can emit
   per-layer selectors, then copy them next to the binary. Needs finding why the
   sidecars are absent -- likely because the SelectGens are created by the Scan
   lowering rather than by the program, so nothing emits a sidecar for them.
2. Drive `mkSelectGenEncoder` from a harness at the full model's shape, as
   whoever produced the Aug-20 files did, and commit the result.

### [T2] Is Scan interleaving actually faster? — unmeasured

**FA vs naive is not apples-to-apples — do not put the raw ratio on a slide
without these caveats.**

1. **FA does strictly more work.** Naive's tail: `exp -> mult_v ->
   tile_rowsum -> intra_tile_rowsum -> divide`. FA's: `rowmax -> Scan A
   (running max) -> Sub+Exp (rescale) -> Sub+Exp (exp_term) -> pv matmul ->
   rowsum -> Scan B (denom) -> Scan C (accum) -> TakeLast x2 -> divide`. Extra
   `RowWiseMax`, 2 extra `Sub`, 1 extra `Exp`, **3 fabric round-trip Scan
   loops** replacing straight-line accumulation, and 2 `TakeLast`. Part of the
   3.8x is buying numerical stability.
2. **Bluesim measures dataflow, not arithmetic.** `mkALU` is a stub
   (`compute_unary` returns `x`, `compute_binary` returns `x+y`, opcode
   ignored), so the extra ops cost cycles for their channels/latency/
   interconnect, but their arithmetic is free. A cycle ratio is not a FLOP
   ratio.
3. **It overstates FA twice over** while `num_contexts=1` makes the Scan
   serial -- an implementation state, not intrinsic to FlashAttention.
4. **The real FA win is memory, and is invisible here.** FA exists to avoid
   materialising the SxS score matrix -- asymptotic in sequence length. At
   decode with short KV it is close to pure overhead by construction.

So the defensible comparison is a **sweep over sequence length plus peak
on-chip/off-chip footprint**, where naive should degrade or spill badly and FA
should not -- not one point at one small config. Also pin
`HWSIM_PLACER_SEED` per [T10], or the sweep measures placement noise.

### [T3] Off-chip bandwidth 35% → 90%
Peak is **2 reads/cycle** (`OFFCHIP_READ_REFILL_PER_CYCLE=2`,
`OFFCHIP_READ_BURST_CREDITS=1`).

| | reads/cycle | utilization | stall rate |
|---|---|---|---|
| naive | 1.31 | 66% | 18.9% |
| FA | 0.69 | **35%** | 10.4% |
| full model (pre-deadlock) | 1.98 | **99%** | 43% |

FA's *low* stall rate at *low* utilization is **demand starvation**, not
contention — its PMUs idle ~22 cycles between outputs waiting on the serial
Scan. The full model reaching 99% proves the fabric isn't the ceiling.
⇒ [T2] is the dominant term for FA; II is a rounding error until it lands.

### [T4] II → 1 (deferred — measured as not the bottleneck)
`II = 1 + k/n` for `n` tiles per closed set; `k=3` originally, **`k=2` now**.
Delta histogram is bimodal (`1=192, 3=191`): the read path already achieves a
true II=1 *within* a set, and the entire loss is a fixed boundary bubble.
Remaining two cycles, per `test/PMUIssue17IITest.bsv`'s header:
- load issue welded to tile hand-out via `rg_next_to_dequeue`
- `mem_nk`'s single write port (also sets the write path's own `1 + 1/n` floor)
  — 9 write sites contend; a `Vector` of regs would give concurrent writes

Deferred because 2.5→2.0 bought 1.2% (naive) / 0.03% (FA), so II=1 is likely
low single digits. Revisit after [T2].

### [T5] Masking — GH#3. Counter + predicate DONE; front end blocked on proto

Branch `feature/2d-maskrow` (worktrees `hwsim-mask`, `step_tl-mask`), 7 commits.

**Done and tested**
- `Counter2D` — dfsim operator, graph node, downtiler + nodetype support.
  Emits the `(i,j)` pair of a `rows x cols` grid on two aligned streams,
  row-major, `st=1` closing a row and `st=2` the grid. Both passes' `default()`
  visits *panic*, so this was required, not optional.
- `Lt`/`Leq` wired IR -> rustsim. Both `Operation` variants existed with **no
  path**: `opcode_tok` had no arm, so they emitted `"UNKNOWN_OP"` and
  `string_to_opcode`'s catch-all turned them into `AddBf16` -- a comparison
  would have computed an addition. `LT_BF16`/`LEQ_BF16` already existed in
  `Configs.bsv:582,589` and `Opcode::LtBf16/LeqBf16` already had real
  element-wise implementations; only the two middle links were missing.
- Two numeric oracles, both verified load-bearing:
  `padding_mask_excludes_garbage_from_both_max_and_denominator` and
  `causal_mask_from_counter_2d_is_lower_triangular`.

**No mask-generator operator is needed.** `TILE_SIZE = 1` (`params.rs:8`,
matching the BSV design), so every hardware tile is a single scalar and the
`[1,32]` qkt geometry is *logical* -- the downtiler splits it into a stream of
32 one-scalar tiles. There is no intra-tile pattern to synthesise: the mask is
one 0/1 per tile in the stream, which `Leq` over the `Counter2D` indices
produces directly. Everything else composes from ops the proto already has:

    mask  = Leq(colIdx, limit)              # 0/1 per hardware tile
    qkt'  = qkt*mask + (mask-1)*BIG         # mul, sub, mul_constant

**One predicate covers both jobs.** `mask[r,c] = (colBase+c) <= (rowBase+r)`:
- causal: `rowBase=i0, colBase=j0` -> the triangle
- padding: decode has `query_per_kvhead=1` so `r=0`; `rowBase=L-1`,
  `colBase=j0*32` keeps `j0*32+c < L`

**The mask must reach `qkt` BEFORE the rowmax.** Masking only `exp_term` is
insufficient. `tile_rowmax = RowWiseMax(qkt)` sees padding too, and softmax is
shift-invariant so a *wrong* max is harmless -- but an *inflated* one
underflows every real `exp(s-m)` to zero and yields 0/0. The padding oracle
asserts that precondition explicitly.

**Ragged padding is the live bug, not the causal triangle** -- but it is a
bounded error, not a catastrophe. Corrected after checking the harness:

- `k_cache = torch.zeros(...)` (`dynamic_combined_elasticy.py:238`) and only
  `k_cache[i, :num_token_list[i]]` is filled with `randn`, so padding slots
  hold **zeros**, not garbage.
- A zero key gives score `q.0 = 0`, contributing `exp(0-m)` (~0.135 at m=2) to
  the **denominator**, while its numerator term is `exp(-m)*V[pad] = 0` because
  `v_cache` padding is zero too.
- Net effect: denominator inflated, output uniformly scaled down. A few percent,
  not a NaN. An earlier note here claimed 0/0 from huge garbage -- that is the
  hazard in a real deployment that *reuses* cache rows (stale data), not what
  this harness produces.

Scale: `seq_len_tiled = ceil((x+1)/32)`, so a 91-token request occupies 3 tiles
= 96 slots for 92 real entries -> 4 padding slots. Workload-wide, 847 tiles x 32
= 27,104 slots against 26,594 real tokens.

**The information needed to fix it is already plumbed in.** The builder receives
both `seq_len=seq_len_tiled` (tile count) and `offset = x % tile_seq_len` (the
position within the last tile) -- `dynamic_combined_elasticy.py:413-417,526-527`.
`offset` is exactly the mask limit. It is currently consumed only for
cache-insertion position (that is what `MaskRow` does in the static
implementation), never for masking attention.

Note the padding oracle deliberately uses a huge value rather than zero: it
guards the inflated-max hazard, which is the failure mode once cache rows are
reused even though this harness does not exhibit it.

**Where masking can be validated — corrects GH#3.** The issue says to land a
masked numeric test "in dfsim/rustsim". Only a *hand-built* oracle works:

| path | computes real numbers? |
|---|---|
| Bluesim | no -- `mkALU` returns `x+y`, opcode ignored |
| dfsim from a compiled graph | **no** -- `prepack_df_sim` uses `identity_tile` and `binary_stub_first_tile` |
| dfsim hand-built oracle | **yes** -- real closures (what the FA cascade tests do) |
| rustsim | yes (`compute_binary`), at `TILE_SIZE=1` |

So no masked test can be driven from the compiled Python program.

**`CausalMask` is dead code, not a wrong implementation.**
`hwsim/src/hwsim/proto/lib.rs` is never compiled -- `proto/mod.rs` is **empty**
-- which is how it matches an `ElemElemFn::CausalMask` that exists in neither
`.proto` nor the generated Rust. Its `-inf*(1-p) + s*p` blend does NaN the
*kept* elements (`-inf*0`), but the code cannot run. Do not "fix" it; use
`Leq`.

**`MaskRow` is not a causal mask.** Its only real use
(`step_tl/dynamic_par/hwsim/flashattn_hwim.py:214`) is
`outer(mask[tileN,1], key[D,1]) -> [tileN,D]`, i.e. a positional one-hot that
scatters a K/V vector into a cache row. It also has no implementation anywhere
(`MASK_ROW_BF16` is an enum value in `Configs.bsv:608`; rustsim maps it to
`AddBf16`).

**Everything proto-free is now DONE.** Branch `feature/2d-maskrow`, 12
commits, 14 tests, each verified load-bearing by breaking the mechanism it
guards.

| what | commit |
|---|---|
| `MAX_BF16`/`ROWWISE_MAX_BF16` -> `MaxBf16` | `f843762` |
| `Counter2D` dfsim operator | `44dfd23` |
| `Counter2D` graph node + prepack | `981daec` |
| `Counter2D` downtiler + nodetype | `285c36f` |
| `Lt`/`Leq` wired IR -> rustsim | `4836e3c` |
| padding-mask oracle | `2bcb163` |
| causal-mask oracle (lower-triangular) | `1c76e00` |
| `Counter2D` survives downtiling | `3235206` |
| masked position leaves cascade unchanged | `8959222` |
| faithful 6-node chain == fused form | `2a460de` |
| `st_from_input` pinned (st-transparency) | `a001303` |
| Stage 3 rehearsal: chain + real cascade | `6adc35f` |

**Timing fidelity is the requirement, not numerics.** Arithmetic will not be
added to hardware. The graph must therefore contain one node per real
operation so the cycle count reflects the true op count and dataflow -- two
operations cost two nodes. Do **not** collapse the additive term.

**The faithful mask path is 6 nodes. Only `Leq` is missing from the proto:**

| # | node | proto op | exists? |
|---|---|---|---|
| 1 | `mask = Leq(colIdx, limit)` | `leq` | **needs adding** |
| 2 | `Broadcast(mask, 2)` | -- | yes |
| 3 | `prod = Mul(qkt, mask)` | `mul` | yes |
| 4 | `inv = SubConstant(mask, 1)` | `sub_constant` | yes |
| 5 | `pen = MulConstant(inv, BIG)` | `mul_constant` | yes |
| 6 | `qkt' = Add(prod, pen)` | `add` | yes |

Insert **before** the `Broadcast` feeding `tile_rowmax`: masking only
`exp_term` leaves an inflated running max, which underflows every real
`exp(s-m)` and gives 0/0.

**`st_from_input` is already pinned by test** (`a001303`): the mask follows the
counter, and every join with real data designates the **data** stream canonical
(input 0). Getting this wrong leaks the counter's `st=2` into the closing
position -- exactly the class of defect that cost five rounds in `a202dd1`, and
no numeric check would catch it.

**Remaining work**
1. `func.proto`: `message Leq {}` + `Leq leq = 30;` in `ElemtoElemFunc`
   (30 is next free; step_tl's copy goes to 29). Regenerate Python via
   `step_tl/compile_proto.sh`, Rust via `build.rs`.
2. An **index source** reachable from a program -- recommend adding an
   index-generator op in the same proto change, since the marginal cost is one
   message. (Synthesising `Counter2D` in the downtiler still needs a proto
   field for the program to request masking; reusing the Scan's `ctr` does not
   work -- it counts trip counts, not within-tile positions.)
3. `map_fn.py` class + `sim/__init__.py` serialization; parser arm ->
   `Operation::Leq`.
4. Wire into `flashattn.py` per the table above.
5. Gates, cheapest first: **pnr phase count** (seconds -- FA is at 4 phases; a
   5th means a reconfiguration boundary and a step change in cycles),
   `LEQ_BF16` present in `PackedConfigs.bsv`, then Bluesim drain and a cycle
   comparison **with `HWSIM_PLACER_SEED` pinned** ([T10]).

**Why step 1 is not routine.** `step_perf_ir` is a submodule of *both* hwsim
and step_tl, pinned at **different** commits (hwsim `e03e8778`, step_tl
`7a750e2`), and hwsim's pin **no longer exists on the remote**
(`upload-pack: not our ref`), so it cannot be re-cloned -- the main tree holds
a local-only commit. Any proto change means committing into that local
submodule and bumping two pointers. Deliberately left for a human decision.

**Hardware:** `LEQ_BF16` already exists as an opcode tag
(`Configs.bsv:589`), so a masked layer will drain structurally and give a
faithful cycle count today. `mkALU` ignores opcodes entirely
(`compute_binary` returns `x+y`), and that is accepted -- numerics live in the
oracles above, timing lives in the fabric.

### [T6] Cache subsystem
~4,000 lines, no L2, not wired into the fabric, no tests. `Tag_KVWrite` is
known-buggy (CompileLayer step 3 replaces it with printers; our lowering emits
zero, so the step is a no-op for us). Independent of everything above — good
parallel track for a second person.

### [T7] Numerics are unvalidated at fabric level
`mkALU` is a stub (`MUL_BF16` adds), `AR_Linear` synthesizes payloads, and
CompileLayer step 2 blanks every `file_path_id`. A green Bluesim run means
"drains with consistent tokens", never "computes the right answer". Arithmetic
is covered only by hwsim's S=1/S=2/S=8 numeric oracles.

### [T8] Simulation speed — logging fixed 2026-08-24 (uncommitted, compile-pending)

`DebugFlags.bsv` `define`s every flag (even as `0`), and the use sites tested
**definedness** via `` `ifdef ``, so flags declared off were printing anyway.
Two idiom variants, 61 sites total, all now converted to the value-test form
already used by `VCInterconnect.bsv` and `` `PMU_L1 `` — which honours 0/1:

```
`define X_DISPLAY(args) if (`X != 0) $display args
```

- 7 single-line sites, 54 multi-line sites. Of the 54: 34 flag=0 (the win),
  9 flag=1 (unchanged), 11 previously **absent** from `DebugFlags.bsv` and so
  off — declared as `0` to preserve that.
- Two files had `import DebugFlags::*` but not the textual `` `include ``
  (`Partition.bsv`, `Reshape.bsv`); the value test needs the include, added.
- Static check: 75 flags defined, 0 value tests referencing an undefined
  flag, 0 `_DISPLAY` macros used-but-undefined.

Measured on the real FA run (`B_fa_run.log`, 1,968,917 lines / 323 MB):

| lines | % | flag | fate |
|---|---|---|---|
| `RMU_TRACE` 372,503 | 18.9 | `DEBUG_RECONFIGURABLEMETAUNIT`=0 | now off |
| `Counter .. Cur_idx` 440,705 | 22.4 | `DEBUG_HWSIMCOUNTER`=0 | now off |
| `CU<->VC Interconnect` 670,934 | 34.1 | `DEBUG_INTERCONNECT`=1 | **kept** |
| PMU `ISSUE`/`DATA_OUT`/`STORE_DBG`/... ~19 | | `PMU_L1`/`L2`=1 | **kept** |

**~41% fewer lines, no debuggability loss:** both silenced flags were already
declared `0`, and `grep` over all `*.py`/`*.sh` finds **no consumer** for
`RMU_TRACE`, `Cur_idx`, or `SELECT_TRACE`. Everything the analysis scripts
parse (`CU -> VC Interconnect`, `VC Interconnect -> CU`, `DONE_DBG`) is on a
flag set to 1 and untouched. **PMU logging deliberately left fully on** --
it is what every stop-token diagnosis reads.

Correction to the earlier note here: it claimed `Counter`/`Cur_idx` (22%) had
to stay on for pacing. It has no consumer, and its flag was already 0.


**Scope correction (measured on the full model).** The ~41% figure is specific
to the **FA decode-layer** log, where `Cur_idx` (22.4%) and `RMU_TRACE` (18.9%)
dominate. The full model barely uses them -- `RMU_TRACE` was only 4,185 of
80,283 lines (5.2%) and `Cur_idx` negligible. Post-fix, `RMU_TRACE` is 0 as
intended, but the full-model log still grew (4.12 -> 5.36 lines/cycle) because
the run thrashed harder for 1,742 more cycles: `ALLOC` 7,388->11,567,
`SPACE_REQ` 7,362->11,544, `ACCEPT` 4,446->7,810, plus 2,320 new anti-thrash
lines. So the fix works, but its benefit is workload-dependent and **no
wall-clock speedup has been measured yet** -- no post-fix FA decode-layer run
exists (the last one reused a stale `b_sim` binary).

### [T9] Unrun gates

**hwsim's Rust suite has ~28 pre-existing failures, plus flaky parallel ones.**
Establish the baseline before blaming a change: `cargo test` at HEAD in the
main tree gives **28** failures. A branch showing 29-31 is usually not a
regression.

Root cause of the flaky extras, now proven: several tests call
`run_placement`, which writes `PackedConfigs.bsv` into a **fixed directory
name in the CWD** (`scan_real_bsv_codegen_test/`, `scan_init_min_sentinel_test/`,
...). Run concurrently they clobber each other, so *which* test fails varies
run to run -- observed `scan_lowers_..._exclusive`,
`flash_attention_line9_cascaded_...`, `df_sim_scan_loop`,
`df_sim_scan_loop_singleton` on different runs of the same tree.

Verified: `df_sim_scan_loop` and `df_sim_scan_loop_singleton` both FAIL when
`cargo test df_sim_scan_loop` runs them concurrently, and both PASS with
`-- --test-threads=1` or `--exact`. Use `--test-threads=1` when a result
matters, or per-test temp dirs to fix it properly.

Also: `cargo test --release` cannot build at all -- rustc ICEs in the
third-party `symbolica` crate (`poly/gcd.rs`). Use the debug profile.

Also: the placer is unseeded (see [T10]), so those fixtures churn on every
run. Do not commit the resulting diffs; they are test output, not changes.

- [ ] `elasticy/fa_runs/sweep.sh` — expect 9/9 (standalone FA vs the shared lowering changes)
- [ ] `mkScanLoopUtilizationS4Test` / `S8Test` — thresholds 90–100%
- [ ] 6 parallel test files don't compile — stale `tuple4` where `Tag_Data` is now `Tuple3`
      (`PMUParallelB2LTest`, `...B2LMultiBlock`, `...Repeat`, `...RepeatPromote`,
      `...MultiBlock`, `...RepeatPromoteRank4`)
- [ ] Stale docstring: `run_dynamic_layer` claims `tile_seq_len` must be ≤16 for
      the online-softmax path or it dies with "different stop tokens". That was a
      pre-fix hypothesis; we now run at the default 32.
### [T10] Placement is non-deterministic — invalidates cycle comparisons

`hwsim/src/hwsim/passes/placer.rs:1237 placer_rng()` falls back to
`rand::thread_rng()` unless **`HWSIM_PLACER_SEED`** is set, and
`example/out/<stem>/hwsim/graph/PackedConfigs.bsv` is **untracked** -- so there
is no record of which placement any past cycle count came from.

This already produced one false result. A naive run measured **34,896** vs a
40,183 reference and looked like a 13% win from the PMU changes. It was a
different placement:

| run | parallel PMUs | emitting set includes | off-chip rd |
|---|---|---|---|
| base 40,663 | (0,2) (0,7) (3,7) | [2,7] [3,7] | 52,416 |
| +II 40,183 | (0,2) (0,7) (3,7) | [2,7] [3,7] | 50,117 |
| "win" 34,896 | (0,2) **(1,6) (1,8) (2,8)** | **[3,3] [3,8]** | 42,838 |

Work migrated off the parallel PMUs (14,380 -> 908 emissions), off-chip reads
fell 18%, cycles fell 13%. Total work was identical in all three (68,983
`DATA_OUT`, 186/186 end tokens, identical `t_st` histogram 222/578/2).

base vs +II is the one controlled pair (identical parallel-PMU set *and*
emitting set), which pins **II at -480 cycles = 1.2%** and -4.4% off-chip
reads. II is a rounding error, as previously measured.

**Rules going forward:**
1. Pin `HWSIM_PLACER_SEED` for any run whose number will be compared, and
   record the seed next to the number.
2. Before attributing a delta to a hardware change, confirm both runs share a
   placement (compare configured parallel-PMU coords and the emitting-PMU set).
3. Worth doing properly at some point: track `PackedConfigs.bsv` per
   measurement, or emit the seed into the file header.

Separately: placement quality is itself a lever. An unseeded reroll found 13%
and -18% off-chip traffic for free, which suggests the annealer is leaving
real performance on the table -- a candidate optimisation target once
correctness work is done.


## How to run it

```bash
cd elasticy-integrated

# 1. graph -> proto -> place & route -> PackedConfigs.bsv
#    Needs python 3.11 with networkx AND torch:
~/opt/anaconda3/envs/step_tl/bin/python scripts/build_and_simulate.py <program> \
    --out-dir $PWD/example/out/<program> --seed 42        # --out-dir MUST be absolute
#    (build_and_simulate.py:79 chdirs. Bare python3 is 3.14/no networkx;
#     /usr/bin/python3 is 3.9, too old for `int | DynDim`.)
cd hwsim && cargo run --bin pnr -- --pb <abs>.pb --out-dir <abs>/hwsim && cd ..
#    (run pnr from inside hwsim/ or codegen fails on examples/templates/ paths)

# 2+3. CompileLayer steps 2 and 3, scripted
python3 scripts/compile_layer_step23.py example/out/<program>/hwsim/graph/PackedConfigs.bsv

# 4. encode config, then run
cd elasticy
LC_ALL=C LANG=C make lightning \
    TOPFILE=../example/out/<program>/hwsim/graph/PackedConfigs.bsv \
    TOPMODULE=mkPackedConfigsSmoke
LC_ALL=C LANG=C make b_sim \
    TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest
```

**Trap:** step 4 in `CompileLayer.txt` says `make b_sim`, which only *runs* a
prebuilt binary (`res/Include_Makefile.mk:240`). After **any** BSV edit you must
use `make lightning TOPFILE=src/System/ModernHeteroSystem.bsv` instead, or you
silently run stale hardware. With a `Bits`-derived config struct that shows up as
a bogus `DEADLOCK` around cycle 6k. Verify by checking that
`build/bluesim/src_System_ModernHeteroSystem_mkModernHeteroSystemTest/Configs.bo`
is newer than the `.bsv` you edited.

## Config-only changes need NO fabric rebuild

`mkInstructionEncoder` writes `instructions.hex`; the system's
`mkInstructionDecoder` loads it back (`src/Misc/SerDesInstruction.bsv:36`).
Proven empirically: the FA layer's 155,893-cycle run came from a binary built
for naive, via `make b_sim`. So to change a config value and re-measure:

```
# edit PackedConfigs.bsv directly (NOT via pnr -- pnr re-places, see [T10])
python3 scripts/compile_layer_step23.py <PackedConfigs.bsv>
make lightning TOPFILE=<PackedConfigs.bsv> TOPMODULE=mkPackedConfigsSmoke  # writes instructions.hex
make b_sim TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest
```

Minutes instead of ~40, and the placement is unchanged so the cycle comparison
is valid. Only BSV edits (fabric/operator sources) need `make lightning` on the
system.

## Analysis recipes

**Effective II per PMU** (gap between consecutive `DATA_OUT`; timestamps are 10× cycle):
```bash
awk 'match($0,/^\[[0-9]+\] PMU\[[0-9]+,[0-9]+\] DATA_OUT/){
  t=$0;sub(/^\[/,"",t);sub(/\].*/,"",t);cyc=t/10
  p=$0;sub(/^\[[0-9]+\] /,"",p);sub(/ DATA_OUT.*/,"",p);cnt[p]++
  if(p in prev){d=cyc-prev[p];if(d>=1){sum[p]+=d;n[p]++;if(d<=1)ones[p]++}} prev[p]=cyc}
END{for(p in cnt)printf "%d\t%s\t%.2f\t%.0f%%\n",cnt[p],p,sum[p]/n[p],ones[p]*100/n[p]}' run.log \
| sort -rn | head
```

**Ports that got data but never an EndToken** (finds the one stalled port):
```bash
awk '/VC Interconnect -> CU/{
  if(!match($0,/id: +[0-9]+, compute_type: ComputeType_[A-Z]+/))next
  k=substr($0,RSTART,RLENGTH);gsub(/id: +/,"",k);gsub(/, compute_type: ComputeType_/,"/",k)
  pid="?";if(match($0,/pid: [0-9]+/)){pid=substr($0,RSTART,RLENGTH);gsub(/pid: /,"",pid)}
  kk=k"#"pid
  if(index($0,"Tag_EndToken"))e[kk]++;else if(index($0,"Tag_Tile"))d[kk]++}
END{for(k in d)if(!(k in e))printf "  %-14s data=%d\n",k,d[k]}' run.log
```

**Per-hop token structure** — resolve stream ids via
`example/out/<program>/hwsim/graph/bluesim_channel_map.json` (`dst_sid`,
`dst_ct`, `dst_pid`, `src_gid`), then read `config_<gid>` in `PackedConfigs.bsv`.
Stream ids are **per-run**; never compare them across configs without checking
both map to the same group first.

## Method notes (things that cost time)

- **Bluesim is the wrong instrument for stream-rate and token bugs.** All five
  cascade defects were ultimately settled at IR level. The dfsim tests run in
  **0.01s**; Bluesim runs take 40+ min with no numeric checking.
- **Reproduce the rule in standalone Rust before theorizing.** Copying
  `logical_tile_stop` into a 20-line program settled in one shot what three
  rounds of inference did not — and matched both measurements exactly.
- **A test that can't fail is worse than none.** The first version of the
  defect-5 regression test passed with the bug reintroduced, because no
  committed fixture contained the shape. Always verify a new test fails.
- **Prefer Rust-only changes.** They need no fabric rebuild (~1.5h). One FA
  iteration went from ~2h to ~50min by exploiting this.
- **Unit tests that store one matrix can't catch streaming bugs.** The 32-head
  tests pass 1024/1024 on a single matrix; the documented failure mode is "a
  single matrix works, streaming a second wedges".
