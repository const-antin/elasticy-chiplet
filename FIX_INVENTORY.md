> **[CORRECTED 2026-08-27 15:30] The rollback plan below targets the wrong repo.**
> Measured with the fabric, hwsim, placer seed and data recipe all held fixed:
>
> | fabric | compiler | naive |
> |---|---|---|
> | old `1d85345` | old | Test complete 40,369 |
> | old `1d85345` | new | DEADLOCK 44,124 |
> | new HEAD | old | Test complete 34,828 |
> | new HEAD | new | DEADLOCK 38,595 |
>
> The compiler decides pass/fail; the fabric only decides speed. **All 12 elasticy
> commits are validated and 13.7% faster** (1.02 vs 1.31 off-chip read credits per
> delivered tile) -- rolling them back would have discarded that. `74bc04e` and
> `53efc00`, ranked highest below, are both exonerated.
>
> Both regressions are in **step_tl**: #9-11 (rms_norm fast-path Bufferize) breaks
> naive; #13 (`bf59198`) breaks FA. See `WORKING_CONFIG.md`.
>
> Also: the "Rollback / reapply plan" recipe cannot work. It prescribes
> `-c -d -x -p` at hwsim `0b7ad4a`, where `--dfsim-only` was a documented no-op
> (see hwsim `106a02a`: "It was a silent no-op for every caller, so `-d` simulated
> nothing"), so it generates no sidecars at all. The 40,663 reference used the
> `CompileLayer.txt` recipe instead: `-cp`, then every `file_path_id` -> -1 except
> three SelectGen nodes -> `1/2/3.hex`. Reproduced that way: **40,369**.
>
> Finally, FA does **not** reproduce at the a202dd1 vintage (DEADLOCK 139,866); it
> completes at 136,393 on the modern config. Do not roll back to chase it.

# Fix inventory since a202dd1 (the last commit reported working)

Generated 2026-08-27 09:59. Purpose: enable a roll-back-and-reapply.

`a202dd1` (2026-08-24 09:22) "FlashAttention runs end-to-end in the decode layer"
reported `FA = Test complete at cycle 156111` / `naive = 40663`.
Its submodule pointers: **elasticy `1d85345`, hwsim `0b7ad4a`, step_tl `fb77fb8`**.

The naive program file `example/programs/dynamic_combined_elasticy.py` is
**byte-identical** between a202dd1 and HEAD, so only submodules differ.

## elasticy — 12 commits (1d85345..HEAD), oldest first

| # | sha | date | bsv/rs lines | subject |
|---|-----|------|--------------|---------|
| 1 | `74bc04e` | 2026-08-24 | 213 | PMU: 32-way parallel heads, II 2.5 -> 2.0, and reachable stall diagnosti |
| 2 | `635a59a` | 2026-08-24 | 358 | Honor DebugFlags values: `ifdef tested definedness, so "off" flags print |
| 3 | `498f2eb` | 2026-08-24 | 122 | Make the DISPLAY macros Action expressions, not statements |
| 4 | `7b36525` | 2026-08-25 | 23 | PMU/RMU diagnostics: make a wedged run explain itself |
| 5 | `53efc00` | 2026-08-26 | 748 | Decentralize DebugFlags (T12) + fix FlatMapCounter decode and metaunit w |
| 6 | `3403204` | 2026-08-26 | 796 | Cache subsystem: isolated build targets and tests |
| 7 | `266ee07` | 2026-08-26 | 318 | Add Select/AR_Linear stall heartbeats + two multi-context Select tests |
| 8 | `55a6024` | 2026-08-26 | 12 | Guard the stall heartbeats with `ifdef so the default build is unchanged |
| 9 | `9b5aaca` | 2026-08-26 | 15 | Restore INTERCONNECT_CREDIT_SLOTS default; record the silent-exit anomal |
| 10 | `29da448` | 2026-08-26 | 0 | Track the decode-layer SelectGen selector files (90-92, 99-101) |
| 11 | `c3336f6` | 2026-08-26 | 38 | Debug hygiene: diagnostics must not be able to change scheduling |
| 12 | `b0ab1d1` | 2026-08-26 | 42 | Assertion messages must never be flag-gated |

## hwsim — 29 commits (0b7ad4a..HEAD), oldest first

| # | sha | date | bsv/rs lines | subject |
|---|-----|------|--------------|---------|
| 1 | `f843762` | 2026-08-24 | 25 | Map MAX_BF16/ROWWISE_MAX_BF16 to MaxBf16 instead of silently to Add |
| 2 | `44dfd23` | 2026-08-24 | 326 | Add Counter2D dfsim operator: logical (i,j) pairs for causal masking |
| 3 | `981daec` | 2026-08-24 | 133 | Add Counter2D graph node and wire it into prepack_df_sim |
| 4 | `7486ce1` | 2026-08-24 | 20 | codegen: floor storage_limit at a parallel Bufferize's head count |
| 5 | `285c36f` | 2026-08-24 | 65 | Counter2D: downtiler and nodetype support |
| 6 | `4836e3c` | 2026-08-24 | 47 | Wire Lt/Leq from the IR to rustsim: a mask is this comparison |
| 7 | `2bcb163` | 2026-08-24 | 130 | Numeric oracle: padding mask excludes garbage from max and denominator |
| 8 | `1c76e00` | 2026-08-24 | 62 | Numeric oracle: causal mask from Counter2D is lower-triangular |
| 9 | `3235206` | 2026-08-24 | 62 | Test that Counter2D survives downtiling with both ports rewired |
| 10 | `8959222` | 2026-08-24 | 168 | Oracle: a masked position leaves the FA cascade result unchanged |
| 11 | `2a460de` | 2026-08-24 | 112 | Oracle: validate the mask as its faithful 6-node chain, not one fused op |
| 12 | `a001303` | 2026-08-24 | 106 | Pin the mask chain's st_from_input: it must be st-transparent to the dat |
| 13 | `6adc35f` | 2026-08-24 | 101 | Stage 3 rehearsal: the 6-node mask chain feeding the real cascade |
| 14 | `9adfa54` | 2026-08-24 | 55 | codegen: exempt release-on-end-token barriers from storage_limit |
| 15 | `d45d471` | 2026-08-24 | 1329 | Merge feature/2d-maskrow: Counter2D + Lt/Leq + masking oracles |
| 16 | `e8ceda8` | 2026-08-25 | 55 | Revert "codegen: exempt release-on-end-token barriers from storage_limit |
| 17 | `3a92e5e` | 2026-08-25 | 50 | Parse Leq: complete the IR -> rustsim chain for masking |
| 18 | `a95d5cc` | 2026-08-25 | 22 | Parse Counter2D: make the index source program-reachable |
| 19 | `38944b2` | 2026-08-25 | 17 | Parse Counter: 1D index source reachable from a program |
| 20 | `106a02a` | 2026-08-26 | 235 | pnr: meta-only group merging, --dfsim-only fix, MaskCol/Leq lowering |
| 21 | `df83621` | 2026-08-26 | 224 | phased_pnr: two env-gated barrier-gating experiments (both OFF, neither  |
| 22 | `6158fa8` | 2026-08-26 | 148 | phased_pnr: capacity-neutral in-place buffering variant + splice diagnos |
| 23 | `84997e4` | 2026-08-26 | 175 | T1: the reconvergence class has exactly 2 instances, both fixed; retarge |
| 24 | `be95905` | 2026-08-26 | 197 | pnr: fail loudly when a boundary barrier cannot fit one PMU |
| 25 | `4fd3581` | 2026-08-26 | 84 | codegen: emit sid -> node mapping under HWSIM_SID_MAP |
| 26 | `39afc0b` | 2026-08-26 | 473 | phased_pnr: splice boundary barriers upstream of the num_heads re-expans |
| 27 | `b3ac900` | 2026-08-26 | 44 | codegen: only cut the AR_Linear leading dim when it was actually prepend |
| 28 | `12704b5` | 2026-08-27 | 9 | codegen: emit Tag_MetaDataGen for MetaDataGen, not Tag_SelectGen |
| 29 | `790a894` | 2026-08-27 | 55 | Reapply "codegen: exempt release-on-end-token barriers from storage_limi |

## step_tl — 13 commits (fb77fb8..HEAD), oldest first

| # | sha | date | bsv/rs lines | subject |
|---|-----|------|--------------|---------|
| 1 | `e16dd2a` | 2026-08-24 | 30 | Allow overriding the model config when building the decode layer |
| 2 | `336bf9b` | 2026-08-25 | 34 | Expose Leq as a map_fn: the mask primitive |
| 3 | `cd5da0f` | 2026-08-25 | 0 | Bump step_perf_ir for Counter2D; regenerate Python bindings |
| 4 | `02546e5` | 2026-08-25 | 0 | Bump step_perf_ir for Counter; regenerate Python bindings |
| 5 | `eae2906` | 2026-08-25 | 99 | Wire the ragged-padding mask chain into the FlashAttention cascade |
| 6 | `c2654b4` | 2026-08-25 | 5 | Use AddImmediate(-1) for the mask's (mask - 1) term |
| 7 | `f15d101` | 2026-08-26 | 68 | MaskCol map_fn, bisection env overrides for the decode layer |
| 8 | `555b483` | 2026-08-26 | 31 | Add ELASTICY_NUM_HEADS and ELASTICY_UNIFORM_TOKENS bisection knobs |
| 9 | `6ea44b0` | 2026-08-26 | 57 | rms_norm: buffer the reconvergent fast path (ELASTICY_BUFFER_NORM_FASTPA |
| 10 | `b507f93` | 2026-08-26 | 7 | T1: the reconvergence class has exactly 2 instances, both fixed; retarge |
| 11 | `e59ea0f` | 2026-08-26 | 19 | rms_norm: gate the fast-path buffer on tile x being a multiple of 16 |
| 12 | `3b507aa` | 2026-08-26 | 60 | Add ELASTICY_QUERY_PER_KVHEAD: the knob that sizes the scan state's ROW  |
| 13 | `bf59198` | 2026-08-26 | 119 | flashattn: remove the inert mask chain (dead weight + a reconvergence) |


---

## Rollback / reapply plan

**Ground truth is not yet established.** Every attempt to reproduce a202dd1's
40,663 on this machine was contaminated — see HANDOFF_NEXT.md §0b/§0c. Do this
first, before any rollback work:

```bash
# elasticy 1d85345 is ALREADY BUILT at scratchpad/elasticy_base (no 35-min rebuild)
git -C hwsim   checkout 0b7ad4a      # restore afterwards!
git -C step_tl checkout fb77fb8
cd hwsim && cargo build --bin pnr && cd ..
rm -rf example/out/dynamic_combined_elasticy
python scripts/run_flow.py dynamic_combined_elasticy -c -d -x -p
cp example/out/dynamic_combined_elasticy/step/*.hex <worktree>/
# run in the worktree; expect Test complete at ~40,663
```
If that PASSES -> a real regression exists, bisect the tables above.
If it FAILS   -> 40,663 was never achievable here; do not roll back, forward-fix.

### Rollback order (highest suspicion first)

1. **elasticy `74bc04e`** — "PMU: 32-way parallel heads, II 2.5 -> 2.0". 213 BSV
   lines of real microarchitecture change, landed the same day as a202dd1 and
   *before* the debug-flag work. The only declared functional fabric change in
   the whole range. **Test this first.**
2. **elasticy `53efc00`** — 748 BSV lines; subject admits "+ fix FlatMapCounter
   decode and metaunit wiring". Adds a member to the `ReconfigurableMetaUnitConfig`
   tagged union (changes config encoding width) and wires `counter.recv.datain()`
   into `demuxed_inputs[0]` plus `counter.recv.accept` into the `deq_from[0]`
   chain — the **shared** metaunit input path. Its own message describes our
   symptom: "deadlocked the decode layer ~4000 cycles in, with no error anywhere".
3. **elasticy `3403204`** — Cache subsystem, 796 lines. Nominally isolated; verify.
4. **elasticy `266ee07`** — 318 lines, stall heartbeats + Select tests.
5. hwsim's 29 commits — largely additive (SID_MAP, barrier splice, tests) but
   includes `e8ceda8`, a bare revert of `9adfa54` with **no stated reason**.

### Fixes to KEEP / reapply on any rolled-back base

| repo | sha | why it must survive |
|---|---|---|
| elasticy | `b0ab1d1` | assertion messages unconditional — without this the fabric `$finish`es silently with exit 0 and NOTHING is diagnosable |
| hwsim | `b3ac900` | `cut_leading_one` destroyed a real tensor axis on all-ones shapes -> BinaryMap st mismatch `$fatal` |
| hwsim | `12704b5` | `IOCfg::MetaDataGen` emitted `Tag_SelectGen` (verbatim copy of the arm above). Took naive from runaway to an honest deadlock at 83% of reference. **Note: this bug is present at `0b7ad4a` too, so it is latent at the old vintage, not a regression** |
| hwsim | `790a894` | reapplies `9adfa54`, exempting rank-15 release-on-end-token barriers from `storage_limit`. UNVERIFIED at time of writing |
| hwsim | `39afc0b` | upstream barrier splice. env-gated, NOT fabric-validated |

### Wanted work that a wholesale rollback would destroy

multi-invocation `Scan` support; `Streamify repeat_factor=[1]` parser fix;
`ELASTICY_BATCH` / `ELASTICY_QUERY_PER_KVHEAD` knobs; `HWSIM_SID_MAP`;
barrier capacity guard; `MaskCol`/`Leq` lowering; `Counter2D`; the RMSNorm T1
fast-path buffer. Prefer cherry-picking the 4 small fixes above onto a verified
base over reverting these.
