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

### [T3] CONFIRMED: crossing volume vs the 1024-entry PMU decides drain/deadlock

Same `HWSIM_DEBUG_SPLICES` diagnostic on the SMALL model, which is KNOWN to drain:

| model | head_dim | num_heads | `Bufferize` out_shape | tiles | vs cap 1024 | outcome |
|-------|----------|-----------|----------------------|-------|-------------|---------|
| small | 16 | 8 | `1x32x8x1x1` | **256** | fits | **drains** (136,216) |
| intermediate | 32 | 16 | `1x32x16x1x2` | **1024** | **exactly at cap** | **DEADLOCK** (16,744) |

Both models have the SAME three `ctx7->8 TiledRetileStreamify -> Flatten`
crossings with `out_shape=<none>`. So "unknown volume" is NOT the bug -- the
VOLUME is. This is a controlled comparison: same crossings, same pass, same
seed; only the volume differs, and it tracks drain vs deadlock exactly.

**Volume = 2 * hidden_dim** -- LINEAR, not quadratic. From the observed shapes
the crossing is `32 x num_heads x (head_dim/16)`, and `hidden = num_heads *
head_dim`, so it collapses to `2 * hidden_dim`:

| model | hidden | predicted | observed |
|-------|--------|-----------|----------|
| small | 128 | 256 | **256** OK |
| intermediate | 512 | 1024 | **1024** OK |
| full Qwen1.5B | 1536 | 3072 | -- |

=> capacity 1024 means **max supportable hidden_dim = 512**, exactly the cliff
observed. The full model is **3x** over, not 16x.

**CORRECTION:** an earlier entry claimed this scaled as head_dim^2 and projected
~16,384 tiles for the full model. That was extrapolated from two points
(256 -> 1024 while head_dim went 16 -> 32) without noticing that `num_heads` ALSO
doubled (8 -> 16) between those two configs. Two variables moved; the exponent
was attributed to the wrong one.

### [T3] THE ACTUAL FIX: the barrier sits on the expanded side of a re-expansion

Upstream chain of every over-capacity crossing (all three identical in shape):

    TiledRetileStreamify#317[-] <- Flatten#316[-] <- Bufferize#315[1x32x16x1x2]
      <- PromoteOuter#308[1x32x1x1x2] <- Rotate#307 <- Flatten#99[32x1x1x2] ...

`PromoteOuter#308` carries **64 tiles**. `Bufferize#315` re-expands the
`num_heads` axis 1 -> 16, giving **1024**. The boundary barrier is spliced
*downstream* of that expansion, so it holds the expanded stream.

**This is the same bug class as the RMSNorm reconvergence: a hold placed on the
expanded side of a reduce-and-re-expand.**

Fix: splice the boundary barrier UPSTREAM of the head re-expansion. Volume there
is `2 * head_dim`, independent of `num_heads`:

| model | head_dim | barrier volume after fix |
|-------|----------|--------------------------|
| small | 16 | 32 |
| intermediate | 32 | 64 |
| full | 128 | 256 |

All far under 1024, and the fix SCALES -- unlike raising SETS_C/FRPS_C.

**Ruled out along the way (each by measurement, not argument):**
- *Merge ctx7+ctx8 into one phase.* Infeasible: phase 4 already uses **31 of ~32**
  PMU tiles (phase 3 uses 29). No room.
- *Split the hold across PMUs.* Needs ~6 spare PMUs live in BOTH phases;
  min(free) = 1.
- *Boundary is on the wrong side of a `TakeLast`.* Refuted -- no `TakeLast`
  within 8 hops downstream. The downstream chain is reassembly
  (`ColWiseAppend`/`RowWiseAppend`/`Reassemble`/`Accum`).
- *Delete spurious barriers.* 0 of 9 crossings are spurious.
- *Lower the rank on a genuine crossing.* Semantically invalid: the consumer
  group is not configured until its phase.

### [T3] REGRESSION I INTRODUCED: the rms_norm buffer breaks the SMALL model

`pnr` panics at `downtiler.rs:888`:

    downtiler does not support transformation Bufferize for node output tile
    size [Static(8), Static(16)]: x dimension 8 is not a multiple of hardware
    tile size 16

The rms_norm tile is `[n_head, head_dim]`; the small model has `num_heads=8`, so
the fast-path `Bufferize` cannot be lowered. Confirmed by bisection: pnr rc=1
with the fix on, rc=0 with `ELASTICY_NO_NORM_BUFFER=1`.

**Fixed** by gating on lowerability rather than making the whole fix opt-in
(`qkv_gen.py`): `_tile_aligned = get_stream(in_i).stream_dtype.shape[0] % 16 == 0`.
The small model does not need the buffer anyway -- it drains at 136,216 WITHOUT
it -- and the reconvergence only overflows once hidden_dim >= 512, where
num_heads is 16 and the tile IS aligned.

**Method note:** this regression was invisible for a whole session because every
run was on hidden>=512. A default-on graph change needs BOTH the small and the
intermediate config re-run through pnr, which is seconds, not the 20-min sim.

### [T6] IT IS AN INFINITE LOOP IN ATTENTION, NOT A SLOWDOWN (2026-08-26)

Per-MMU flits bucketed by 40,000 cycles, small model batch 32, mask removed:

    sid    0k    40k    80k   120k   160k   200k
      0   512      0      0      0      0      0     QKV, done in bucket 1, ET=4
      1   512      0      0      0      0      0     QKV, done, ET=4
      2   512      0      0      0      0      0     QKV, done, ET=4
      3 12898  13912  13912  13914  13915  13915     attention: CONSTANT, ET=0
      4 12558  13912  13914  13914  13914  13914     attention: CONSTANT, ET=0
      5    18      0      0      0      0      0     downstream: STARVED, ET=0

**~13,913 flits per 40k cycles, perfectly constant for the whole run.** Steady
state, never winding down. Expected total for QK^T is ~3,400
(847 KV tiles x 2 tiles x 2 kv_heads); it emitted 12,898 in the FIRST bucket.

So:
- **QKV is healthy** and completes by CC 1,395 with 4 EndTokens each.
- **The attention matmul loop never terminates.**
- Everything downstream is starved (sid=5: 18 flits, dead since CC 4,029).
- The 5 stalled rank=15 barriers (`rel_on_et=1`) wait forever for an EndToken
  that cannot come. `min sets_free = 99`, so **this is NOT a capacity problem** --
  unlike the intermediate model's deadlock.

=> The search target is **loop termination**, not performance. Two suspects, both
touching counters and both in the ELASTICY (fabric) range, which the running
software-vs-fabric bisect split will isolate:

1. `53efc00` "Decentralize DebugFlags (T12) + **fix FlatMapCounter decode and
   metaunit wiring**"
2. `HwSimCounter.bsv`'s `&&&` operand-order fix, described in
   `mask_wip/README.md` as: "pattern must precede the Bool guard, or the
   dynamic-max decode silently never runs -> max=0 -> emits nothing". A
   dynamic-max decode failing the OTHER way -- max never reached -- is exactly an
   infinite loop.

**Diagnostic that found this, worth reusing:** bucket per-stream flit counts by
cycle window. A constant rate identifies an unbounded loop immediately, and
distinguishes it from "slow but converging" -- which a total count cannot.

### [T6] FA REGRESSED FROM 156,111 TO NOT FINISHING -- 43-COMMIT RANGE, MASK EXONERATED

**The regression.** naive finishes at 40,663. FA finished at **156,111**. FA now
does not terminate: three independent runs reached 206,937 / 239,827 / 257,459
with **EndTokens frozen at 234** and 42 streams never ending. A shrunk workload
(`ELASTICY_UNIFORM_TOKENS=32`, 64 KV tiles instead of 847 -- 13x less attention
work) also fails to terminate, so it is **broken, not merely slow**.

**Known-good reference:** superproject `1ca2943` (08-24 17:14), which recorded
156,111. Submodule pointers there vs now:

| submodule | good | now | commits |
|-----------|------|-----|---------|
| step_tl | `e16dd2ac` | `e59ea0ff` | 10 |
| **hwsim** | `7486ce1f` | `4fd3581a` | **24** |
| **elasticy** | `635a59ac` | `ae0f42e6` | **9** |

**43 commits, not 11.** An earlier note scoped this to step_tl only; that was
wrong -- `hwsim` (the compiler) moved most.

**EXONERATED: the inert mask chain.** It was the leading suspect (a `Broadcast(qkt,2)`
fan-out with a 4-node slow path and 0-node fast path, rejoining at a BinaryMap --
textbook T1). Removing it changed nothing: still no terminal at CC 239,827, ET
still 234. Removal kept anyway as correct cleanup.

**Better suspects now, all in hwsim (the compiler):**
- `106a02a` "pnr: meta-only group merging" -- directly changes how groups pack
  into phases
- `9adfa54` "codegen: exempt release-on-end-token barriers from storage_limit"
  followed by `e8ceda8` reverting it -- verify the revert was complete
- `6158fa8` in-place buffering variant, `df83621` two env-gated barrier
  experiments (both claim OFF), `84997e4` T1 detector retarget
And in elasticy: `53efc00` "fix FlatMapCounter decode and metaunit wiring".

**Efficient bisect (do NOT walk 43 commits at ~1h each).** Swap step_tl AND
hwsim together to the good pointers while leaving elasticy current: no 40-minute
BSV rebuild, and it splits the range into software (34) vs fabric (9) in ONE
experiment. step_tl and hwsim must move together because `step_perf_ir` was
bumped in the range (Counter, Counter2D, Leq), so the proto would skew.

### [T5<->T2] THE MASK BLOCKER AND THE SCAN-UTILIZATION QUESTION ARE THE SAME QUESTION

Authoritative record: **`mask_wip/README.md`** (parked 2026-08-25). Read it before
touching masking; the summary below only exists to point at it.

**The blocker is SYNCHRONIZATION, not capacity or placement.** A mask needs one
value per KV tile that DIFFERS on the last tile of each request, and that value
must both vary per tile AND advance in lockstep with `qkt`. Nothing does both:

| mechanism | varies/tile | coupled to qkt | result |
|-----------|-------------|----------------|--------|
| `RepeatRef(x, ref=qkt)` | NO | YES | runs, over-masks every earlier tile |
| `FlatmapCounter` | YES | NO | **deadlock ~9,000** (5 variants) |
| `FilterLastTile`+`FlatPartition` | YES | NO | **deadlock 10,120** (furthest: activity to CC 5,118) |
| `Scan` over qkt's axis | YES | YES | **not tried** |

> `BinaryMap` does not couple its inputs, and neither does `FlatPartition`'s
> control: matching tile COUNTS is not enough to keep two independently-generated
> ragged streams advancing together.

**Why Scan was not taken -- and why this is a T2 question:**

> Scan is the only operator both stateful AND driven by its input stream, so it
> would work. But its state is a **scalar => S = 1 context**, measured at **27%
> utilization vs 100% at S>=4**; and because the mask gates `qkt` through the
> multiply, that throttles the whole cascade **~3.7x**. Scalar state cannot be
> folded into more contexts, so interleaving cannot fix it.

=> **Whether a Scan-based mask is shippable depends entirely on whether a 3.7x
cascade cost from an S=1 scan is acceptable.** That is exactly the question the
T2 scan-interleaving measurements are meant to answer. The two workstreams are
not independent.

**Cost of shipping unmasked** (the arithmetic-error magnitude): ~510 junk slots of
27,104 KV positions = 1.9% aggregate, concentrated in the last tile per request:

| seq length | denominator error |
|-----------|-------------------|
| 1000 | ~3% |
| 100 | ~28% |
| 33 | **~2x** |

**The real fix is hardware:** tiles carrying their own valid extent, honored by
`RowWiseMax`/`RowWiseSum`/`P@V`. Masking is needed ONLY because those three
reductions mix lanes; element-wise ops never contaminate real positions.
`SetOffset` already attaches an offset to K/V tiles -- it just does not propagate
through the matmul or get honored by the reductions. A lane-index compare opcode
does NOT help: mask generation was never the bottleneck.

**Masking is NOT in the current tree.** Zero mask usage in
`dynamic_combined_elasticy.py` / `flashattn.py`; all 5 configs run with 0 mask
nodes. The builders are parked as files in `mask_wip/` (4 py files, ~4,450 lines)
plus hwsim branch `feature/2d-maskrow` (worktree `hwsim-mask`). The primitives
that ARE in-tree and tested: `MaskCol` end-to-end, U64 Sub/Mul/AddConstant arms,
`HwSimCounter.bsv` `&&&` operand-order fix, `ReconfigurableMetaUnit.bsv`
counter.recv wiring, `Tag_FlatMapCounter` routing.

=> the 136,216 "masked layer" figure is from the parked branch, NOT reproducible
from the current tree.

### [T5/METHOD] THE MASK IS NOT UNVALIDATED -- THE LAYER FLOW CANNOT VALIDATE IT

"The masked FA layer runs at 136,216" means it **fits and drains**. It does NOT
mean the numbers are right, and that distinction was being lost.

**Two simulators; neither does both jobs:**

| | dfsim (`hwsim-df`) | Bluesim (BSV fabric) |
|---|---|---|
| scale | one operator / one cascade | **whole layer** |
| arithmetic | **REAL** | **MOCKED** |
| PnR / placement | no | yes |
| answers | "is the math right?" | "does it fit and drain?" |

**The layer path cannot compute real numbers, by construction:**
- `dynamic_combined_elasticy.py:256` -> `"mock_bf16": True`
- `ReconfigurableIOUnit.bsv:103` -> "Reader mode children **(stubs)**" -- readers
  synthesize data rather than loading weights

**The mask math IS proven, at cascade scale** -- 6 dedicated oracles among the 36
numeric tests in `hwsim/src/hwsim/hwsim-df/flash_attention_numeric_test.rs`:

    padding_mask_excludes_garbage_from_both_max_and_denominator   (:882)
    causal_mask_from_counter_2d_is_lower_triangular               (:983)
    masked_position_leaves_the_cascade_result_unchanged
    decomposed_mask_chain_matches_the_fused_form
    mask_chain_is_st_transparent_to_the_data_path
    masked_cascade_matches_the_real_positions_alone

plus a negative control, `flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer`.

=> **The gap is not "masking is broken". It is that structural validation exists
at layer scale, numeric validation exists at operator scale, and the two do not
overlap. A wrong-but-draining cascade is indistinguishable from a correct one.**

**dfsim at LAYER scale is the missing overlap, and it is now reachable.** An older
note claimed `pnr --dfsim` "silently simulates nothing" because `run_dfsim_only`
had no callers. **Stale**: it is called at `pnr.rs:170`, and the comment there
records the two bugs that were fixed -- the flag was never set (fixed in
`args.rs`), and once set the child aborted because unlicensed Symbolica permits
one instance per machine (fixed by going in-process). `run_flow.py -d` exposes it
and writes `dfsim_graph.json` / `dfsim_trace.jsonl`.

Caveat from the flow docs: "Default dfsim hex uses **random f32 placeholders** for
AddressReaders" -- a DATA substitution, not mocked arithmetic. Real weights must
be supplied for an end-to-end correctness claim.

### [T3] RESOLVED BY CONTROL: capacity diagnosis CONFIRMED; batch 16 has a SECOND bug

The batch-32 control on the FRESH binary settles the attribution:

| run | binary | batch | rank=15 stalls | min sets_free | MMU 0/1/2 | deadlock |
|-----|--------|-------|----------------|---------------|-----------|----------|
| original | stale | 32 | yes | 6, 9 | 8192/8192/8192, 4 ET | 16,744 |
| **ctrl** | **fresh** | **32** | **4** | **6** | **8192/8192/8192, 4 ET** | **16,325** |
| inter_b16 | fresh | 16 | **0** | 90+ | **468/4096/468, ET 0/4/0** | 7,799 |
| rows_q16 | fresh | 16 | 0 | 90+ | -- | 8,069 |

1. **The binary was NOT the cause.** Fresh reproduces stale to within 2.5%
   (16,325 vs 16,744), consistent with the debug-rule schedule perturbation. The
   **capacity exhaustion is real and reproducible on a good simulator.**
2. **The batch-16 remedy DID work for its target**: 0 rank=15 stalls, sets_free
   back to 90+ from 6.
3. **Batch 16 exposed a SECOND, independent bug**: QKV no longer completes.

So this was sequential bug discovery, not a wrong diagnosis.

**Bug #2 localized -- needs hidden 512 AND batch 16 together:**

| config | hidden | batch | QKV MMUs | verdict |
|--------|--------|-------|----------|---------|
| small @ b16 | 128 | 16 | 256/256/256, 4 ET each | OK (nums rescaling ACTIVE) |
| inter @ b32 | 512 | 32 | 8192/8192/8192, 4 ET each | OK |
| **inter @ b16** | **512** | **16** | **468 / 4096 / 468, ET 0/4/0** | **2 of 3 stall** |

**My `nums` expert-histogram rescaling is CLEARED**: it is active at batch 16 and
small@b16's QKV completes fine. (It was the prime suspect because batch 32 takes
the identity branch, so batch 16 is the first batch where the rescaling runs at
all.)

Note the asymmetry: sid=1 completes its correctly-HALVED 4096 with an EndToken
while sid=0 and sid=2 die at 468. One of three projections works. That points at a
tiling/divisibility interaction, not a dataflow cycle.

### [T3] THE CAPACITY REMEDY FAILED ITS PREDICTION (2026-08-26, FRESH BINARY)

`inter_b16` (hidden 512, batch 16, volume 512, **capwarn=0**) was predicted to
drain. It **DEADLOCKED at 7,799**, and with a COMPLETELY DIFFERENT fingerprint:

| | batch 32 (STALE binary) | batch 16 (FRESH binary) |
|---|---|---|
| rank=15 barriers stalled | **yes**, stored 1024 served 64 | **none** (all rank 1/2/3) |
| `sets_free` | **6, 9** (exhausted) | **90-126** of 128 (healthy) |
| MMU sid 0/1/2 | 8192 / 8192 / 8192, 4 ETs each | **468 / 4096 / 468**, ETs 0/4/0 |
| ET acks | 0 | 2 |
| deadlock | 16,744 | 7,799 |

So there is **no capacity exhaustion at all** now, and instead **QKV itself no
longer completes** -- two of three MMUs stall at 468 flits with no EndToken,
while sid=1 finishes its (halved) 4096 correctly.

**CANNOT ATTRIBUTE: two variables moved at once** -- batch (32 -> 16) AND the
simulator binary (stale -> fresh). This is the same error as deriving a
`head_dim^2` law while `num_heads` was also doubling. The required control is
**intermediate at batch 32 on the FRESH binary**:

- reproduces 16,744 with rank=15 exhaustion  => batch 16 introduced the new failure
- also stalls at 468                         => the BINARY did, and the entire
  capacity diagnosis was measured on a broken simulator

Until that control lands, treat as OPEN:
- the 1024-tile / 1024-capacity coincidence (may be real but unconfirmed as *the* cause)
- "hidden 512 is placeable at batch 16" (pnr says yes; the sim says no)
- the batch-vs-hidden volume law's role in the DEADLOCK (the law itself is a
  static fact from out_shape and is unaffected)

**What survives regardless** (pnr/config-derived, no simulator involved):
`volume = batch * hidden_dim / 16`; the barrier sits downstream of a num_heads
re-expansion (PromoteOuter 64 tiles -> Bufferize 1024); 0 of 9 crossings are
spurious; phase 4 uses 31 of ~32 PMU tiles; batch does not change num_contexts;
`rows = query_per_kvhead` sizes the scan state row axis.

### [METHOD] EVERY SIM NUMBER FROM 2026-08-26 IS SUSPECT: STALE BINARY

    b_sim binary : 2026-08-26 09:19:49
    BSV newer    : Select.bsv 11:21, ReconfigurableIOUnit.bsv 11:21,
                   HwSimCounter.bsv 10:45

`mkPackedConfigsSmoke` re-encodes `instructions.hex` against CURRENT BSV while
`build/bin/mkModernHeteroSystemTest_b_sim` decodes at whatever it was built from.
So the hd32 DEADLOCK at 16,744 and the scan throughput table both need re-running
on a fresh binary before being quoted.

**Why it went unnoticed:** `git diff HEAD` on those three files is EMPTY. The
11:21 touch was a REVERT restoring committed content -- so content matches HEAD
while the binary still predates it and was built from the in-between state. Diff
cleanliness is NOT a staleness check. The check is:

    find src -name '*.bsv' -newer build/bin/mkModernHeteroSystemTest_b_sim

**Also unverified:** no config completed end-to-end in this session. The small
model ran to CC 257,459 without terminating (vs 136,216 masked / ~156,000
unmasked, both prior-session) and was killed. Unexplained; re-run on the fresh
binary first before treating it as a regression.

**Operational note:** do not `pkill -f mkModernHeteroSystemTest_b_sim` -- it
matches orchestration scripts that merely contain that string in a `pgrep`
wait-loop, and killed the whole queue. Same reason not to write
`while pgrep -f "<string in this script>"`: it matches itself. Poll the binary
mtime against the newest source instead.

**Findings NOT affected** (derived from pnr/config, not the sim): the
`batch * hidden_dim / 16` volume law, the barrier-on-the-expanded-side diagnosis,
batch not buying contexts, and `query_per_kvhead` being the row-axis knob.

### [T3] INTERMEDIATE (hidden 512) IS PLACEABLE AT BATCH 16 (2026-08-26)

The capacity law `volume = batch * hidden_dim / 16` predicted it and the sweep
confirms it, `HWSIM_PLACER_SEED=20260825`:

| batch | contexts | barrier vol | verdict |
|-------|----------|-------------|---------|
| 32 | `[2x1, 1x2]` | **1024** | OVERFLOW x3 |
| **16** | `[2x1, 1x2]` | **512** | **PLACEABLE** |
| 8 | -- | -- | pnr FAILED rc=1 (separate issue) |

Note contexts are UNCHANGED at `[2x1, 1x2]` across all three, confirming again
that batch does not feed contexts. Halving batch halves the barrier volume and
buys placeability without touching contexts.

### [T2] WHAT INTERLEAVING IS ACTUALLY FOR (and why FA utilization is ~1/L)

The per-KV-tile dependency chain is genuinely serial:

    m(k)       = max(m(k-1), rowmax(k))          needs m(k-1)
    rescale(k) = exp(m(k-1) - m(k))
    l(k)       = l(k-1)*rescale(k) + rowsum(k)   needs l(k-1) AND m(k)
    O(k)       = O(k-1)*rescale(k) + pv(k)       needs O(k-1) AND m(k)

But `m(k+1)` needs only `m(k)`, NOT `l(k)`/`O(k)`, so the three recurrences run
pipelined at an offset and total time is `K * max(L_m, L_l, L_O)`. The cascade is
bounded by the slowest SINGLE recurrence, each latency-bound at one step per
L ~ 15-20 cycles. Confirmed by measurement: the three streams' active windows
overlap (m 8284-11625, O 9239-11197, l 8287-11732).

**Contexts are NOT an accelerator.** S is DETERMINED by state size
(`ceil(head_dim/16)`), not chosen. A bigger head_dim means more physical tiles of
work per step; contexts are what keep that work costing L instead of S*L:

| head_dim | S | O cost per step WITH contexts | WITHOUT |
|----------|---|------------------------------|---------|
| 16 | 1 | L | L |
| 128 | 8 | L | **8L** |

So contexts PRESERVE performance as the model grows; they do not make a
fixed-size model faster. m and l always hold exactly one 16x16 tile (`[1,1]`), so
they cost L per step always -- nothing to interleave, nothing lost.

**=> single-problem utilization is stuck at ~1/L, inherently.** No context work on
m/l can change that.

**The parallelism is in a different axis: BATCH.** There are up to 64 independent
batch rows, each with a fully independent m/l/O recurrence. B of them sharing the
scan pipeline would give ~B/L utilization, and the hardware already allows it
(`MAX_SCAN_CONTEXTS = 256`). The measurement that batch 64 leaves contexts at
(1,1,1) means **the compiler maps batch to an outer streaming axis rather than to
scan contexts.** That is the missed opportunity and the real lever.

**Blocker (the plan's highest-flagged risk):** `Select` shares `rg_step`/`rg_mx`
across contexts, so concurrently-active contexts must present the SAME trip
count -- but batch rows have RAGGED KV lengths. `ELASTICY_UNIFORM_TOKENS` already
exists (`dynamic_combined_elasticy.py:488`) and pads all requests to one length,
which would satisfy the invariant at the cost of wasted work on short sequences.
That is the experiment to run.

### [T2] BATCH DOES NOT BUY SCAN CONTEXTS (measured 2026-08-26)

`ELASTICY_BATCH` sweep on the SMALL model, `HWSIM_PLACER_SEED=20260825`:

| batch | pnr | contexts | verdict |
|-------|-----|----------|---------|
| 32 | rc=0 | `[3 x 1]` | PLACEABLE |
| 64 | rc=0 | `[3 x 1]` | PLACEABLE -- **batch DOUBLED, contexts UNCHANGED** |
| 128 | - | - | graph FAILED: list index out of range |
| 256 | - | - | graph FAILED |

**Batch is an outer axis; it does NOT become Scan contexts.** The docstring at
`dynamic_combined_elasticy.py:148` is the explanation: in DECODE the running max
is `[1,1]` taken from a `[1,tile_seq_len]` score block. The scan state's row axis
is **1** (one decode token per sequence), so:

- **m and l can NEVER get contexts in this decode layer.** Row axis pinned at 1;
  column axis structurally 1 (a per-row scalar -- running max / running sum).
  Neither batch nor head_dim moves them.
- **Only the O accumulator can**, via `ceil(head_dim/16)`: `[1,head_dim]`.
- `tile_seq_len` is capped at 16 by the online-softmax path (beyond that the
  running max becomes a broadcast ACROSS hardware sub-tiles), so it is not a
  lever either.

=> **The only variable that moves contexts is head_dim, and only for O.** There is
no quick knob that demonstrates interleaving on the small model; it requires
small-vs-intermediate on the O accumulator with m and l as controls.

**RETRACTS** an earlier claim in this session that `tile_n = 64` would give m and
l 4 contexts each. That assumed the prefill builder's `[tile_n, 1]` state shape;
the decode builder's is `[1,1]`. The batch=64 run refutes it directly.

**Also:** batch is hard-capped at **64** by the expert-routing fixture
(`dyn_tiling/expert_routing/..._b64/...npz`, sliced to `actual_batch_size`; 128
overruns it), independent of the capacity law. And `actual_batch_size` is now
`ELASTICY_BATCH`, with the hardcoded `nums` expert histogram generalized to scale
proportionally to any batch (exact sums verified for 8/16/32/64/128/256).

### [T3] hd32 DEADLOCK ROOT CAUSE: rank-15 barrier on a 1024-tile stream, capacity is 1024 (2026-08-26)

Config: hidden 512, head_dim=32/heads=16, `HWSIM_PLACER_SEED=20260825`.
DEADLOCK at 16,744.

**PMU on-chip capacity = `SETS_C(128) * FRPS_C(8)` = 1024 entries**
(`elasticy/src/Parameters.bsv:2-3`).

`HWSIM_DEBUG_SPLICES=1` -> 9 spliced boundary PMUs, **0 spurious** (all cross a
genuine final-phase boundary, 11 contexts -> 5 phases). Volumes:

| crossing | prod | out_shape | tiles |
|---|---|---|---|
| ctx1->10 | Broadcast#204 | 1x1x1x2x32 | 64 |
| ctx4->5/6 (x4) | Broadcast#208/#209 | 1x32x1x1x1x2 | 64 |
| **ctx7->8** | **TiledRetileStreamify#317** | **`<none>`** | **1024** (from ^1 Bufferize#315 = 1x32x16x1x2) |
| **ctx7->8** | **TiledRetileStreamify#355** | **`<none>`** | **1024** (^1 Bufferize#353) |
| **ctx7->8** | **TiledRetileStreamify#358** | **`<none>`** | **1024** (^1 Bufferize#356) |
| ctx9->10 | Bufferize#423 | 1x8x2x32 | 512 |

**Three 1024-tile crossings; three wedged barriers** (`PMU[3,4]` stored 1024
served 64 `sets_free=6`; `PMU[1,1]` stored 1024 served 88 `sets_free=9`;
`PMU[0,8]` stored 1088 served 1088 `sets_free=6`). Exact correspondence.

**Mechanism.** `splice_boundary_pmu` (`phased_pnr.rs:354`) HARDCODES `rank = 15`.
rank 15 is a sentinel: "blocking / release-on-end-token" mode
(`BSV_PMU.bsv:3995`), i.e. hold the producer's ENTIRE stream. A stream of
exactly 1024 tiles cannot be held by a 1024-entry PMU with any room to operate:
the barrier fills, backpressures its producer, and the end token it is waiting
for can therefore never be produced. Closed cycle.

**Why nothing caught it: the volume is DROPPED before the decision is made.**
`Flatten` and `TiledRetileStreamify` do not populate `meta.out_shape` -- both the
crossing producers and their immediate upstreams report `<none>`; the last known
shape is 2 hops up. So `plan_phases` splices a full-hold barrier with NO volume
information. The capacity check is not merely missing, it is impossible at that
point in the pass.

**Note this is NOT genuinely dynamic.** 1024 is a static product. The `<none>`
is a metadata propagation gap, not a `DynN` extent.

**Fix options, in preference order:**
1. Propagate `out_shape` through `Flatten` / `TiledRetileStreamify`, then have
   `plan_phases` refuse to place a rank-15 barrier on a stream that exceeds
   `SETS*FRPS`, choosing a phase assignment that keeps prod+cons together
   instead (no barrier needed => no capacity problem).
2. Weight the phase-packing objective by crossing VOLUME, not just tile-count
   capacity, so heavy edges do not become phase boundaries in the first place.
3. Split one logical barrier across N PMUs (N*1024 capacity). Fabric is tight
   (39 needed vs 32 seen earlier), so this may not fit.
4. Spill to off-chip (`oc_free=512` sets * 8 = 4096 entries, currently
   `spilled=0`). Contradicts "no off-chip before neighbors" -- last resort.

**Ruled out:** deleting spurious barriers (there are none), and lowering the rank
on a GENUINE crossing (semantically invalid -- the consumer group is not
configured until its phase, so it cannot accept incremental releases).

### [T2] SCAN INTERLEAVING IN A LAYER: direction yes, magnitude NOT attributable

Config: hidden 512 via **head_dim=32 / heads=16**, `HWSIM_PLACER_SEED=20260825`.
(hidden 512 via heads=32/head_dim=16 keeps head_dim AT the tile size and turns
the multi-tile machinery OFF; head_dim=32 is the smallest config where it runs.)

**Contexts, from the config actually used by the run (ground truth):**
three `SelectConfig`s with `num_contexts:` **1, 2, 1**. Each has exactly ONE
output (`output_idx: 0`) and one `feedback_input_idx: 1`.

| stream | contexts | flits/step | step period | flits/cyc |
|--------|----------|-----------|-------------|-----------|
| sid=42 | 1 | ~1 | ~16 cyc | 0.063 |
| **sid=43** | **2** | **4** | ~19.5 cyc | **0.205** |
| sid=44 | 1 | ~1 | ~23 cyc | 0.049 |

Burst micro-structure of sid=43 (all 44 size-4 bursts, all on ONE pid):
`10357, 10358, [gap 2], 10360, 10361` then the next burst at 10377 -- two tight
pairs, ~19-20 cycle period.

**WHAT IS SOLID:**
- The multi-context stream moves more flits/cycle (0.205 vs 0.063 / 0.049).
- **Step period is comparable (~16-23 cyc) across all three streams**, so
  contexts do NOT shorten the recurrence. Interleaving buys THROUGHPUT, not
  LATENCY -- wall-clock per step is unchanged by design, which is exactly why a
  span comparison can never show the effect.

**WHAT IS NOT ESTABLISHED: why 4 flits/step and not 2.** Contexts account for 2x
of the ~3.3x flits/cycle. The remaining 2x is unexplained.

To settle it: build the sid -> graph-node mapping for sid=43 and determine
whether the flit count includes BOTH the Select->PMU state write and the
PMU->Select feedback read. Note a "2 contexts x 2 directions" story does not
close either -- sid=42 at 1 context would then show 2 flits/step, and it shows 1.

#### THREE retracted explanations of this ONE number -- stop guessing, measure

1. **"2 contexts = 1.7x faster"** (from flits/span). Confounded: streams have
   different step counts, so a shorter span meant a shorter scan, not a faster
   one. **Never compare spans across streams.**
2. **"S=4"** (from burst size 4). The config says 2. **Never infer num_contexts
   from burst size** -- flits are >=1 per context per step.
3. **"2 contexts x 2 flits/context"** and **"2 output streams (next/prior)"**.
   Both were arithmetic reconciliations of 2 against 4, not measurements. The
   second is refuted by the config: each Select has exactly ONE output.

   => For contexts, grep `num_contexts:` in the PackedConfigs used by THAT run
   (check mtime vs the run log). For latency, the step period is reliable. For
   throughput ATTRIBUTION, neither suffices -- you need the sid->node mapping.
   If you cannot attribute a factor, report it as unattributed.

**Incidental, relevant to the deadlock:** sid=43's mean inter-burst gap is 38.3
vs a median of 15 -- the scan is **input-starved** on a minority of steps, not
recurrence-bound.

**This config is qualitatively healthier than the head_dim=16 one:**

| | head_dim=16 (1 ctx) | head_dim=32 (contexts 1,1,2) |
|---|---|---|
| MMU sid0/1/2 | 8192 / **6802 (never ended)** / 8192 | **8192 / 8192 / 8192, 4 EndTokens each** |
| Select streams | **no traffic at all** | 210 / 206 / 168 data flits |
| deadlock | 11,313 | **16,744** |

QKV fully completes and attention starts -- the first time the Scans have run
inside a layer at all.

### [T2/T1] CYCLE BUDGET: a full-layer drain is ~56 HOURS of wall clock -- pick a smaller demonstrator

Weights scale as `hidden_dim^2`, so per QKV projection:

| config | heads | head_dim | hidden | weight tiles/proj | vs small |
|--------|-------|----------|--------|-------------------|----------|
| `SmallerQwen1_5b` (real) | 8 | 16 | 128 | 64 | -- |
| "small layer" used all night | 16 | 16 | 256 | 256 | 1x |
| **multi-context demonstrator** | 16 | **32** | **512** | 1,024 | **4x** |
| `Qwen1_5b` full (real) | 16 | 128 | 2048 | 16,384 | **64x** |

The small layer drains at 136,216 cycles, so if runtime is weight-bound the FULL
layer needs **~8.7M cycles**. Measured simulator speed is **44 cycles/sec**, i.e.
**~56 hours per full-layer run**.

**This retires a false alarm.** The full-layer run reached CC 125,306 -- only
**1.4%** of a drain -- and got ~65% of the way through QKV alone (254,568 of
~393,216 MMU flits). So "130k cycles and flash attention never ran" is exactly
what the arithmetic predicts, NOT evidence of a bug. Do not read "the Scans never
executed" at full scale as a Scan problem.

**Consequence for demonstrating scan interleaving:** the smallest config with
`num_contexts > 1` is `heads=16, head_dim=32` -> hidden 512, 2 contexts,
**~545k cycles ~ 3.4 hours**. `head_dim=32` with 8 heads is not an option -- the
downtiler needs `num_heads` to be a multiple of the 16-wide tile (retile x-dim
would be 8). So hidden 512 is the target; the full layer costs 16x more wall
clock per answer and is not a debug loop.

Note hidden 512 (head_dim=32) is intermediate in SCALE but is NOT a real model
shape -- real Qwen is head_dim=128. It demonstrates the mechanism, not the model.

#### Scan utilization at full scale: NOT MEASURABLE from that run

All three Select-hosting streams show **no traffic of any kind** -- not even
`Tag_Reconfig_Fragment`:

```
sid42,PMU (1 ctx) -> NOTHING     sid43,PMU (8 ctx) -> NOTHING     sid44,PMU (1 ctx) -> NOTHING
```

What ran was the **QKV projection matmuls** (also MMU groups): sid0 pushed
131,072 flits and ended. So "attention ran" was wrong. Scan-interleaving evidence
still rests only on `mkScanLoopUtilizationS1/S4/S8` (27% / 100% / 100%) and the
standalone `flash_attention_full_cascade_multictx_s4` fixture (S=4, drains at
cycle 2,094).

### [T1] FIXED (partially): RMSNorm fast-path buffer takes the FULL layer 6x further

**The fix, landed and default-on:** `Bufferize(rank=1)` + `Streamify` + `Flatten`
on the fast branch of `qkv_gen.py::rms_norm`. Software only -- no fabric change,
no interconnect change, config-only iterations.

**On the REAL target** (full big layer, `head_dim=128`, 8 Scan contexts):

| | baseline | with fix |
|---|----------|----------|
| terminal | DEADLOCK ~21,000 | **DEADLOCK 125,306** (6x further) |
| PMU `served` | 24, frozen | **15,456** / 2,120 / 2,112 |
| streams that EndToken | 0 | **15** |
| matmul throughput | -- | **131,072 flits, stream completed** |
| placement | -- | clean: `Tag_Bufferize` 47 -> 51, contexts `[1,1,8]` intact |

On the hidden-512 bisection point: 5,994 -> 11,313, `served` 24 -> 2048,
delivering interconnect ports 25 -> 60.

**It does NOT drain.** At 125,306 all four schedulers still report
`is_finished: 0` and `Test complete` never prints, so this is a real deadlock,
not a completion. (Do not cite "ET acks: 0" as evidence either way --
`DEBUG_RECONFIGURABLEIOUNIT` was 0 in that binary, so it is a compiled-out
display.)

#### The bug class, and how many instances exist

Reduce-and-re-expand reconvergence with an unbuffered fast path. `N =
hidden_dim/16` is the re-expansion factor (`RepeatStatic.count`), and the only
buffering on the fast branch was ~25 tiles of interconnect credit. Counting sites
whose factor exceeds that separates every config exactly:

| config | repeat factors | sites > 25 | result |
|--------|---------------|------------|--------|
| hidden 256 | 1, 2, **16** | **0** | drains |
| hidden 512 | 1, 2, **32** | 2 | deadlocked |
| full layer | 1, 2, 8, **128** | 2 | deadlocked |

**Exactly 2 genuine sites, both `rms_norm`, both fixed.** My first detector keyed
on path-length gap and flagged 9; 7 of those had factor 1 (benign diamonds), and
buffering them is what overflowed the 4-port group budget. Detector retargeted to
walk forward from a big `RepeatStatic` (`HWSIM_RECONV_BUFFER`, opt-in) -- still
too broad (6 sites, since each re-expansion feeds Q/K/V), so the STeP-level fix
is the default path.

#### Residual wedge: RETRACTED diagnosis, corrected below

**WRONG (retracted):** I claimed `sid81`'s `Promote rank 1` "must gather 248
tiles before emitting" and therefore needed PMU backing. `Promote` does not
gather at all -- it is purely streaming. Its entire body is

```bsv
let st_out = (st >= rank) ? st + 1 : st;
output_message <= Tag_Data tuple3(data, st_out, t_st);
```

one tile in, one tile out, no FIFO, no state beyond `rank`. So the 248-tile group
length is irrelevant to it, and "gather without PMU backing" was not the
mechanism. Caught by Nathan, not by me.

**CORRECTED:** `sid81` consuming ~30 and producing 0 is ordinary backpressure
from downstream, and the whole tail is dry:

```
sid48 Flatten x2 (30) -> sid81 Promote (0) -> sid80 Reshape (0)
  -> sid19 Bufferize+Flatten+Promote (0) -> sid52 Broadcast+Bufferize (0)
     -> sid3 CU RepeatStatic(x128)+UnaryMap (0)
     -> sid55 BinaryMap+Broadcast+Flatten (0)
```

That tail is the **second (post-attention) RMSNorm**: `sid52` broadcasts `x` to
the statistic re-expansion (`sid3`) and to the multiply (`sid55`). Attention
itself COMPLETED (MMU sid0: 131,072 flits, EndToken; 15 streams ended), then the
second norm never received anything. `sid48` halting at ~30 flits is consistent
with filling a FIFO behind a consumer that refuses from the start.

**Open question:** which of `sid81 / sid80 / sid19 / sid52` refuses first. All
four report zero production, so emission counts cannot separate them. `Promote`
is the one candidate with NO tracing at all (`DEBUG_PROMOTE 0`), and per T12 that
is a one-file flip -- which is the cheapest way to settle it. Note `sid19` and
`sid52` both contain a `Bufferize`, which DOES gather, so the gather hypothesis
may still apply to one of THOSE -- just not to the `Promote`.

**Standing lesson reinforced:** I asserted an operator's behaviour from its name
and its position in a stalled chain instead of reading its implementation. Read
the BSV before claiming a mechanism.

### [T1] 2026-08-26: fast repro found; cause is LAYER WIDTH, not the Scan (see the RESOLUTION block below first)

**Bisected from the WORKING config instead of debugging the broken one.** Only
`head_dim` varies (`ELASTICY_HEAD_DIM`, which also pins heads=16 so the
downtiler doesn't panic); config-only + hex re-encode, no fabric rebuild.

| point | Select contexts | outcome |
|-------|-----------------|---------|
| `hd=16` | `1,1,1` | CC **151,786**, 7 end-token acks, **0** deadlocks (killed manually; healthy) |
| `hd=32` | `1,1,`**`2`** | **DEADLOCK at CC 6,312**, 0 acks |

**TWO contexts is enough.** Reproduced twice bit-identically (pipelined run +
the bisection script's own run), so it is deterministic. This replaces the
~40-minute big-layer repro with a ~6-minute one.

Signature is identical to the big layer — `rank=15 served=0 stored=25`, plus
three `rank=2` at `served=24, sets_free=0`. The healthy `hd=16` run by contrast
shows `served=512/576/1024`: stalls that *clear*. "Full PMU" alone is not the
tell; **`served` frozen** is.

The deadlock dump localizes it: 10 IO units unfinished, **every one with empty
input FIFOs** (starved), including all three SelectGen groups at `(0,7)`,
`(0,3)`, `(5,9)`. A file-driven SelectGen can only stall if its *output* is
blocked, so this is downstream back-pressure — not missing selector data
(selectors do open and load `numLines=32`).

#### Not the cause (each eliminated by measurement, not argument)
- **The graph / the lowering.** The *exact* hd32 graph DRAINS in `hwsim-df`
  (`pnr --dfsim-only`: `elapsed cycles = 181322`, clean `End`), and dfsim's
  `Select` really does implement `num_contexts` (it has a 1-vs-2-context
  numeric test). dfsim uses unbounded FIFOs and untimed dataflow, so this
  separates "graph is right" from "hardware wedges".
- **The `Select` operator.** Two new tests, both PASS at 2 contexts:
  `mkSelect2CtxSkewTest` (arrival skew — feedback FIFO deliberately empty) and
  `mkSelect2CtxBackpressureTest` (output un-acked for 60 cycles, so `fb_ctx`
  can run ahead of `out_ctx`). Every pre-existing multi-context test pre-fills
  all three FIFOs, so neither dimension had coverage. `PROBE_A` also settles a
  question worth writing down: **step 0 DOES fire with the feedback FIFO
  empty** — the three `mkWire` reads in `compute` do not gate it.
- **Multi-context in the full fabric.** `flash_attention_full_cascade_multictx_s4`
  (3 Selects at `num_contexts: 4`) completes at **cycle 2094**; all 9 FA
  fixtures drain. Multi-context is not broken in general.
- **Port mapping.** `decodeMetaUnitIndices` maps trigger/feedback/ctr_max onto
  logical 0/1/2 exactly as `ReconfigurableMetaUnit` wires them, even though the
  working fixture and the decode layer use different physical permutations.
- **ctr-path tile sizing** — my own wrong turn, recorded so nobody repeats it.
  The ctr `RepeatStatic`/`Flatten` carry `tile_size [16,16]` on a stream whose
  logical tile is `[1,1]`, which looks like a smoking gun. It is not:
  `scale_shape` maps logical→physical and a logical `[1,1]` **is** the 16x16
  physical tile, so the old and new expressions coincide. The change is kept on
  intent grounds only and is a **no-op at 2 contexts**.

#### What IS unique to the failing case
`simple_step_perf_parser.rs` splits on whether the **scanned axis is statically
sized**:
- **static** → synthesize a `Literal` (real BSV `mkAR_Const`) carrying the trip
  count. `visit_literal` sizes its burst from `compute_scan_invocations`
  (outer × fold), so contexts are accounted for.
- **dynamic** → wire the real ctr stream through, and `downtiler.rs` then
  inserts `RepeatStatic(num_contexts)` + `Flatten` to replicate it ×S.

Every passing multi-context fixture takes the **static** path — the s4 fixture
has 3 `Tag_AR_Const`, `Counter max: 4`, and **zero** `RepeatStatic`. The decode
layer is the only graph on the **dynamic** path, and only its multi-context
Select reaches the ×S replication. **That path is exercised by no passing test
anywhere in the tree.**

And `flashattn.py` already documents the precondition being violated:

> "Ragged lengths are safe here only because each Scan gets a single control
> context: `Select` shares its step counter and trip count across
> concurrently-active contexts, so with S > 1 the contexts in one round would
> all have to agree on the count."

`head_dim > 16` makes S > 1, so the decode layer violates its own stated
precondition. `Select.bsv` even carries a `$display` for the disagreement
("concurrent scan invocations with different trip counts").

**Corollary — a whole class of experiments is invalid here.** Padding seq lens
uniform *in Python* cannot test this: elasticy synthesizes reader payloads
(CompileLayer blanks `file_path_id`), so Bluesim's ctr values never come from
the Python data at all. That is exactly why the earlier padded-uniform
big-layer run came back bit-identical — it was a no-op, not a refutation.

#### ROOT CAUSE (2026-08-26): layernorm reconvergence on a credit-bounded fast path

Walked the chain from the frozen readers to the unit that refuses them. The
structure, in StreamIDs from the failing config (identical in the working one):

```
IO sid0 --Broadcast--> CU sid0(UnaryMap) -> CU sid1(Accum,rank1) -> CU sid2(UnaryMap)
      |                        -> CU sid3(UnaryMap, RepeatStatic N) --> MUL_BF16 operand A
      |-> MUL_BF16 (PMU sid44) operand B      [direct, 1:1]
      \-> PMU sid78  Bufferize rank:15        [barrier]
```

That is **RMSNorm/LayerNorm**: `x * rsqrt(mean(x^2))`. Both operands of the
multiply descend from ONE reader. The statistic path reduces a row to a scalar
(`Accum`) and re-expands it (`RepeatStatic N`), so it must swallow **N** tiles
before emitting anything -- while those same N tiles queue on the direct branch.
**`N` = `hidden_dim / 16` = tiles per layernorm row** (NOT `num_heads` -- that
was my first reading and it is wrong). Confirmed on all three configs by the
emitted `RepeatStatic num_repeats` on `CU sid3`:

| config | hidden_dim | N | result |
|--------|-----------|---|--------|
| heads 16, head_dim 16 | 256 | **16** | drains |
| heads 16, head_dim 32 | 512 | **32** | deadlock 6,312 |
| heads 32, head_dim 16 | 512 | **32** | deadlock 5,994 |

Both independent routes to `hidden_dim = 512` give N = 32; the drainable config
gives N = 16. Credit space absorbs ~25 tiles, so **16 < 25 < 32** -- the boundary
lands exactly where measured, on both routes.

The direct branch has no buffer. `PMU sid44`'s group carries `pmu1: Invalid`, the
group input FIFOs are plain depth-2, and `FIFO_CAP` is 2 -- so the only thing
absorbing `x` while the statistic is computed is **interconnect credit space**:
`INTERCONNECT_CREDIT_SLOTS = 14` (`Interconnect/InterconnectTypes.bsv`). Measured,
that absorbs ~25 tiles: the reader freezes at exactly `tiles=25`, and the barrier
holds exactly those 25.

**25 >= 16 but 25 < 32.** That is the whole 256-works / 512-deadlocks boundary,
and it explains every observation at once:
- readers frozen mid-walk with EVERY internal gate open (a blocked Broadcast
  branch, seen from inside the reader);
- the freeze indices not moving with KV sequence length (these are weight
  streams; N comes from `hidden_dim`);
- `served` frozen at 24/25 regardless of placement or context count;
- the anti-pattern being present in the WORKING config too (same 7 rank-15
  barriers, same 51 Bufferizes) -- structure necessary, N sufficient;
- the Selects never being CONFIGURED: the Scan stage is in a later phase that is
  never reached.

**Why adding a buffer does not work here.** Both placements were tried and
measured:
- A new single-node PMU group per edge: pnr cannot place it --
  `needs 39 PMU tile(s) but only 32 available` (9 edges), or 34 for 7 edges.
- Reusing the free `pmu1` slot in the multiply's own group (capacity-neutral,
  `buffer_edge_in_place`): places, but codegen then panics
  `group 122 in-degree 5 exceeds usable_ports=4` -- the group only has 4 ports.

So the fix has to either shrink the demand (fewer heads per phase; or a graph
change so `x` is re-read rather than reconverged) or widen the resource that is
actually short.

**Under test at hand-off:** `INTERCONNECT_CREDIT_SLOTS` 14 -> 48, with
`CreditCount` widened `UInt#(4)` -> `UInt#(7)` (4 bits tops out at 15, so 48
would silently wrap -- check this if the result looks strange). This is the
one-line version of "widen the resource that is short".

#### THE FIX, AT THE RIGHT INSERTION POINT (2026-08-26)

`qkv_gen.py::rms_norm` is where the reconvergence is authored: `in_i` feeds BOTH
the `pow2 -> RowWiseSum -> rsqrt` statistic chain AND the final `BinaryMap`.
Added a `Bufferize(rank=1)` + `Streamify(repeat_factor=[1])` + `Flatten` on the
fast branch, behind `ELASTICY_BUFFER_NORM_FASTPATH`. `rank=1` buffers ONE LOGICAL
tile, which after downtiling is exactly the `hidden_dim/16` physical sub-tiles
the reconvergence needs.

**The insertion point was the whole problem.** Emitted pre-pack, it just works:
pnr places it, `Tag_Bufferize` count goes 51 -> 55, codegen succeeds, no capacity
failure and no port failure. Compare the five post-pack splice attempts, which
died on "needs 39 PMU tile(s) but only 32 available" and
"in-degree 5 exceeds usable_ports=4". Post-pack there is no tile or port budget
left; pre-pack the packer budgets for it like any other node. **My earlier
conclusion that "the structurally correct fix does not fit the fabric" was wrong
-- it fits fine when the packer is allowed to plan for it.**

Progression on hidden 512, 1 context (all real watchdog fires):

| config | wedge | rank-2 `served` |
|--------|-------|-----------------|
| no buffer, 14 credits (default) | 5,994 | **24, frozen** |
| no buffer, 48 credits | 9,862 | up to 512 |
| **buffer + 192 credits** | **11,543** | up to **2048** |

PMUs serving thousands where they were frozen at 24, and the run now passes the
10,000-cycle STATUS print. Still `SELECT_CFG=0` (Scan stage not reached) and
still not draining.

**Attribution gap:** that last row has BOTH the buffer and 192 credits, because
the binary was still the 192-credit one when the graph change landed. An
isolation run -- buffer alone on the DEFAULT 14-credit fabric -- is what
separates them, and is the number to trust. In flight at hand-off.

#### ISOLATION: the buffer does the work, the credit bump is unnecessary

| config (hidden 512, 1 ctx) | wedge | rank-2 `served` |
|---------------------------|-------|-----------------|
| no buffer, 14 credits (stock) | 5,994 | **24, frozen** |
| no buffer, 48 credits | 9,862 | 512 |
| buffer + 192 credits | 11,543 | 2048 |
| **buffer alone, 14 credits (stock)** | **11,313** | **2048** |

The buffer alone reproduces the combined result, so credits add ~2% and are
**not needed**. `INTERCONNECT_CREDIT_SLOTS` stays at 14 -- no hardware change.

**Method note:** I tested the credit bump before the graph fix, which
contaminated the one measurement I needed and cost a 30-min rebuild to undo. The
graph change is config-only; the hardware parameter was the only thing forcing
re-elaboration. Software fix first.

Residual wedge at 11,313: a `rank=15` barrier at `served=8 stored_on=64` and a
`rank=2` at `served=0 stored_on=53`, while other feeders serve 1,696-2,048.
`qkv_gen.py` contains further reduce/re-expand pairs (`Accum` at ~104, ~155,
~365; `RepeatStatic` at ~48) -- check whether the next wedge is the same
reconvergence pattern before assuming a new mechanism.

#### FLOW FRAGILITY worth fixing on its own: SelectGen file ids shift

Adding 4 `Bufferize` nodes shifted every `SelectGen.file_path_id` (baseline
`90/91/92` -> `99/100/101`), and `SelectGenHelper.bsv:133` `$fatal`s on a missing
file. So the sim died at CC 181 with `SELECTGEN: cannot open 101.hex` -- which
looked like yet another mystery exit until grepped for the right string. The
selector `.hex` files are hand-maintained and committed, keyed by a node-derived
id, so **any graph edit silently renames what the fabric asks for.**

Worked around by copying the baseline's selector content order-preserving
(`90->99, 91->100, 92->101`, which also matches `output_idx`), which keeps the
comparison clean since numerics do not matter here. The real fix is to make the
id stable or to generate the files from the graph.

Note the existing files are ALSO short of what the config asks for (`90.hex` has
4 lines, `91/92.hex` 1 line each, against `tensor_shape [32,1,1]` = 32 lines).
A short selector is silent; only a missing one is fatal.

#### OPEN TOOLING ANOMALY: silent exit at a fixed cycle (blocks the 192 result)

The 192-credit build's simulation **exits `rc=0` at exactly CC 6,621, with the
fabric still busy and no terminal message** -- no `Test complete`, no
`DEADLOCK DETECTED`, no `$fatal`, no stats dump. Byte-identical log across
repeated runs (35,380,xxx B), so it is deterministic, and interconnect traffic in
the final window is heavy (1,530 lines in CC 6,400-6,600), so it is NOT the idle
state that follows `all_done`.

Ruled out:
- **cycle budget** -- `-m 3000000` changes nothing, still 6,621.
- **STACKFIX** -- same result via `make b_sim` (which preloads it) as via the
  bare binary. My "missing STACKFIX" theory was wrong.
- **wall-clock kill** -- the 48-credit binary stopped at 6,728 and this one at
  6,621, both reproducibly; and the old 14-credit binary ran 151,786 cycles for
  ~35 min under the same target.
- **`// [timeout_minutes=0.00001]`** on `mkModernHeteroSystemTest` -- nothing in
  `res/` or `scripts/` reads it.

Arithmetically 6,621 = 5,621 + 1,000, which matches the FSM's
`await(all_done); repeat (1000) noAction;` -- i.e. it LOOKS like the layer
drained and only the final displays were lost. But the activity histogram says
the fabric was still busy, which contradicts that. **Do not report the 192-credit
config as draining until this is resolved.** Next probe: drive the sim through
the tcl interface (`-c 'sim run; puts [sim time]'`) and query `all_done`
directly, rather than inferring it from displays.

The **48-credit** result does not depend on this: its wedge at CC 9,862 came
from a real watchdog fire (with the full `sched_*.is_finished` dump) during the
`b_all` run, so `5,994 -> 9,862` and `served 24 -> 512` stand.

#### Credit value NOT landed as a default

`INTERCONNECT_CREDIT_SLOTS` is restored to **14** in the tree. Raising it is a
3.4x (or 13x) area cost on every link and is really a workaround for missing PMU
buffering on reconvergent paths, so it is the user's architecture call, not a
silent change. To reproduce either experiment, one line each in
`src/Interconnect/InterconnectTypes.bsv`:

```
typedef 48  INTERCONNECT_CREDIT_SLOTS;   with  typedef UInt#(7) CreditCount;
typedef 192 INTERCONNECT_CREDIT_SLOTS;   with  typedef UInt#(9) CreditCount;
```

`CreditCount` MUST be widened alongside: `UInt#(4)` tops out at 15, so anything
larger silently wraps. Full fabric rebuild each time (~40 min).

#### THE FORMULA, CONFIRMED ON ALL FOUR CONFIGS INCLUDING THE REAL TARGET

`N` = `hidden_dim / 16` = tiles in one layernorm row = the emitted
`RepeatStatic num_repeats` on `CU sid3` (the re-expansion after the layernorm
`Accum`). The fast branch of that reconvergence must be buffered for `N` tiles,
and the only thing buffering it is interconnect credit space, which at
`INTERCONNECT_CREDIT_SLOTS = 14` absorbs ~25 tiles:

| config | hidden_dim | N (measured `num_repeats`) | 25 vs N | result |
|--------|-----------|---------------------------|---------|--------|
| heads 16, head_dim 16 | 256 | **16** | 16 < 25 | **drains** (CC 151,786) |
| heads 16, head_dim 32 | 512 | **32** | 32 > 25 | deadlock 6,312 |
| heads 32, head_dim 16 | 512 | **32** | 32 > 25 | deadlock 5,994 |
| **full layer**, head_dim 128 | **2048** | **128** | 128 >> 25 | deadlock ~21,000 |

Four configs, two independent routes to 512, and the real target -- all
consistent, with no free parameters. The full big layer's `CU sid3` really does
carry `num_repeats: 128` (its config's only repeat factors are 1, 2, 8, 128), so
**the real target needs > 128 credits**, which is why 48 was never going to be
enough for it and why `192` is the right number to test.

This also retires the "MLP row = 4*hidden/16" guess I made a moment earlier: the
128 comes from `hidden_dim = 2048` in the full model, not from a 4x MLP
expansion. The formula is just `hidden_dim / 16`.

#### CONFIRMED BY EXPERIMENT: the buffer is interconnect credits (2026-08-26)

Raised `INTERCONNECT_CREDIT_SLOTS` 14 -> 48 (and widened `CreditCount`
`UInt#(4)` -> `UInt#(7)`; 4 bits tops out at 15, so 48 would silently wrap).
Full fabric rebuild, same graph, same placement seed. The barrier's own counters
moved exactly as the model predicts:

| credits | barrier `stored_on` | barrier `served` | wedge |
|---------|--------------------|------------------|-------|
| 14 | **25** | **0** | CC 5,994 |
| 48 | **64** | **8** | CC 9,862 (still moving traffic at 6,728) |

So the quantity that was pinning the reader at 25 tiles IS interconnect credit
space: give it more and it absorbs 64 instead of 25, the barrier starts
releasing (`served` 0 -> 8), and the failure point moves out by ~65%. That is a
monotonic knob on the exact resource the model names, which is much stronger
evidence than the structural argument alone.

The PMU service counters make the size of the improvement obvious. `served` was
frozen at exactly 24 on every rank-2 feeder at 14 credits; at 48 the same units
serve **hundreds**:

```
14 credits:  served=24  (frozen, every rank-2 feeder)
48 credits:  PMU[0,6] served=512  PMU[0,3] served=264  PMU[0,4] served=200
             PMU[0,0] served=64   PMU[0,2] served=45
```

That is the whole early-stage pipeline moving instead of stopped, so credits were
the binding constraint at the first wedge -- not merely correlated with it.

It is **not yet a full fix**: the layer still wedges later (CC 9,862), and
`SELECT_CFG` is still 0, so the Scan stage is STILL not reached.

**Caution on my own next-step reasoning:** I predicted the next limit would be an
MLP row of `4*hidden/16 = 128` tiles. The emitted configs do not support that --
the only `RepeatStatic num_repeats` values present are `1, 2, 16` (hd16) and
`1, 2, 32` (the 512-wide configs). There is no 64 or 128, so 48 credits should
already cover every reconvergence in this graph, and the 9,862 wedge is probably
a DIFFERENT mechanism rather than a deeper row. Verify before spending another
rebuild on credits. The model predicts why -- the next
reconvergence is the **MLP/FFN row**, `4 * hidden / 16 = 128` tiles at
hidden 512, which 48 credits cannot hold either. `INTERCONNECT_CREDIT_SLOTS =
192` (with `CreditCount` -> `UInt#(9)`) is the next test and should clear both if
the model is right.

**Caveat on what this fix costs.** Credits are per-link interconnect buffering,
so 192 slots is a large area cost, and it is really a workaround for missing PMU
buffering on reconvergent paths. The principled fix is a `Bufferize` on the fast
branch, which does not fit (see the two failed placements above). Treat a
credit bump as a demonstration vehicle, not a design decision.

**Falsifiable prediction worth checking next**, cheaper than more rebuilds: the
requirement should scale as `max over reconvergent pairs of (row length in
tiles)`. So `hidden 256` (layernorm row 16, MLP row 64) should need >64 credits
and already drains at 14 -- which means the MLP path there is either buffered by
a real PMU or its rows are shorter than I think. Check the emitted
`RepeatStatic num_repeats` values in the hd16 config (they are 1, 2, 16 -- no
64), i.e. confirm whether the MLP reconvergence exists in this graph at all
before trusting the 128 number.

#### MEASUREMENT CAVEAT that invalidates part of this session's comparisons

The `SELECT_HB`/`AR_HB` heartbeat **rules** perturb bsc's schedule even with
their `$display` compiled out, because a value-based `` `define X 0 `` still
elaborates the rule. Evidence: the hidden-256 control drains to CC 151,786 on a
binary without them, but **deadlocks at 9,753** on a binary with them (that run
did get further structurally -- `SELECT_CFG=2`, `step0 fired=2`, so the Scan
stage is reached at 256 and never at 512).

Consequences:
- Any fix must be compared against a baseline built from the SAME sources.
- The reader-state readings above came from an instrumented binary; the
  *structure* they revealed is corroborated by the configs, but exact cycle
  numbers from those runs are not comparable to clean-binary numbers.
- The heartbeats should be wrapped in `` `ifdef `` (definedness-tested) rather
  than a value define, so the default build is byte-identical. Patch staged at
  `$SP/patch_ifdef_hb.py`.

#### WHAT THE REPRO NOW LOOKS LIKE, AND WHAT IS LEFT (2026-08-26, end of session)

**Fast repro (no fabric rebuild, ~15 min end to end):**
```
export ELASTICY_HEAD_DIM=16 ELASTICY_NUM_HEADS=32   # hidden 512, ONE context
python3 scripts/run_flow.py dynamic_combined_elasticy_fa -c
python3 scripts/run_flow.py dynamic_combined_elasticy_fa -p
cd elasticy && make lightning TOPFILE=<PackedConfigs.bsv> TOPMODULE=mkPackedConfigsSmoke
./build/bin/mkModernHeteroSystemTest_b_sim        # DEADLOCK at ~5994
```
`ELASTICY_NUM_HEADS=16` is the healthy control (hidden 256). Always gate on the
`instructions.hex` md5 CHANGING -- `run_flow.py` exits 0 on stage failure, and
pnr can exit 1 while leaving a valid older config in place, which silently
re-runs the previous experiment. That guard caught two would-be false results
this session.

**Instrumentation now in the tree** (all flags committed at 0; flip one file
thanks to T12): `SELECT_CFG`/`SELECT_HB` in `Select.bsv`, `AR_HB` in
`mkAR_Linear`. `AR_HB` is the useful one -- it prints every gate of `rule run`
plus `tile_counter` and the index/extent vectors. Do NOT read `output_message`
in either heartbeat: it closes a scheduling cycle (`G0041`). Rules must also
precede all methods/subinterfaces in a BSV module (`P0032`).

**What the reader heartbeats show at the wedge** (identical in every failing
variant -- hidden 512 at 1 context, at 2 contexts, and with KV sequences cut to
a single tile):
```
sid=0 opened=1 meta=1 rgReady=1 rgLoad=0 done=0 pend_et=0 tiles=25  idx=[0 0 0 25] ext=[1 1 2 32]
sid=1 opened=1 meta=1 rgReady=1 rgLoad=0 done=0 pend_et=0 tiles=181 idx=[0 5 0 21] ext=[1 32 1 32]
sid=2 ... tiles=181   sid=3 ... tiles=181   sid=9 ... tiles=4
```
Every internal gate is OPEN. The readers are not parked -- they are presenting
output and not being acked, frozen mid-walk. `sid=0` stops at exactly **25**
tiles and the `rank=15` barrier holds exactly those 25, so that barrier is fed
directly by that reader. **The freeze indices do not move when KV sequence
length changes** (31 tokens/1 tile per request deadlocks at 5912 with the same
25/181), so this is NOT KV volume -- those extents come from `hidden_dim`.

**The structure at the wedge** (from the config, via StreamIDs not coordinates):
```
IO sid0 reader --Broadcast--> CU sid0
                          |-> PMU sid44  MUL_BF16 BinaryMap   (also fed by CU sid3)
                          \-> PMU sid78  Bufferize rank:15    (barrier)
```
`PMU sid44`'s group is the one PMC that reports `pmu=1 mu1=0 cu1=0` -- PMU done,
compute stuck. Its second operand comes from `CU sid3`
(`UnaryMap` + `RepeatStatic num_repeats=32`), and the barrier has room
(`sets_free=123`, holding 25), so **the branch refusing the reader at 25 tiles is
the multiply, starved on its CU-side operand** -- not the barrier.

**Still-open question:** why `CU sid3` (fed by `CU sid2`) stops producing. That
needs the same heartbeat treatment for compute units that `AR_HB` gave readers;
static tracing is exhausted.

#### Fix attempts this session, and why each failed

1. **Gate the sibling operand of any multi-input consumer that receives a
   boundary barrier.** Implemented (`HWSIM_GATE_SIBLING_OPERANDS`, off by
   default). Spliced 2 barriers, ran, **still deadlocked (6071)**. It missed the
   real edge: the multiply and its reader are both `order=0`, the same context,
   so that edge is not a context crossing and was never in the candidate set.
2. **Fan-out sibling rule** -- if any branch of a fan-out is a barrier, gate the
   siblings (`HWSIM_GATE_FANOUT_SIBLINGS`). First cut was unbounded: 65 splices,
   cascading through barriers it had just added. Narrowed to "gate only siblings
   transitively downstream of the barrier" -> exactly 7 splices. But pnr then
   **cannot place it**: `needs 34 PMU tile(s) but only 32 available`, plus a
   `group out-degree 5 exceeds usable_ports=4` panic. **The structurally correct
   fix does not fit the 4x10 fabric.**
3. **Spurious-barrier theory.** Crossings are computed over 11 raw contexts and
   phases are then packed 11 -> 4, so a crossing landing inside one final phase
   would need no hold. Checked with `HWSIM_DEBUG_SPLICES=1`: all 7 splices cross
   a real final-phase boundary (`1->10`, `4->6` x2, `7->8` x3, `10->11`).
   **No spurious barriers.** Dead.
4. **Volume.** Cutting KV sequences to one tile per request changes nothing
   (deadlock 5912, same fingerprint). Dead as a KV-volume story.

**And the structure is NOT the differentiator:** hd16 (works) and the 512-wide
config (fails) have the *identical* 7 rank-15 barriers and 51 Bufferizes -- the
barrier/fan-out anti-pattern is present in the working layer too, exactly as the
earlier retraction in this file said. So the anti-pattern is necessary, not
sufficient; something that scales with `hidden_dim` decides it.

**Recommended next step:** heartbeat the compute units (`UnaryMap`/`BinaryMap` in
`ModernComputeUnit`) the way `AR_HB` heartbeats readers, and answer why `CU sid3`
stops. Everything upstream of that is now measured; that one link is the last
unknown on the chain.

#### RESOLUTION OF THE VARIABLE (2026-08-26): it is WIDTH, not contexts

`head_dim` conflates two things, so I added `ELASTICY_NUM_HEADS` to separate
them. Holding `head_dim=16` (ONE context) while doubling `num_heads` to 32 gives
the SAME `hidden_dim=512` as the failing point. That completes a 2x2:

| heads | head_dim | hidden_dim | Scan contexts | boundary PMUs | result |
|-------|----------|------------|---------------|---------------|--------|
| 16 | 16 | 256 | 1 | 7 | **healthy** -- CC 151,786, 7 ET acks |
| 16 | 32 | 512 | **2** | 9 | DEADLOCK @ 6,312 |
| **32** | **16** | **512** | **1** | **7** | **DEADLOCK @ 5,994** |

The third row is verified 1-context (three `num_contexts: 1`) and has the same 7
spliced boundary PMUs as the healthy config, and it still dies -- same cycle
region, same fingerprint (`rank=15 rel_on_et=1 served=0 stored_on=25`,
`rank=2 served=24`).

**So the multi-context Scan is NOT the cause.** Everything downstream of that
idea is dead with it: the ×S dynamic-ctr replication, `adapt_scan_fold_operand`,
the `Select` guard/schedule, the `Literal`-vs-dynamic-ctr split. Those paths are
still genuinely BSV-untested (worth a fixture on their own merits) but they do
not cause this deadlock. The controlling variable is **layer width**
(`hidden_dim` 256 -> 512), i.e. tiles per stream.

**The graph structure is identical across all three configs**: same stream-ID
census (CU 32, IO 13, MMU 6, PMU 85, max id 84, against
`MAX_STREAM_IDS_PER_TYPE = 105`), same 11-colour DAG, same 13 cross-colour
edges, same 4 phases. Only tensor extents differ. So this is purely a
volume-per-stream effect, not topology.

#### Per-source emission timeline on the 1-context failure (the useful part)

`IC_STATS` snapshots every 256 cycles; for each output port, the CC at which
`DELIVERED` stopped growing:

| stopped by CC | delivered | CONS_STALL | port | what it is |
|---------------|-----------|------------|------|------------|
| 256 | **6** | **0** | (3,9)0 | `AR_Linear` sid 0,IO -- out_shape [1,1,2,32] = 64 tiles |
| 256 | **6** | **0** | (5,0)0 | `AR_Linear` sid 1,IO -- [1,32,1,32] = 1024 tiles |
| 256 | **6** | **0** | (7,0)0 | `AR_Linear` sid 2,IO -- 1024 tiles |
| 256 | **6** | **0** | (1,9)0 | `AR_Linear` sid 3,IO -- 1024 tiles |
| 256 | **6** | **0** | (5,9)0 | `AR_Linear` sid 5,IO -- [32,1,1,1,1] = 32 tiles |
| 256 | **6** | **0** | (0,5)0 | `AR_Linear` sid 9,IO -- [1,8,4,32] = 1024 tiles |
| 256 | **6** | **0** | (7,9)0 | `SelectGen` sid 8,IO |
| 256 | **6** | **0** | (0,7)0 | `KVRead` sid 11,IO |
| 768 | 7 | **5221** | (3,6)1 | first real backpressure victim |
| 768 | 32 | 0 | (2,8)0, (2,6)0 | these DID finish (32 = full selector) |

**`CONS_STALL = 0` with `STARVED ~5,700` is the whole finding**: nobody ever
refused these sources -- they simply stopped offering. Eight independent IO
sources each emit ~6 tiles inside the first 256 cycles and then sit idle for the
remaining ~5,700, while owing 32-1024 tiles apiece. Every `CONS_STALL` victim
(including the `rank=15` barrier and the `served=24` feeders) appears LATER, at
CC 768-1024, so all of it is downstream.

Note `IC_STATS OUTPUT x y` is in **fabric** coordinates, the same space as a
config's `placement`, so that mapping is valid. (The documented trap is
different: `PMU[x,y]` in the STALLED dumps is PMU-index space, x in 0..3. I fell
into exactly that trap earlier in this session before re-reading the note.)

**Also not the cause:** off-chip credits. In the failing run `rd_grants`
increments at exactly 1024 per 1024 cycles with `rd_stalls` frozen at 797 -- an
idle grant loop spinning after the wedge, not real traffic. The healthy run's
grants are irregular (up to 2/cycle) with growing stalls.

**Next:** the `AR_HB` heartbeat added to `mkAR_Linear` prints every gate of
`rule run` (`opened`/`metaReady`/`raggedReady`/`doneReading`/`pend_et`) plus
`tile_counter` and the index/extent vectors, which says directly which gate
parks a reader after 6 tiles. Note the walker only advances in `ack()`
(`idxV <= nextIdxStaged`), so "not producing" and "not being acked" are the same
state -- but `CONS_STALL = 0` already rules out the ack side, which means the
reader is parked internally. Do NOT read `output_message` in that rule: it
closes a scheduling cycle `set_new_config -> emit_end_token -> heartbeat ->
set_new_config` (G0041).

#### CORRECTION (same session): the Selects never run at all

The framing above ("multi-context Scan is the cause") is **wrong as a causal
claim** and is kept only because the bisection numbers and the eliminations are
still valid. What actually happens:

Rebuilt with `DEBUG_SELECT=1` (verified: the `.so` contains 11 `SELECT_TRACE`
strings, `.so` mtime after the edit) and re-ran hd32 -> deadlock at CC 6312
again, with **zero `SELECT_TRACE` lines**. `Select`'s `compute` rule **never
fires once, for any of the three Selects**. The Scan loops never start, so
neither the ×S ctr replication nor `adapt_scan_fold_operand` can be the
*proximate* blocker — both sit downstream of a wedge that has already happened.

`head_dim` is also **not a one-variable knob**: 16 -> 32 changes contexts
(1 -> 2) *and* `hidden_dim` (256 -> 512) and every tile shape that follows.
The context count is the most salient difference, not the only one. Earlier
wording in this section overstated that.

What the final `IC_STATS` snapshot (CC 6144) actually shows — producers whose
**consumers refuse to accept**, not producers without data:

| port | DELIVERED | CONS_STALL |
|------|-----------|------------|
| `(1,2)0`, `(3,6)0`, `(7,8)0` | 329 each | ~5,200 |
| `(1,3)1`, `(4,6)1`, `(5,7)1`, `(7,7)1` | 3 each | ~5,300-5,900 |

Those are exactly the unfinished PMC groups `(1,2),(3,6),(7,8)` and MMU groups
`(1,3),(5,7),(7,7)`. `(3,4)` — one of the refusing consumers — hosts
`BinaryMap`+`Flatten`+`TakeLast`, i.e. the cascade tail that divides `o_final`
by `l_final`. A `BinaryMap` dequeues pairwise, so with one operand arriving and
the other absent it accepts nothing, and its producer sits at `CONS_STALL`
forever. That is a *consequence* of the Scans never starting, not the cause.

Also eliminated here, on data already in hand:
- **`storage_limit` gate**: `RMU_GATE_BLOCK` count is **0** in both hd16 and
  hd32 (the diagnostic exists and `DEBUG_RMU` is on). Independently confirms
  the earlier "5 -> 16 was bit-identical" result.
- **Space**: every stalled PMU reports `no_space=0`, `has_next_free=1`,
  `in_flight=0`, and `sets_free=87` (hd32) — ready and idle, waiting for a read
  request that never comes. `served` is `cnt_tiles_loaded`, i.e. tiles actually
  handed to a reader: 24, frozen. Healthy hd16 reaches `served=512/576/1024`.
  **"Full PMU" is not the tell; `served` frozen is.**
- **Phase gating**: hd16 and hd32 have identical phase structure (11 colors, 13
  cross-color edges, 4 final phases, Selects at `order_index: 2` in both), and
  hd16 does reach that phase. hd32 splices 9 boundary PMUs vs hd16's 7 — a real
  difference, not yet explained. Note the same tile hosts DIFFERENT groups in
  different phases, so any placement -> group map must be keyed by
  `(placement, order_index)`; keying by placement alone silently overwrites and
  produced at least one wrong reading during this session.

**Open question, and the next thing to run:** is the multi-context `Select` ever
*configured*? A `SELECT_CFG` announce plus a register-only `SELECT_HB` heartbeat
(deliberately not reading the trigger/ctr_max/feedback wires, so it fires on
cycles when `compute` cannot) will separate "never configured" from "configured
but starved", and print the schedule state a wedge freezes at.

#### Fix direction
Get the decode layer onto the proven static path: make the scanned KV axis a
static extent (pad every request to a fixed tile count) so the parser
synthesizes the `Literal`/`AR_Const` ctr. Sanctioned by the plan's milestone 1
("pad to `cache_row_offset_tiled` ... record it as a known limitation") and
*required* by the shared-trip-count invariant anyway. A static ctr must MATCH
the number of KV tiles the data stream actually delivers per invocation, or
Select waits on feedback that never arrives — so uniform padding of the data
and the static count have to be introduced together.

### [T1] Full model deadlock — ORIGIN: PMU sid 0-4 never emit; SelectGens stall behind them

Found with a **per-source emission timeline** (interconnect `src` coords -> sid via
the config's `placement`). This sees what stuck-message analysis cannot: a unit
that stops *producing* leaves no stuck messages.

```
                    PMU sid:   0      1       2      3     4
FA DECODE (works):  emitted   776   1071   13815   425   620    to CC 112k-133k
FULL MODEL (fails): emitted     0      0       0     0     0    NEVER
```

The five rank=2 Bufferizes fed by the three `SelectGen`s **never emit anything**.
So the SelectGens fill them and stall:

```
                       emitted   last CC
FA DECODE (works)      34/68/68  25.5k-33.4k
FULL MODEL (fails)      1/ 2/ 6  224/243/298   <- earliest events in the run
```

Everything else follows in time order: CU sid 10 at CC 297, PMU 38 at 665, MMUs
at ~3.3k, the rank=2 feeders at 12-18k, and the barrier starving at 703. **Those
were all downstream.**

**ELIMINATED 2026-08-25: `storage_limit` is NOT the cause.** Rebuilt the big
layer with all 41 selector-fed Bufferizes at `storage_limit: 16` instead of 5
(config-only, placement identical). Result: **bit-identical deadlock** -- same
cycle 22771, same four STALLED dumps with the same counters
(`stored_on=25/1024`, `served=0/24`, `spilled=233/1679/1680`). It did take
effect: the running simulator echoed `storage_limit: 16` for 48 units (only 2x8
and 1x32 left) and `instructions.hex` was freshly written. So
`codegen_config.rs:1083`'s `unwrap_or(5)` is not the bug, and the RMU input gate
is not what stops the SelectGens.

**ELIMINATED 2026-08-25 (second): ragged trip counts are NOT the cause.**
Padded every request to a uniform KV-tile count (`PAD_UNIFORM_SEQ_LEN=1` ->
`seq_len_tiled` all 128) so that all concurrently-active Scan contexts agree on
the trip count, which is the invariant `Select` requires (it shares
`rg_step`/`rg_mx` across contexts; `Select.bsv:418` errors when they disagree).
This was the highest-flagged risk in the original plan and had a named
mitigation that had never been tried.

Result: **DEADLOCK at 21884 with an identical fingerprint** -- same
`served=0/24`, `stored_on=25/1024`, the same `rank=15 rel_on_et=1` barrier,
spills 1680/229/1634, and **zero** `Select` trip-count errors. The cycle moved
only because uniform-128 is a different workload. So the shared-trip-count
invariant is out.

**Also out, checked and rejected rather than assumed:**
- The post-`SelectGen` `Flatten` rank is **3 in both** layers, so not a
  differentiator.
- `mkKvCacheRead`'s `handle_control_end_tokens` conjunction (both idx and
  seq_len channels must close) -- a real silent-hang mechanism the cache track
  confirmed empirically, but not this bug: per-port stats show both KVRead nodes
  `CONS_STALL` ~6500 of ~9005 cycles having delivered only 10 messages, i.e.
  blocked *sending*, nowhere near end-of-stream. An end-token stall is the
  opposite signature (idle/starved with nothing to send).

**MEASUREMENT TRAP, cost me a wrong cross-reference:** `PMU[x,y]` in the STALLED
dumps is **PMU-index space** (x in 0..3, 4x10 for 36 PMUs); `IC_STATS`'s
`OUTPUT x y port` is **fabric coordinates** (x in 0..8). They are NOT
comparable. Also the STALLED dump is **PMU-only** -- IO units (SelectGen,
KVRead, AR_Linear) never appear in it, so their absence proves nothing.

**Still standing:** the multi-sub-tile Scan fold. `head_dim=16` gives an O state
of [1,16] = **1 context**; `head_dim=128` gives [1,128] = **8**, so only the
full model exercises `adapt_scan_fold_operand`. The same 8 shows up in KVRead's
`out_shape`: `[0,2,8]` big vs `[0,2,1]` small (the leading 0 is a dynamic-axis
placeholder -- outer extent comes from the runtime `seq_len`,
`ReconfigurableIOUnit.bsv:856,1009` -- not a bug). Note the most recent commit on
this branch is "decoder flashattn test constrained to single-tile Scan states",
i.e. multi-sub-tile state was fenced off from testing rather than fixed.

**Next:** minimal repro via `ELASTICY_BATCH=4` on the full model -- keeps
head_dim=128 (8 contexts) while making the run cheap, turning a ~20 min cycle
into a debuggable loop.

**This inverts the reading of the evidence.** The old story was "the SelectGens
fill PMU 0-4 and stall", which needed the gate to block at 6. With the gate
ruled out, PMU 0-4 have 1024 tiles of room and cannot be what stops a SelectGen
after 1/2/6 tiles. So the SelectGens are far more likely stalling on **their own
input**, and PMU 0-4 never emit simply because they never receive enough to close
a rank-2 group. That moves the origin *upstream* of the SelectGens, not
downstream. Next probe: identify what feeds the three SelectGens (trigger/ctr
path) and check whether that producer emitted at all -- the per-source timeline
already shows nothing emitting before CC 224, so the feeder is an IO/reader that
delivered a couple of tiles and stopped.

**Superseded hypothesis (kept for the record): `storage_limit: 5` gates the
selector path.** The RMU input
gate is `rank_count_r <= storage_limit` (`ReconfigurableMemoryUnit.bsv:223`), and
`rank_count_r` increments for every arriving tile with `st >= rank` (rank=2 here).
If each selector tile carries `st >= 2`, the counter saturates at 5 and input
blocks after 6 -- and SelectGen sid 8 emitted **exactly 6**. Deterministic and
placement-independent, matching the observed signature.

Why the earlier `RMU_GATE_BLOCK` probe read 0: it fires only when
`is_for_tile_in` is true, but the selector arrives on `data_input_idx: 1`, which
may not take that branch. **The probe was on the wrong port -- it did not prove
absence.** Re-instrument on the actual selector port before concluding.

**Ruled out along the way:** PMU sid 0-4's Bufferize configs are *identical*
between the two layers (`rank: 2, storage_limit: 5, evict_priority: 4`), so the
difference is in the data/stop tokens, not the config. SelectGen targets all
resolve (no dangling edges). Files 1/2/3 hold 31/32/64 lines against 1/2/6
consumed, so not file exhaustion.

**Two inferences of mine that were wrong, recorded so they are not repeated:**
1. *"A rank=15 barrier gating a multiply is the anti-pattern."* No -- the working
   layer has the identical `barrier -> CU10` pairing with the same live
   co-operand.
2. *"The extra `RepeatStatic(8)`+`Flatten` on PMU sid 1 is the head_dim fold
   breaking the metadata path."* The nodes are legitimate
   (`adapt_scan_fold_operand`, needed when a Scan's state spans
   `fold(d0)*fold(d1)` sub-tiles: 1 for head_dim=16, 8 for 128) and they apply
   **only to `input1`/`input2`**, never to `ctr` or a selector. Also, a PMU group
   hosts up to 3 *co-resident* meta units -- **co-location is not dataflow
   adjacency**, which is how I misread it.

**Next step:** dump the `st` values arriving on PMU sid 0-4's `data_input_idx: 1`.
If they are `>= 2`, `storage_limit` is confirmed and the fix is either a larger
limit on selector-fed Bufferizes or not counting selector tiles toward
`rank_count_r`.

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

### [T2] Scan interleaving: MEASURED 2026-08-25 — 27% -> 100%, knee at S=4

`make lightning TOPFILE=test/SCU/ScanLoopIntegrationTest.bsv TOPMODULE=mkScanLoopUtilizationS{1,4,8}Test`
(first time these have ever been run; all three pass their thresholds):

| contexts | emissions | window | utilization |
|---|---|---|---|
| 1 | 8 | 29 cyc | **27%** |
| 4 | 32 | 32 cyc | **100%** |
| 8 | 64 | 64 cyc | **100%** |

S=1 emits 8 tiles in 29 cycles, i.e. a loop round trip of L ~ 3.6 cycles and
utilization ~ 1/L -- purely latency-bound. S=4 emits 32 in 32: **one per cycle,
structurally full**, so 4 contexts is exactly enough to hide the recurrence. S=8
is still 100% with no degradation, confirming extra contexts just queue rather
than thrash -- and S=8 is precisely the FlashAttention [32,64] O-state fold at
hardware tile 16, i.e. our case.

**So interleaving is worth 3.7x on a Scan loop, and the decode layer currently
gets none of it**: every FA Scan runs at `num_contexts=1`, in the 27% regime.
Three such loops are on FA's critical path, which is the concrete utilization
headroom.

**Scope caveat:** this is one Scan loop in isolation, not a whole-layer number.
Layer-level gain depends on what fraction of the critical path is Scan
recurrence, so it bounds the win rather than predicting it. It does, however,
retire the [T2] point-3 caveat below: `num_contexts=1` is now *measured* to cost
3.7x, not merely suspected.

### [T2-orig] Is FA vs naive apples-to-apples? — still no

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

### [T5] Masking — GH#3. REAL PREDICATE, 8 NODES, PLACES AND ROUTES (2026-08-25)

**Current state: `MaskCol`, 8 nodes, no memory source, PnR clean, run pending.**

```
count(n) = [ (offset+1) + (n_tiles-1)*tileN ] - n*tileN      # base is per-request
mask     = MaskCol(count)                                     # ONE node
qkt'     = qkt*mask + (mask-1)*BIG                            # unchanged
```

Correct because `offset = num_tokens % tileN` is the 0-based column of the last
valid token and `seq_len_tiled = ceil((num_tokens+1)/tileN)` (the +1 being the
newly generated token). On the ragged tile `n == n_tiles-1` so `count ==
offset+1`; on any earlier tile the second term is >= tileN and `MaskCol` clamps
to all-ones. Every intermediate is non-negative, which matters because hwsim
lowers U64 as **unsigned** -- and every immediate must be a Python `int`, since
`sim/__init__.py` emits the integer `constant` field for ints and
`constant_float` for floats while the U64 arms read only the former.

**`MaskCol` was the primitive that was wanted all along.** `MaskRow` exists but
emits a `[rows,1]` row selector, and padding runs along the KV axis =
dimension 1 of a `qkt` tile. Added: proto field 31 (free in **both** diverged
copies), `map_fn.MaskCol`, emitter arm, hwsim parser arm reusing
`Operation::MaskRow`, plus a U64 `Sub` arm. **No BSV config-union change**, so
iteration is minutes rather than a 35-min rebuild.

**Two design errors worth not repeating:**
1. *Counter2D was never needed for decode.* GH#3 covers two masks: **causal**
   (prefill, S x S grid, `j <= i`, genuinely needs both logical tile
   coordinates) and **ragged padding** (decode, one row of score tiles, needs a
   per-tile *count*). Conflating them sent me down index arithmetic. Counter2D
   is still right for causal and still 3/5 plumbed.
2. *I built the full 14-node correct predicate before proving any real predicate
   could reach hardware.* The right order is a minimal end-to-end spike to find
   the plumbing gaps cheaply, then the correct version. Seven gaps surfaced one
   at a time, each only visible after the previous was fixed.

**Counterintuitive result:** `MaskCol` is node-*fewer* but PMU-*heavier* than the
ramp-from-ROM version, because the ramp came from an IO reader which costs no
PMU. "Fewer nodes" and "fits the fabric" are not the same axis.

**Sizing was solved by coloring, not by node count.** `LOAD/KCACHE/VCACHE/ATTN`
were all one color = one phase needing 38 PMU against 36. The fix was
`BUILD_STATIC_META = 12` (the 2 MetadataGen sources + their 2 Flattens), which
breaks the `8 -> mask -> 8` cycle that had been forcing two colors into one
phase. Plus the per-request `base` reformulation above, worth the last 1 PMU.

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

### [T1] BIG LAYER — hard eliminations from 2026-08-25 night session

Read the WHOLE `STALLED` line, not a filtered subset. It says:

```
no_space=0  rank=2  in_flight=0  has_next_free=1  oc_alloc=0
served=24  stored_on=1024  sets_free=0  oc_free=512  vp_free=512
```

**This is NOT a capacity or allocation problem, and I wasted a long stretch
treating it as one:**
- `no_space=0` — not out of space.
- `has_next_free=1` — a free slot is ALREADY secured; it can store.
- `in_flight=0` — not waiting on neighbour space-responses.
- `stored_on` is a CUMULATIVE tile count, not occupancy. `sets_free=0` is a
  consequence of buffering a lot, not the blocker.

The real symptom is **`served=24`**: three rank-2 PMUs buffered ~1024 tiles and
released 24. Their rank-2 groups never CLOSE — they wait on a stop token that
never arrives. `PMU[0,0]` (rank=15, `served=0`, `rel_on_et=1`) is the same story
one level up. So the blockage is on the **serve/read side**, not write/allocate.

**ELIMINATED (each by a measured run, not by argument):**
- `storage_limit` 5 -> 16: bit-identical deadlock.
- Ragged trip counts (padded to uniform): bit-identical.
- Placement (seeded): identical.
- On-chip capacity / off-chip escalation: `no_space=0`, `has_next_free=1`.
- **The neighbour space-request protocol.** Added a 1000-cycle timeout
  (`phase6e`) and a stale-response drain (`phase6f`) — a full rebuild each.
  BOTH NEVER FIRED (`SPACE_TIMEOUT: 0`, `STALE_GRANT: 0`) and the deadlock was
  byte-identical (cycle 21098, same 4 dumps). `in_flight=0` already said this;
  I should have read it first. Changes reverted; saved in scratchpad as
  `BSV_PMU_with_space_fixes.bsv`.
- Selector `.hex` exhaustion: files are clean (31/32/64 well-formed 128-bit
  lines), and `tensor_shape [32,1,1]` is IDENTICAL in the small and big layers.

**MEASUREMENT TRAPS that cost real time here:**
- `PMU[x,y]` in STALLED dumps is **PMU-index space** (x in 0..3); `IC_STATS`
  `OUTPUT x y port` is **fabric coordinates** (x in 0..8). NOT comparable.
- STALLED dumps are **PMU-only** — IO units (SelectGen, KVRead, AR_Linear) never
  appear, so their absence proves nothing.
- `IC_STATS DELIVERED` at a group's port is the count for whatever unit drives
  that port — NOT the unit you care about. `config_6` is
  `SelectGen -> Flatten(rank 3) -> Broadcast` all in ONE group, so its
  `DELIVERED:6` is the **Broadcast's** output, not the SelectGen's. The
  SelectGen's own emission is invisible from outside the group.
- `spilled` = `cnt_tiles_sent_neighbor` (successful neighbour sends), NOT failed
  off-chip attempts. `oc_alloc` is the field that distinguishes "off-chip never
  attempted" from "attempted and wrote nothing".

**WHERE TO RESUME.** The selector group emits `DELIVERED:6` with
`CONS_STALL:0` and `STARVED` ~20800 of ~21000 cycles: nothing blocks it and it
offers almost nothing. Since that number is the Broadcast's, the open question is
what the intra-group chain actually produces. `mkSelectGen`'s `stream` rule emits
`numLines` entries with `st=2`, and `st=3` on the last — so 31 entries for
1.hex — into a `Tag_Flatten` with **rank 3**. Whether a rank-3 Flatten is correct
for a 3-dim `[32,1,1]` stream is UNVERIFIED and is the next thing to check.
Seeing inside the group needs `DEBUG_RECONFIGURABLEIOUNIT` (currently 0), i.e.
one instrumented rebuild — which is exactly what [T12] makes cheap.

### [T12] Decentralize DebugFlags — DO THIS BEFORE THE BIG DECODE LAYER

**Agreed scope (2026-08-25): Tier 1 only. Tier 2 explicitly NOT doing.**

Sequenced: finish the in-flight mask run and show masking complete -> **commit**
-> T12 -> then the big decode layer.

**Why.** Flipping ONE debug flag forces a full ~61-module, 30-40 min rebuild,
because every file depends on all 76 flags. Measured:

| | |
|---|---|
| files including `DebugFlags.bsv` | **79** |
| files actually using a `_DISPLAY` | **56** (23 include it for nothing) |
| flags defined | **76** |
| flags a typical file uses | **1** (`HwSimCounter` 1, `BSV_PMU` 1, `ReconfigurableMemoryUnit` **0**) |

Each file takes a dependency on 76 flags to use one. This cost a large part of
2026-08-25: three flag flips, three full rebuilds.

**Step 1 — remove the 23 unnecessary includes.** Files that include
`DebugFlags.bsv` and use no `_DISPLAY` macro. Find with:
```
comm -23 <(grep -rl "DebugFlags.bsv" src test | sort) \
         <(grep -rlE '`[A-Z_]+_DISPLAY' src test | sort)
```
Mechanical, no semantic change.

**Step 2 — split into per-module headers.** One flag (or one subsystem's flags)
per header, so a module depends on what it uses. Flipping
`DEBUG_HWSIMCOUNTER` should then invalidate `HwSimCounter.bsv` and its
instantiation chain (~10-15 modules) instead of all 61.

**Honest limit:** ancestors still rebuild. `HwSimCounter` ->
`ReconfigurableMetaUnit` -> PMU -> System cascades regardless. What this
eliminates is the ~70 unrelated siblings, which is most of the cost.

**Tier 2 (runtime `$test$plusargs` channels) — NOT DOING.** Recorded only so the
tradeoff is not rediscovered: it would make flag flips cost zero rebuild, but
compile-time `!= 0` gating is exactly what lets bsc fold `$display` away, which
is what keeps production sims fast (see [T8]). Runtime flags keep every display
in the binary. The two-level resolution (compile-time master `DEBUG_ENABLE` +
runtime channels) is the better end state but is a deliberate design change, not
a mid-debug edit.

### [T11] Silent-fallback and packer bugs found 2026-08-25

- **`MASK_ROW_BF16` -> `Opcode::AddBf16`** (`fabric_builder.rs:127`, explicitly
  commented "no mask op in rustsim yet"). The full fabric opcode set has no mask
  primitive and no select: Add, Sub, Mul, Div, Lt, Max, Min, Exp, Pow, Cos, Sin,
  Leq, Modulo, Negate, Id, Square, Tanh, Matmul, MatmulT, ScaleAdd, Silu. Same
  family as the catch-all that was silently sending MAX/LT/LEQ to `AddBf16`
  (fixed earlier). **Not a blocker for us** -- `mkALU` is a stub (MUL_BF16 adds),
  so no Bluesim value is real; what must be right is the node's dataflow,
  latency and stop tokens.
- **`phase_concat` fit-guarantee assert** (`phased_pnr.rs:1019`). Splitting
  BUILD_STATIC into separate colors makes the phase packer merge six colors into
  one phase and then assert "phase_concat's fit guarantee was violated" -- it
  decided a merge would fit and it did not. Worked around by color choice, not
  fixed.
- **`RandomOffChipLoad.tensor_shape_tiled` truncates to zero.** It computes
  `underlying.shape[-2] // tile_row`, which for the K cache is
  `num_kv_heads // tile_N` = `8 // 32` = **0**. One AR_Linear reader carries
  `tensor_shape 1,0,1,2,8`. Present in both layers, so not the deadlock, but the
  reader's tiling metadata is wrong. Distinct from KVRead's *leading* 0, which
  is a legitimate dynamic-axis placeholder.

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
