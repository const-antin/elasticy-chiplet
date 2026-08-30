> **SUPERSEDED (2026-08-30) — read `START_HERE.md` first.** Kept for history; statements below may be false. This document predates chunked flash decoding draining on the fabric and the C=1 numeric validation.

# Handoff — decode layer does not drain; start here

**UPDATED 2026-08-27 10:10 — read this block, it supersedes §1 below.**

## Current state (naive decode layer, real sidecar data, seed 20260825)

| state | result |
|---|---|
| session start | ran away to CC 229,328, **no terminal line at all** |
| + hwsim `12704b5` (MetaDataGen tag) | `DEADLOCK DETECTED at 38,787` (activity died CC 33,795) |
| + hwsim `790a894` (rank-15 barrier storage_limit exemption) | `DEADLOCK DETECTED at 43,173` (activity died CC **38,181**) |
| reference (a202dd1) | `Test complete at cycle 40,663` |

**38,181 / 40,663 = 94%.** Zero assertions, all 13 sidecars real. Two fixes each
moved it materially closer. It still does not finish.

## THE ONE EXPERIMENT TO RUN FIRST

Nobody has ever cleanly reproduced 40,663 on this machine, so it is **unknown
whether a regression exists**. Both prior attempts were contaminated (fabricated
sidecars; then a stale `graph.pb` from running `-p` alone). Recipe and a
prebuilt worktree are in `FIX_INVENTORY.md` → "Rollback / reapply plan".
`scratchpad/baseline.sh` is a ready-to-run script for exactly this (it was
killed mid-run, never completed).

- **PASSES ~40,663** → real regression. Bisect `FIX_INVENTORY.md`, starting with
  **elasticy `74bc04e`** ("PMU: 32-way parallel heads, II 2.5 → 2.0") — 213 BSV
  lines, the *only* declared functional fabric change in the range, and never
  tested.
- **FAILS** → 40,663 is unreachable here; do not roll back, forward-fix from HEAD
  at 94%.

## Fixes to preserve (all committed)

| repo | sha | what |
|---|---|---|
| elasticy | `b0ab1d1` | assertion messages unconditional. Without this the fabric `$finish`es silently with **exit status 0** and nothing is diagnosable. Most important commit here. |
| hwsim | `b3ac900` | `cut_leading_one` destroyed a real tensor axis on all-ones shapes → `BinaryMap` st-mismatch `$fatal` |
| hwsim | `12704b5` | `IOCfg::MetaDataGen` emitted `Tag_SelectGen` (verbatim copy of the arm above). **Present at `0b7ad4a` too → latent at the old vintage, NOT the regression.** |
| hwsim | `790a894` | reapplies `9adfa54`; `e8ceda8` had reverted it with an **empty commit body** |

Submodules at handoff: elasticy `b0ab1d1`, hwsim `ee0afdf`, step_tl `bf59198`,
all clean. Fabric binary in `elasticy/build/bin` is current (built 21:56 from
`b0ab1d1`); compiler-only changes need no rebuild (~5 min pnr+encode+run).

## Remaining failure signature (at 94%)

Phases 1-8 complete; wedges in the 9→11 output tail. `AddressWriter#173` (the
final output write) receives **zero** flits. 79/118 stream groups end. Seven IO
readers stall at exactly 12 flits each while `sid=7` emits 27,122 and
`sid=10/11` 14,729 — verified real, not a counting artifact. Off-chip reads are
healthy (`rd_grants` 0→41,906, plateauing only when activity dies), so off-chip
is a symptom. PMU capacity is not the constraint (`no_space=0`,
`sets_free=126`, `oc_free=512` on every stalled unit).

---


Written 2026-08-27 ~06:00. Self-contained: you do not need the previous session's
transcript. Read §0 and §1 before running anything.

**Goal (unchanged, from the user):** run decode-layer variants (small and
intermediate, varying batch and other params) **to completion in Bluesim on the
real fabric**, then use those runs to show the `Scan` interleaving works at
reasonable HBM utilization. Everything from **recompiling programs only — no
fabric/BSV changes** (diagnostics excepted). HBM utilization is explicitly
*secondary* until runs finish.

**Status: no config completes.** Not FA, not naive, not at any workload size,
not at any git vintage. Two real bugs were fixed this session; a third is
localized and is the current blocker.

---

## §0. Read this first — do not repeat these mistakes

### 0a. Bluesim's failure signal was broken until commit `b0ab1d1`

Every `$finish`/`$fatal` in the fabric had its only message behind a
`DEBUG_<FILE>_DISPLAY` macro. Since elasticy `635a59a` those macros test
`!= 0` instead of `` `ifdef `` definedness, so a flag at 0 (the default for all
of them) made the assertion **silent**: no stdout, no stderr, **exit status 0**,
log stops mid-flit. Indistinguishable from a deadlock, a slow run, or a run
still in progress.

Fixed in **elasticy `b0ab1d1`**. Four sites still have *no message at all* and
need one written: `SelectGenHelper.bsv:135`, `MetaDataGenHelper.bsv:135`,
`ReconfigurableIOUnit.bsv:1648` and `:2105`.

**Consequence:** any cycle number in `CHECKLIST.md` or earlier report sections
predating `b0ab1d1` is untrustworthy. Re-measure before relying on one.

**Cheap validity check on any run:**
```
./build/bin/mkModernHeteroSystemTest_b_sim -c 'sim run; puts [sim time]; sim step 200'
```
If `sim step` **errors**, the model was *terminated* by an assertion, not wedged.
`-m <cycles>` does not help — the model self-terminates. Note `rule count_cycles`
in `ModernHeteroSystem.bsv` is unguarded, so genuine quiescence is impossible: a
sim that stops has called `$finish`.

### 0b. The input-data pipeline fails silently — this invalidated a whole night

`run_flow.py` stages must run in the order `-c -d -x -p`:

| stage | does | trap |
|---|---|---|
| `-c` | compile → `.npy` tensors | **does not clean `example/out/<prog>/`**, so `.npy` from a previous config survive and `-x` later dies with `op id=70: need 32 stream tiles but npy has only 16 elements` |
| `-d` | dfsim; **writes `dfsim_reader_hex_plan.json`** | `-x` is useless without it |
| `-x` | plan + `.npy` → `<id>.hex` sidecars | if the plan is missing, `stage_hex` prints one stderr line and **returns `True`** — the flow reports "All stages completed successfully" having generated nothing |
| `-p` | pnr → `PackedConfigs.bsv` | — |

`-x` writes into `example/out/<prog>/step/`; **Bluesim reads `<id>.hex` from
`elasticy/`**. Generated files must be copied over.

**Correct recipe:**
```bash
rm -rf example/out/dynamic_combined_elasticy          # no stale .npy
python scripts/run_flow.py dynamic_combined_elasticy -c -d -x -p
cp example/out/dynamic_combined_elasticy/step/*.hex elasticy/
# then encode + run (see §3)
```
**Verify by counting**, never by substituting:
```bash
PC=example/out/<prog>/hwsim/graph/PackedConfigs.bsv
grep -oE "file_path_id: [0-9]+" $PC | grep -oE '[0-9]+$' | sort -un | \
  while read id; do [ -f elasticy/$id.hex ] || echo "MISSING $id.hex"; done
```

I previously "fixed" missing sidecars with `cp 90.hex $id.hex`, fabricating 18
copies of a 260-byte file. **Never do this.** MetaDataGen/SelectGen read those
files and they set dynamic loop bounds.

For `dynamic_combined_elasticy` the plan legitimately covers only 10 ids. Ids
**105/121** are `Tag_KVRead` and **165** is `Tag_AW_Linear` — not saved tensors
(the KV cache starts empty; a writer's file is an output). Zero-init is
defensible there; label it as synthesized.

### 0c. Conclusions WITHDRAWN — do not build on these

All measured with fabricated sidecars, so all void:
- "The true `a202dd1` baseline fails" (its worktree got the fabricated files too).
- The compiler-vs-fabric split that appeared to exonerate hwsim/step_tl.
- The knob-sweep verdicts (`HWSIM_NO_UPSTREAM_BARRIER_SPLICE`,
  `ELASTICY_NO_NORM_BUFFER`).
- The workload ladder (b1_tok1 … b32_tok32).

Also withdrawn on its own merits:
- **"Fabricated data caused the runaway MetaDataGen."** Normalized per cycle the
  rate is unchanged: 115,931/120,501 = 0.96 flits/cycle fabricated vs
  156,523/160,855 = 0.97 with real data. I had compared absolute counts across
  runs of very different lengths.
- **"Flat log rate = looping."** A pipeline in steady state is also flat; only
  the tail decays. Do not infer livelock from flatness alone.
- `ctx=Some(N)` in `HWSIM_SID_MAP` output is the **placement phase**, not scan
  contexts.

---

## §1. SUPERSEDED — was 'the current blocker'; kept for the evidence only

The MetaDataGen-stub reopen loop below is a real latent issue but is NOT the
cause. The actual defect was the codegen mis-tag (hwsim `12704b5`). Also note
`0xaaaaaaaa` is a synthesized value propagating through CU sid=12/13 and IO
sid=7 (stub ALU, synthesizing AR_Linear) — not MetaDataGen garbage, as I
wrongly concluded.

`MetaDataGen` (`IO sid=7`, node `MetaDataGen#99`) emits **156,505 `Tag_Data`
flits, all with the identical payload `0xaaaaaaaa`** — one distinct value —
indefinitely, at ~0.97 flits/cycle, for the whole run. `0xaaaaaaaa` is BSV's
uninitialized-register fill pattern, **not** the 32 genuine metadata values in
the `93/94/95.hex` files that `-x` correctly generated.

So MetaDataGen streams uninitialized data forever, and the layer never
terminates. This is consistent with the other observations: `sched_io.is_finished
= 0` for all four schedulers, and 46 producers having ports with data flits but
zero EndTokens (most upstream: `IO sid=0` at phase 1, plus 4, 5, 7, 8, 9).

### Two concrete suspects, in `src/SCU/elements/ReconfigurableIOUnit.bsv`

**(a) Unguarded reopen loop** — section literally titled "MetaDataGen child (stub)"
(around line 2203):
```bsv
rule kick_open       (!opened && !reconfiguring && configured == CONFIGURED)
    r.open(pathForId(file_path_id));
    // "Don't reset nextIdx here - it should be set by set_new_config"
    opened <= True;
rule stream          (opened && r.ready() && nextIdx < 64 && ...)   // emit; nextIdx+1
rule close_when_done (opened && nextIdx == 64 && ...)  r.close(); opened <= False;
```
`close_when_done` clears `opened`; `kick_open` fires on `!opened` and never
resets `nextIdx`. Nothing prevents an infinite open/close oscillation once a
stream finishes (gated only by `r.open`'s `if (!loading && !isOpen)`).

`git cat-file` confirms this code is **identical at `1d85345` (a202dd1's own
fabric), `635a59a`, `53efc00`, and HEAD** — it predates every commit examined,
which fits "no vintage completes here".

**Caveat:** `stream` cannot fire once `nextIdx == 64`, so the oscillation alone
should be *silent*. It does not by itself explain 156k emitted flits. Suspect (b)
is the better fit for the payload evidence.

**(b) The reader returns uninitialized data** — `MetaDataGenHelper.bsv`:
`ready()`, `open()`, `read(i)`, and the `do_load` rule. A payload of
`0xaaaaaaaa` says `read()` is handing back an unwritten register, i.e. `ready()`
went true without the table being loaded, or `read(i)` is indexing outside what
`do_load` filled. If `nextIdx` also never advances (because the output is never
acked, or the staged index is dropped), `stream` re-fires every cycle with the
same value — which matches the observed one-distinct-payload, ~1 flit/cycle
signature exactly.

### Recommended first actions (cheap → expensive)

1. **Confirm which file `sid=7` opens.** Read its `file_path_id` from the emitted
   `PackedConfigs.bsv` / a `write_config` line, and check that file exists in
   `elasticy/` and contains 32 sane values. If the id is not one of 93/94/95, the
   plan is not covering a MetaDataGen the config actually uses.
2. **Turn on the existing trace — no rebuild needed if you set it before building:**
   `DEBUG_RECONFIGURABLEIOUNIT` in `ReconfigurableIOUnit.bsv` gates
   `METADATAGEN: opened metadata file id=%0d, resuming at nextIdx=%0d`. That one
   line distinguishes suspect (a) from (b) immediately. Flags are `` `define ``d
   **inside their own files**, so `-D` on the command line is silently overridden
   — edit the file. (`BSC_DEFS` is the Makefile variable for real `ifdef`s;
   `BSC_EXTRA_FLAGS` is ignored.)
3. Then fix. For (a): latch a per-configuration `done` bit that gates
   `kick_open`, so the unit opens once per `set_new_config`. **Do not** simply
   reset `nextIdx` in `kick_open` — that restarts the stream and re-emits all 64.

---

## §2. What is fixed and verified (keep)

- **elasticy `b0ab1d1`** — assertion messages unconditional; flags restored to 0.
  Clean build, 0 errors, assertion confirmed still printing.
- **hwsim `b3ac900`** — `packed_codegen::cut_leading_one` fired unconditionally
  but exists only to undo the *conditional* prepend in
  `normalize_ar_linear_shapes`, so it destroyed a genuine axis whenever the last
  tiled extent is 1. The decode layer's two weight readers
  (`AddressReader#75/#78`) have tiled shape `[1,1,1,1,1]`, so the fabric got a
  4-axis walk for a 5-axis tensor, emitted `st=4` against an `st=5` activation,
  and `$fatal`'d a `BinaryMap` on `st1 != st2`.
  Verified surgical: those two readers go `out_shape` nonzero 4→5, the other five
  stay at 4. Removed the `$fatal`; FA default config advanced CC 2029 → 4558 and
  streams-ending 53 → **94 of 126**.
  *Known latent:* `KVRead` also calls the unconditional `cut_leading_one` and is
  **not** normalized — likely the same bug, left alone as out of scope.
- **hwsim `39afc0b`** — barrier splice upstream of the `num_heads` re-expansion,
  env-gated by `HWSIM_NO_UPSTREAM_BARRIER_SPLICE`. Committed with an explicit
  "NOT VALIDATED ON THE FABRIC" note. Its A/B verdicts are withdrawn per §0c.

Submodule HEADs at handoff: `elasticy b0ab1d1`, `hwsim b3ac900`,
`step_tl bf59198`, superproject `d556cc2`. All clean, no dirty files.

---

## §3. Reproduce the current state

```bash
cd /Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
export PATH=/Users/nathansobotka/opt/anaconda3/envs/step_tl/bin:$PATH
export HWSIM_PLACER_SEED=20260825 HWSIM_SID_MAP=1     # ALWAYS pin the seed
unset ELASTICY_BATCH ELASTICY_UNIFORM_TOKENS

PROG=dynamic_combined_elasticy
rm -rf example/out/$PROG
python scripts/run_flow.py $PROG -c -d -x -p
cp example/out/$PROG/step/*.hex elasticy/
# ids 105,121,165 are not in the plan -- see §0b
cd elasticy
make lightning TOPFILE=../example/out/$PROG/hwsim/graph/PackedConfigs.bsv \
     TOPMODULE=mkPackedConfigsSmoke        # encodes instructions.hex
./build/bin/mkModernHeteroSystemTest_b_sim > run.log 2>&1
```
Expect: no terminal line, ~1 GB log per 160k cycles, 0 assertions.

The fabric binary at handoff is current (built 21:56 from `b0ab1d1`); a BSV
change costs a ~35 min rebuild. Compiler-only changes need no rebuild —
pnr+encode+run is ~5 min.

---

## §4. Hard-won operational constraints

1. **One pnr/dfsim per machine.** Unlicensed Symbolica permits a single instance
   ("Cannot start new unlicensed Symbolica instance", exit -6). Serialize
   graph→pnr→encode; sims themselves can overlap (~0.19 GB RSS each).
2. **`make lightning` also RUNS the sim** after building. `b_all` = `b_compile
   b_link b_sim`.
3. **Never `pkill -f` a pattern your own scripts contain** — it kills the
   orchestrator and leaves `target/debug/pnr` holding the Symbolica lock. Kill by
   PID.
4. **Watch the `.so`, not the wrapper.** `mkModernHeteroSystemTest_b_sim` is a
   375-byte shell script; freshness lives in
   `build/bin/mkModernHeteroSystemTest_b_sim.so`.
5. **Launch long jobs double-forked** — `( nohup script > log 2>&1 & )` — and do
   **not** `sleep` past the tool timeout in the launching call, or SIGTERM kills
   the whole process group. This cost two runs.
6. **Gate every run on `instructions.hex` md5 actually changing.** `run_flow.py`
   can exit 0 on stage failure, leaving an older valid config in place.
7. **Pin `HWSIM_PLACER_SEED`.** Placement alone moved a config 13% once;
   unseeded numbers are not comparable.
8. A BSV struct/union change (e.g. adding a tagged-union member) needs a full
   rebuild — a stale binary looks exactly like a deadlock.
9. Batch is a tile x-dimension: legal values are **1 or multiples of 16**. 4 and
   8 panic in the downtiler (`x dimension 4 is not a multiple of hardware tile
   size 16`).
10. Disk: logs run ~1 GB per 160k cycles with `DEBUG_INTERCONNECT=1` (the
    default). Cap runs and gzip. ~277 GB free at handoff.

---

## §5. Facts that are solid and useful

- **dfsim drains this graph with 0 errors**, so the graph is sound; fabric/dfsim
  divergences are fabric-side. dfsim is the numeric oracle — Bluesim cannot check
  numbers at all (`mkALU` is a stub: `compute_binary` returns `x + y` regardless
  of opcode; `AR_Linear` synthesizes payloads — the `0xadacadac…` pattern;
  CompileLayer blanks every `file_path_id`). A green Bluesim run means "drains
  with correct end tokens", nothing more.
- **PMU capacity is NOT the blocker.** Every stalled PMU reports `no_space=0`,
  `sets_free=126`, `oc_free=512`, `vp_free=638`. The old "barrier volume
  `batch × hidden_dim / 16` vs 1024 entries" theory does not apply to the current
  failure.
- **Opcode coverage is fine.** The program uses `SIN/ADD/MUL/SUB/MAX/DIV_BF16`,
  all present in the fabric enum, and `UnaryMap` has `default: return x`, so an
  unknown opcode cannot hang.
- **`num_contexts: 1` is CORRECT for this config**, and is not a bug. The
  program's own docstring: at SmallerQwen1_5b's shapes the output accumulator is
  `[query_per_kvhead, head_dim] = [1, 16]` — exactly one 16x16 tile — so every
  Scan gets one context and the loop is serial. "This config is the correctness
  milestone, not the throughput one."
- **`a202dd1`** ("FlashAttention runs end-to-end in the decode layer", 08-24)
  documents `FA = 156,111` / `naive = 40,663` with 0 deadlocks. **Neither has
  ever been reproduced on this machine**, including at `a202dd1`'s own submodule
  pointers — though see §0c: that test used fabricated sidecars, so it deserves
  one clean retry via §0b's recipe before concluding the baseline is unreachable.

---

## §6. Path to the actual goal, once a run drains

1. Get `dynamic_combined_elasticy` (naive) to `Test complete`. Simplest program,
   shares RMSNorm/QKV/o_proj with FA.
2. Then `dynamic_combined_elasticy_fa`.
3. Then the matrix: batch 16/32/64 (`ELASTICY_BATCH`), and
   `ELASTICY_HEAD_DIM`/`ELASTICY_NUM_HEADS`/`ELASTICY_QUERY_PER_KVHEAD` knobs
   already exist. Batch is capped at 64 by the
   `dyn_tiling/expert_routing/..._b64/*.npz` fixture.
4. **Scan interleaving** needs more than one context, which this config cannot
   produce. `head_dim=128` folds the accumulator to **8** contexts.
   `example/programs/dynamic_combined_elasticy_fa_wide.py` and
   `_fa_big.py` already exist — these are the configs that can demonstrate it.
   Contexts arithmetic (verified on 4 configs):
   `S = ceil(rows/16) × ceil(cols/16)`, `rows = model_config.query_per_kvhead`
   (`step_tl/end_to_end/attention/flashattn.py:583`); `S_m = S_l = ceil(R/16)`,
   `S_O = ceil(R/16)·ceil(d/16)`. `MAX_SCAN_CONTEXTS = 256`.
   Identify scan streams with `HWSIM_SID_MAP=1` (they appear as
   `[Counter, Select, Broadcast]` groups) — **do not** infer stream identity from
   traffic patterns; that produced four retracted measurements.
5. **HBM utilization** metric is already validated:
   `HBM util = (IO-type Tag_Data flits) / (2 × cycles)`; peak is 2 tiles/cycle.
   One prior measurement: 74,416 tiles / 205,998 cycles = 0.361 tiles/cyc =
   **18.1%** of peak — but that predates `b0ab1d1`, so re-measure.

---

## §7. Masking (parked, for context)

The ragged-padding mask work is parked in `mask_wip/`. The inert mask chain was
removed from `flashattn.py` (step_tl `bf59198`) as dead weight — 9 graph nodes
with a reconvergent fan-out, numerically a no-op (`mask ≡ 1`, penalty `≡ 0`).
That removal did **not** fix the regression it was suspected of causing.

A real causal mask needs `init_fn` support: the running max initializes to `0`,
not `-inf` (`init_data: 16'h0000`), so a fully-masked row cannot be represented.
That is a documented gap, not a bug in the current blocker's path.
