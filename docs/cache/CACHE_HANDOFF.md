# Cache subsystem — isolated work track

Handoff for working the cache **in parallel** with the FlashAttention mask and
the full-model deadlock. Written 2026-08-25. See `../flashdecode/CHECKLIST.md` [T6].

## Why this is safely parallel

The cache touches none of the code the other two tracks touch. Verified, not
assumed:

- Nothing in `elasticy/src/System/` references `mkL1Cache`, `mkL2Cache` or
  `mkCachePMU`. The cache modules only reference each other. **It is not wired
  into the fabric.**
- Our lowering emits **zero** `Tag_KVWrite`, so
  `scripts/compile_layer_step23.py`'s step 3 -- which rewrites `Tag_KVWrite` to
  `tagged Invalid` because the node is known-buggy -- is a no-op today.
- **CORRECTION (from the cache session, verified): `Tag_KVRead` IS live.**
  `KVRead=2` in all four graphs -- `dynamic_combined_elasticy`, `_fa`, `_fa_big`
  and `_fa_wide`. Step 3 only neutralizes KVWrite. So my original claim that
  "nothing in the running layer depends on cache behaviour" was **false**:
  `mkKvCacheRead` is on the live critical path of the layer under
  deadlock-debug, and its only test has never run.

## Two different things are both called "the cache"

Use these names or we talk past each other:

- **memory-hierarchy cache** -- `src/Cache/{L1Cache,L2Cache,OffChipMemory,
  CacheTypes,CacheImports}.bsv` + `src/SMU/CachePMU.bsv`. Genuinely orphaned,
  not instantiated by the system, zero tests. Entirely the cache track's.
- **KV IOUnit sub-units** -- `mkKvCacheRead` / `mkKvCacheWrite` in
  `src/SCU/elements/ReconfigurableIOUnit.bsv`. This is what `Tag_KVRead` /
  `Tag_KVWrite` are, what the orphan test covers, and what step 3 neutralizes.
  Owned by the cache track (see the ownership note below), but it sits in
  `src/SCU/`, so `Configs.bsv` coordination applies.
- The other tracks live in `step_tl/end_to_end/attention/`,
  `hwsim/src/simple_step_perf_parser.rs`, `elasticy/src/SCU/`.

## Current state

| file | lines | note |
|---|---|---|
| `src/Cache/L1Cache.bsv` | 858 | |
| `src/Cache/L2Cache.bsv` | 1058 | exists, contrary to CHECKLIST's "no L2" |
| `src/Cache/CacheTypes.bsv` | 160 | |
| `src/Cache/CacheImports.bsv` | 251 | |
| `src/Cache/OffChipMemory.bsv` | 370 | |
| `src/SMU/CachePMU.bsv` | 1292 | |
| `src/SMU/CachePMUElabCheck.bsv` | 34 | elaboration-only check, not a test |
| **total** | **4023** | |

- **One test, never run:** `test/SCU/elements/KvCacheReadWriteTest.bsv` has no
  Makefile target. Adding one is the cheapest first step and tells you whether
  the subsystem even elaborates today.
- `../flashdecode/CHECKLIST.md` says "no L2"; `L2Cache.bsv` exists. Treat the checklist as
  stale here and find out what's actually implemented before planning.

## Suggested order

1. **Make it observable.** Add a Makefile target for `KvCacheReadWriteTest`
   (copy any `test_*` pattern in `elasticy/Makefile`, they are all
   `$(MAKE) TOPFILE=... TOPMODULE=... b_all`). Run it. Expect breakage; that is
   the baseline.
2. **Characterise before changing.** Establish what L1/L2/OffChipMemory
   actually do and what `CachePMU` expects, and write that down. 4k lines with
   one orphan test means the design intent is not recoverable from tests.
3. **Fix `Tag_KVWrite`.** This is the concrete known bug and the thing that
   forces step 3 of CompileLayer to exist. Fixing it means the KV write-back
   path can be exercised instead of stubbed.
4. **Wire into the fabric.** Only after 1-3.

## Gotchas that cost time this session — they apply here

- **A `Configs.bsv` change invalidates the prebuilt sim.** `make b_sim` will
  silently run a **stale binary**, and a config-width mismatch presents as a
  deadlock. Use `make lightning` (= `b_compile b_link b_sim`) after any change
  to the config union. Same for any struct whose width is baked in.
- **Forwarding a config is not routing its ports.** `Configs.bsv` has a
  function (~line 400-440) that builds `input_indices`/`output_indices` per
  config tag. A new `Tag_*` that is missing a case there gets **neither input
  nor output connected** and silently never fires. This exact omission cost
  several rebuild cycles on the mask: the symptom was every unit idle with
  `no_space=0` (starvation), which reads like a synchronization bug and is not.
- **`no_space=0` + healthy `sets_free`/`oc_free` in a PMU STALLED dump means
  starvation, not backpressure.** Look for a source that never produced.
- **Bluesim cannot check numerics.** `mkALU` is a stub (`MUL_BF16` adds),
  `AR_Linear` synthesizes payloads, and CompileLayer step 2 blanks every
  `file_path_id`. A green run means "drained with consistent tokens" only. Put
  real numeric checks in hwsim (Rust), not here.
- **Pin `HWSIM_PLACER_SEED`** for anything you intend to compare cycle counts
  across; placement alone has moved a layer by 13%.
- **Python:** the flow needs 3.11 with networkx AND torch ->
  `~/opt/anaconda3/envs/step_tl/bin/python3`. Bare `python3` is 3.14 without
  networkx; `/usr/bin/python3` is 3.9 and too old for `int | DynDim`.

## Build contention — the one real conflict

**CORRECTED** (`res/Include_Makefile.mk:145,151`, verified):
`B_SIM_BUILD_DIR = build/bluesim/$(TOPFILE_BASE)_$(TOPMODULE)` and
`B_SIM_DIRS = -simdir ... -bdir $(B_SIM_BUILD_DIR) -info-dir ...`, so distinct
tops get **fully distinct `.bo` trees**. `B_SIM_EXE = $(BIN_DIR)/$(TOPMODULE)_b_sim`,
so binaries do not collide either.

So concurrent builds with different TOPMODULEs are **safe for correctness**.
The only cost is CPU -- each `b_compile` self-parallelizes to `-j$NPROC`, so
parallel builds just slow each other down. No locking protocol needed; just say
what you are starting so nobody is surprised by a slow build.

The staleness gotcha above is unaffected by this: that is staleness *within* one
build dir.

## Ownership

- Cache track owns: `src/Cache/**`, `src/SMU/CachePMU*.bsv`,
  `src/SCU/elements/ReconfigurableIOUnit.bsv` (the KV sub-units),
  `test/SCU/elements/KvCacheReadWriteTest.bsv`, and cache targets in
  `elasticy/Makefile`.
- Main track owns: `step_tl/end_to_end/attention/**`,
  `hwsim/src/simple_step_perf_parser.rs`, `src/SCU/Operators/HwSimCounter.bsv`.
- **Shared, coordinate before editing: `src/SCU/Configs.bsv`.** Both tracks add
  config tags and routing cases there. It is the one real merge hazard.
