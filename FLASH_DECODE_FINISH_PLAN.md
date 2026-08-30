> **SUPERSEDED (2026-08-30) — read `START_HERE.md` first.** Kept for history; statements below may be false. This document predates chunked flash decoding draining on the fabric and the C=1 numeric validation.

# Flash-Decoding: plan to finish

Goal: **C=1, C=2 and C=4 all run to completion on `dynamic_combined_elasticy_fa`,
plus one run that demonstrates a real benefit.**

> ## READ FIRST -- session 10 supersedes sections 1 and 4 of this plan
>
> Full detail in `FLASH_DECODE_DEBUG_STATUS.md` "Session 10". The short version:
>
> 1. **The fixture DRAINS.** Full merge, `FD_BUFFER_FASTPATH=0`: Bluesim
>    `Test complete` at 2,189 (B=2) and 3,087 (B=16), 21/21 configs, 0 errors,
>    dfsim cardinalities exact. Section 4b's fixture milestone is MET.
> 2. **The blocker sections 4/4b chase does not exist.** The "8 tiles per side
>    where 4 expected" doubling was an artifact of `FD_BUFFER_FASTPATH=1`. The
>    layer's merge fast path is UNBUFFERED (`flashattn.py` feeds `w_sub` from
>    `(m_final_bc, 1)`; pnr.rs's `[T1]` buffer is opt-in behind
>    `HWSIM_RECONV_BUFFER`, never set). Do not debug the buffered variant.
> 3. **The landed per-final-release pass is INERT on the layer** -- it prints
>    nothing there, because its walk stops at compute nodes and the layer has no
>    plain Bufferize directly downstream of a tap.
> 4. **At `ELASTICY_BATCH=1` the layer computes the WHOLE workload** (8/8
>    invocations, uniform step fires, `sched_io.is_finished: 1`, no `AW_STUCK`,
>    only 4 dead configs) and fails only at teardown: `wr_grants=0`, the output
>    tail `CU26 -> CU27 -> CU28 -> IO13(AW_Linear)` never starts, all of it at
>    `order_index` 2-3. **This is now a drain/phase-start bug, not a capacity
>    bug** -- and it is the smallest target this project has ever had.
> 5. **Cost model:** a DEADLOCKING layer run is ~5 min; a DRAINING one
>    (~150-165k cycles) is ~30 min. "~1h per layer run" applies only to the
>    latter. Iterate on the layer directly while it is broken.
> 6. **`HWSIM_ACCUM_RANK=3` is DERIVED, not fitted** (promote out of Tier 3):
>    `visit_accum` hardcodes rank 2 and emits `rank+2`, dropping the frontend's
>    `Accum.rank=1`, which under the same convention gives exactly 3.
>    Re-confirmed: at the default 4, BATCH=32 drops from 120 to 22 `i=1` fires.
> 7. **Section 6 additions -- refuted this session:** the replay Bufferize's own
>    `rank` (1 breaks the DRAINING fixture: 2,189 -> deadlock 6,170) and a global
>    `accum_rank` cap (15,169 -> 7,382, 136 -> 63 activated; C=1 drains with all
>    accums at 4).
> 8. **Live status + every session-10 refutation is in `FLASH_DECODE_PROGRESS.md`.**
>    Read that file first; it is append-only and current. Notably the
>    "group cycles are the root cause" claim made mid-session is RETRACTED there.
> 9. **The fixture cannot reproduce the layer's blocker** (21 configs on 64
>    tiles cannot oversubscribe a tile). Section 4b's "prove it on the fixture
>    first" mandate is therefore not sufficient on its own; diff emitted configs
>    with `pc_groups.py`. **Sids are reassigned every PnR run** -- a log plus a
>    PackedConfigs.bsv from different runs mislabels every node.

Written 2026-08-28. Debug history and every dead end are in
`FLASH_DECODE_DEBUG_STATUS.md` (sessions 3-7b). This file is only what is
needed to FINISH.

---

## 1. State

### NO flash-decoding configuration works yet

`ELASTICY_FLASH_DECODE_CHUNKS=1` is NOT a flash-decode configuration. The
`if chunk_factor > 1:` guard in `flashattn.py` means C=1 builds **no merge
epilogue, no m_final tap, and no multi-context Select**. Verified in the Arm A
graph: `num_contexts: 1` on all 3 Selects, only 2 `TakeLast` configs (the
m-tap is absent), and the single `DIV_BF16` is the ordinary attention
normalize, not the merge Div. So C=1 degenerates to plain flash attention --
it is the REFERENCE, not a result.

| | places? | drains? | evidence |
|---|---|---|---|
| Reference (FA, `CHUNKS=1`) | yes | **YES -- 163,452 cycles, 0 errors** | `verify_c1.sh` Arm A, pristine (no knobs), current binary. `mx` seen: 3,4,6,7,8,12,13,28,42,43,70,80,81,128 -- full ragged spread, whole workload ran. **Contains no flash-decoding.** |
| **C=2 flash-decoding** | **yes** (new) | **NO** -- ~20 of 256 invocations (~8%) | `example/out/fa_c2_phasemerge`, deadlock ~15,439 |
| **C=4 flash-decoding** | untested | untested | blocked behind C=2 |

### MY COMPILER CHANGES BREAK THE BASELINE (verify_c1.sh Arm B)

    Arm A, stock compiler:  Test complete at cycle 163,452
    Arm B, my changes:      DEADLOCK at 173,977 (last activity 168,975)
    mx seen, BOTH arms:     3,4,6,7,8,12,13,28,42,43,70,80,81,128  (identical)

Arm B is C=1 (so NO flash-decoding) compiled with `HWSIM_TAKELAST_RANK=1` plus
the spill/refold/IO-eviction passes (136 -> 133 groups). It did ALL the work --
same full ragged trip-count spread, all 133 configs activated -- and then
failed to TERMINATE, hanging past the point where Arm A completed.

So this is a teardown/drain regression, not a work regression. Diagnostics:

    AW_STUCK_HEAD: 0                           <- NOT the classic surplus-tile
                                                  port-plugging case
    configs: written=133 activated=133         <- nothing starved
    AW_STUCK in0_ne=0 grant=0 wr_bp=1  x19     <- writer input EMPTY, waiting
                                                  for data (the benign case per
                                                  fa_runs/README.md)

A writer is SHORT of data, i.e. under-delivery of final tiles / end token --
not over-delivery. Mechanism not yet confirmed beyond that; measure before
theorising.

**Consequences:**

1. ~~`HWSIM_TAKELAST_RANK=1` must NOT be applied globally...~~ **DONE
   (session 8).** The parser now derives the rank per-tap: it traces the
   TakeLast's input back through Broadcasts to the producing Scan and uses 1
   iff that Scan is chunked (proto `chunk_factor > 1`, or the env knob on a
   static ctr), else 2. `simple_step_perf_parser.rs`, TakeLast arm; prints
   "TakeLast (op N): rank R (derived, ...)". 26/26 tests pass. The env knob
   remains as a force-override only.
2. ~~The C=2 progression is CONFOUNDED.~~ **DE-CONFOUNDED (session 8).** C=2
   with the derivation and NO rank knob reproduces the exact prior state:
   deadlock 14,310, mx 6/7/14, 20 invocations, same step distribution. The
   remaining knob stack is baseline-safe at C=1 by construction (derived
   rank is 2 there, identical to stock). The Arm-B bisect (TAKELAST_RANK vs
   spill passes) is now moot for rank; if the teardown hang reappears it is
   the spill/refold passes.

**Score: 0 of the flash-decoding targets work.** What was achieved is that C=2
now PLACES (it previously could not) and got from 4 to ~20 invocations, plus a
valid reference number. Everything that actually exercises chunking still
deadlocks.

### THE REFERENCE IS 163,452, NOT 136,224

`BASELINE_STATS.md`'s 136,224 was recorded on a DIFFERENT fabric binary and
different submodule pins. The binary was rebuilt during session 5. Measured
pristine C=1 on the CURRENT binary with seed and anneal pinned:
**163,452 cycles** -- about +20%. Attributable to the binary/pins and to the
pinned 30 s anneal producing a different placement (annealing is wall-clock
bounded; see section 7.4).

**Use 163,452 for every C=2/C=4 comparison.** If you re-pin `HWSIM_ANNEAL_SECS`
to a different value, re-record this number too -- it moves with placement.

For scale: C=2's current deadlock at ~15,439 is ~9% of the C=1 cycle count and
~20 of 256 invocations (~8%), which agree.

---

## 2. Reproducing what works

All drivers are already copied into **`scripts/flash_decode_drivers/`**
(originals were in a session scratchpad that gets garbage-collected):

    layer_v2.sh        full layer run: -c -d -x -p, hex sync + VERIFY, encode, replay
    replay_outdir.sh   replay an already-PnR'd out-dir (encode + hex sync + replay)
    verify_c1.sh       C=1 Arm A (pristine) and Arm B (with the C=2 knob stack)
    accum_sweep.sh     sweep HWSIM_ACCUM_RANK (-p + replay only; .pb unchanged)
    phase_merge_test.sh  sweep HWSIM_SPILL_EW_TARGET
    rank_pairs.sh      sweep (accum_rank, repeat_rank) pairs
    storage_test.sh    sweep HWSIM_MIN_STORAGE_LIMIT (refuted; kept for the record)
    analyze_deadlock.py  final-state extraction: not-done units, never-activated
                         configs, scheduler busy bitmaps (LAST report per loc,
                         not a union over history)
    who_holds.py       maps each never-activated config to the unit holding its tile
    df_counts2.py      per-operator tile counts from a dfsim graph.json+trace.jsonl
    df_tst2.py         (st, t_st) histogram on each TakeLast's INPUT channel

These guard against four ways this flow silently reports stale results (section
7). Use them rather than raw `run_flow.py`.

### C=1 (pristine, the reference)

    HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 ELASTICY_FLASH_DECODE_CHUNKS=1 \
      python3.11 scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p --out-dir <OUT>
    replay_outdir.sh <OUT> c1

### C=2 (places; currently reaches ~20 invocations)

    HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1 \
    HWSIM_META_REFOLD=1 HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1 \
    HWSIM_SPILL_EW_TARGET=13 HWSIM_SPILL_EW_TO_MMU=1 \
    HWSIM_ACCUM_RANK=3 HWSIM_TAKELAST_RANK=1 \
    HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 \
    ELASTICY_FLASH_DECODE_CHUNKS=2 ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 \
      python3.11 scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p --out-dir <OUT>
    replay_outdir.sh <OUT> c2

Expected: `Phase 'color_8_color_9'` merged, `{IO:10, CU:13, PMU:32, MMU:7}`,
deadlock ~15,063, `mx` 6/7/14, broad step distribution.

---

## 3. Why C=2 needs those knobs (the load-bearing insight)

**Any phase split in the chain `attention -> merge -> o_proj` deadlocks.** C=1
drains only because `phase_concat` MERGES attention with o_proj:

    C=1:  Phase 'color_8_color_9' (ctxs {8,9})  {IO:6, PMU:29, MMU:3, CU:14}
    C=2:  Phase 'color_8'         (ctxs {8})    {IO:6, PMU:28, MMU:3, CU:16}

At C=2 the merge epilogue pushes color_8 alone to CU 16, evicting color_9
(19 > 16) and forcing a boundary that cannot drain -- the consumer phase never
starts, so no buffer size helps (storage was refuted twice, section 6).

The knobs exist to claw back enough capacity for color_9 to merge back in. Each
one moved the bottleneck to a different pool, so all four are needed:

1. `HWSIM_SPILL_EW_TARGET=13` -- spill ElementWise groups off CU to a TARGET,
   not merely to the fabric's 16, leaving headroom. CU 16 -> 13.
2. `HWSIM_SPILL_PREFER_MMU=1` -- send those spills to idle MMU tiles (2/16
   used), not PMU, which is the blocking pool.
3. `HWSIM_META_REFOLD=1` -- re-run `merge_meta_only_groups` AFTER
   `ensure_port_safe`, folding its evicted Meta singletons into spare Meta
   slots at zero tile cost. PMU 34 -> 31.
4. `HWSIM_META_EVICT_TO_IO=1` + `HWSIM_META_EVICT_IO_MAX=3` -- split the
   remaining evicted Metas between IO and PMU. A CAP is essential: sending them
   all to IO just moves the overflow. Both budgets bind:
   `color_8_PMU + 7 <= 36` AND `color_8_IO + 2 <= 12`.

---

## 4. The ONE remaining blocker for C=2 -- ROOT CAUSE MEASURED (session 8)

**Status update (session 8, 2026-08-28 night):** the two prescribed
measurements were done on a fresh C=2 deadlock (14,310; identical ~20
invocations). The mechanism is now known to mechanical precision. The old
"instrument the Select's output channel" instruction is OBSOLETE -- the last
SELECT_TRACE shows the Selects acking successfully and parked in
`ReadyForTrigger`; the wedge is elsewhere. Also landed: the TakeLast rank is
now DERIVED per-tap in the parser (trace input through Broadcasts to the
producing Scan; chunked -> 1, unchunked -> 2), so `HWSIM_TAKELAST_RANK` is no
longer needed and the knob stack is baseline-safe by construction (consequence
1 of section 1 is CLOSED; 26/26 tests pass; C=2 reproduces identically with
the knob removed).

### The measured mechanism

1. **Tiles advance slots only on FULL stream end.** Counted from the log:
   every one of the 136 activated configs activated EXACTLY once. A tile runs
   its `order_index=k` config until that config's entire stream ends, then
   moves to `k+1`. `order_index` is assigned by sorting a tile's configs by
   color (`packed_codegen.rs:668`).
2. **The 10 never-activated configs are invariant across placements.** Seeds
   42 and 43 starve the IDENTICAL set -- CU 26/27/30, IO 13, PMU
   40/42/43/44/77/87 -- on completely different tiles behind different
   holders, with byte-similar progress (120/120/120/118/116/68 step fires,
   deadlock 14,310 vs 14,692). This is NOT placement luck.
3. Seven of the ten (CU 26/27/30, IO 13, PMU 42/43/44) are phase
   `color_10_color_11` -- downstream victims, they can only run at the end.
   The three CAUSAL ones are **PMU 40 / 77 / 87: the merge-epilogue feeder
   Bufferizes, phase color_8_color_9 itself** (nodes 335/336 = Bufferize +
   RepeatStatic zip feeder, 341/342 = Promote + Bufferize; spill artifacts of
   the merge). They must consume finals CONCURRENTLY with the scan rings, but
   they are stacked behind residents (seed 42: PMU 60 / 16 / 82, from colors
   5-7 and 1-4) whose streams only end when the whole workload drains.
4. **Circular wait:** merge feeders wait for their tile's resident to end;
   the resident ends only when the pipeline drains; the pipeline drains only
   if the merge consumes the finals. The ~20 invocations of slack = FIFO/
   credit capacity on the finals path (tap PMU 71 `storage_limit: 10`,
   feeders 5/8 -- sized for pipelined flow, not phase-total absorption).
   This retroactively explains why `HWSIM_MIN_STORAGE_LIMIT` was refuted: the
   binding buffer is the interconnect credits into never-activated units, not
   any Bufferize's internal storage. It also explains why the stall "tracks"
   nothing else -- co-phasing, ACCUM_RANK, batch size all leave the credit
   volume roughly unchanged.
5. **Why the reservation machinery didn't protect the tiles:**
   `classify_context_crossings` (phased_pnr.rs) only reserves a PRODUCER's
   tile for `ForwardBuffered` crossings, and
   `group_is_forward_holding_buffer` rejects any group whose non-PMU member
   takes an external input -- which the retile stacks (Bufferize + Flatten +
   PromoteOuter + RetileStreamify) do. Their crossings fall to
   `BackwardBuffered` (consumer merely CONTAINS a PMU), which reserves the
   consumer's tile, leaving the still-live producer's tile free to be
   stacked on. Separately, with `MERGE_OWN_PHASE=0` the finals edges are
   same-color, so no boundary barrier is even considered for them.

### Fix directions (pick ONE next session, in this order)

A. ~~**Early-reserve the merge feeders.**~~ **BUILT AND REFUTED (session 8,
   late).** Implemented as `HWSIM_EARLY_RESERVE_GIDS=g1,g2,...` in
   `phased_pnr.rs::place_packed_phases` (folds synthetic entries into the
   `hold` map: anneal in phase 0, tile Reserved through the group's native
   phase; prints "early-reserve: gid N (...)" with node kinds for
   verification). Run `l2_earlyres`: gids 88/131/145 (= PMU 40/77/87)
   annealed in phase 0, sat ALONE on their tiles (who_holds holder =
   "(none)") -- and STILL never activated. Deadlock 15,665, loop closes
   114 vs 98. Two new mechanical facts from this run:

   1. **Activation is DEMAND-driven, not residency-driven.** A config
      dispatches only when the scheduler receives a `Tag_Request` for it
      from a producer that wants to open a channel (Scheduler.bsv
      `handle_request` -> `ready_fifos`; `write_config` only pre-readies
      configs flagged `is_ready`). Zero requests for PMU 40/77/87 ever
      arrived -- reserving their tiles was necessary but not sufficient;
      nothing ever ASKED for them.
   2. **Why nothing asked: the merge is a serial chain of spill hops**
      (PMU 39 -> 40 -> MMU 9 -> 77 -> 87 -> zip PMU 44) headed by PMU 39
      (Bufferize+Flatten+Promote, ACTIVE, order 2 on its tile). PMU 39 is a
      STORING Bufferize at rank 2: with `HWSIM_MIN_STORAGE_LIMIT=300` it
      absorbs m-finals freely (admission gate counts open rank-level
      STREAMS, not tiles -- rank_count only increments at st>=2, which
      never comes mid-flight), but it RELEASES nothing until its input
      stream closes at st=2 = END OF THE WHOLE WORKLOAD. So no request
      ever propagates down the chain before drain. That half is actually
      FINE -- absorb-then-replay-at-drain is a legal schedule -- IF the
      rings can drain meanwhile.
   3. **They can't: the l-finals path has NO absorber.** The re-jam is one
      hop further: exactly one never-activated config WAS requested (merge
      zip PMU 44, readyNE bit set), i.e. the l-finals side pushed data
      directly at it, filled interconnect credits into a config starved
      behind resident PMU 3 on tile (2,5), and backpressured the rings at
      ~28 invocations. Extending the reservation to all 10 merge units
      does NOT fit: phase color_8_color_9 uses 36/36 PMU tiles already.

   **Conclusion: co-phased merge (MERGE_OWN_PHASE=0) requires every finals
   path to have a ring-side absorber, and there is no PMU capacity to add
   them. The structural answer is the phase boundary, whose spliced
   boundary PMUs are exactly the missing absorbers and are [T1]
   capacity-checked.**

B. **Own-phase merge -- TRIED, DEADLOCKED EARLIER (session 8, `l2_ownphase`).**
   Deadlock 10,444, only 23 loop closes (vs 114 co-phase). 15 configs never
   activated, ALL with ZERO scheduler requests (readyNE all-zero) -- the
   boundary barriers themselves (`Bufferize+...` PMUs 39/40/75/76/77/84)
   are queued behind live residents AND nothing could even request them, so
   the rings jammed at raw credit depth. Note `HWSIM_NO_UPSTREAM_BARRIER_SPLICE`
   only disables the upstream RELOCATION of barriers (fallback = splice at
   the crossing edge), so barriers DID exist; they were unreachable.
   Composing own-phase + early-reserve-the-barriers would likely reach
   C=2 -- but see the verdict below before spending runs on it.
C. Do NOT retry: seeds (measured invariant), co-phasing more colors,
   reserving more merge tiles (no PMU capacity). `HWSIM_MIN_STORAGE_LIMIT`
   is UN-refuted: it was measured useless only while the absorbers' units
   never activated; PMU 39 absorbing 114 finals under limit 300 where
   limit 10 gated at ~20 is positive evidence it matters once the unit
   runs. Note its semantics: number of open rank-level STREAMS, not tiles.

---

## 4b. VERDICT + the scale design (session 8 close; USER DIRECTION)

**User requirements (2026-08-28 ~23:30):** current tests must keep working;
the design must scale to **C=16** (large-context models will be tested);
prove things at a higher level FIRST and only double-check on the fabric
(no more grinding slow full-layer Bluesim runs as the primary loop).

**Why the boundary (own-phase) approach cannot be the endgame:** its
storage is O(invocations x C) per finals stream -- 256 invocations gives
512 tiles at C=2 (fits a 1024-entry PMU), 1024 at C=4 (marginal), 4096 at
C=16 (impossible). Acceptable only as a C=2/4 correctness checkpoint.

**The scale design is the STREAMING merge:** merge runs concurrently with
the rings, consuming each per-chunk final as it is produced. In-flight
storage O(C) (= 16 tiles), merge op count CONSTANT in C (only RepeatStatic
count and Accum trip count change). Session-8 experiments isolated exactly
two blockers, both compiler-side, neither fundamental:

1. **Per-final release.** The finals-path spill Bufferizes (e.g. PMU 39,
   `Bufferize+Flatten+Promote`, rank 2) release only when their input
   stream closes at st=2 = end of workload, so the downstream merge chain
   is never requested (activation is demand-driven, Scheduler.bsv
   `handle_request`). They must release at rank 1 (each chunk-final closes
   at t_st=1 on a chunked tap -- SAME derivation as the landed TakeLast
   fix). Where: the zip-feeder Bufferizes are created in
   `downtiler.rs` (`a_buf`/`b_buf`, ~lines 2041/2090/2281/2339) with
   heuristic ranks; derive rank 1 for feeders whose input traces to a
   chunked Scan's tap (walk through Broadcast/TakeLast like the parser's
   `taps_chunked_scan`).
2. **~10 concurrent tiles for the merge (6 PMU / 3 CU / 1 IO).** The
   reservation knob works (`HWSIM_EARLY_RESERVE_GIDS`, place_packed_phases;
   proven: reserved gids sat alone on their tiles). The shortfall is PMU
   capacity: attention phase holds 30-36 PMU groups, and a footprint audit
   (graph_groups_by_phase.dot) shows **15 of 30 contain a Bufferize --
   mostly pure buffer hops** (`Bufferize+RepeatStatic` x6, etc.), each
   burning a tile because a tile has ONE pmu slot. The layer is not too
   big; the mapping wastes tiles on plumbing. Levers, in order:
   (a) eliminate/fold redundant zip-feeder Bufferizes at graph level
   (why does every zip input need one? audit which are load-bearing for
   credits vs. cargo-culted by the spill pass);
   (b) auto-derive the reserve set (groups on tap->merge paths + merge
   groups) instead of hand gids;
   (c) fabric size is a LEGITIMATE parameter for the C-scaling study --
   "how much fabric does C=16 need" is itself a result.

**Methodology (user-mandated):** prove the streaming merge on the MINIMAL
chunked cascade fixture first (`test_flash_decode_chunked_cascade.py` +
hwsim test `flash_decode_chunked_cascade_compiles_to_bsv`; its Bluesim run
is seconds-to-minutes, vs ~1h for the layer). The fixture must demonstrate:
per-final release from the feeder Bufferize, the request cascade activating
the whole merge chain mid-stream, and full drain at C=2 -- then C=4/8/16 by
constant. Only then run the full layer once as confirmation. The numerics
were already proven in the hwsim-df prototype; what the fixture proves is
the RELEASE/ACTIVATION protocol, which is the only thing that has ever been
broken.

### HANDOFF REPORT (sessions 8-9): per-final release landed; fixture loop is the active front

Read this section top to bottom before touching anything. It supersedes
everything above in section 4 where they conflict.

#### A. Where the project stands in one paragraph

The historical C=2 layer deadlock (merge units NEVER activating) is
mechanistically fixed: scheduler activation is demand-driven, the finals
feeders held everything to end-of-workload at rank 2 and so never sent a
channel-open request downstream; the new downtiler pass drops finals-path
spill Bufferizes to rank 1 and, measured on the minimal fixture, **all
20/20 configs now activate and merged data reaches the output writer**.
What remains is a stream-STRUCTURE bug inside the running merge (a zip
receives 8 tiles per side where 4 are expected -- see D3), reproducible in
a 90-second fixture run. This is the only known blocker before re-running
the C=2 layer. Scaling design is sound: per-final release keeps in-flight
storage O(C), merge op count is constant in C (Accum folds chunks in
time), so C=16 costs no more tiles than C=2 -- the only C-independent
constraint left is fitting ~10 merge tiles concurrently with attention
(footprint/packer cleanup, section 4b blocker 2; the user has explicitly
authorized rewriting the packer if needed).

#### B. Code landed this session (all in working tree, not committed)

`hwsim/src/hwsim/passes/downtiler.rs`:
- `chunked_takelast_indices(&graph) -> Vec<usize>`: PRE-downtile walk
  `TakeLast -> (Broadcast)* -> Scan`, collects taps whose Scan has
  `chunk_factor > 1`. Must run pre-downtile: the Scan is lowered away, and
  `Select.num_contexts > 1` is NOT a usable chunk marker (sub-tile folding
  also multiplies it).
- `derive_chunked_finals_bufferize_ranks(&mut retiled, &roots)`:
  POST-downtile forward BFS from the taps' outputs (tap indices translated
  through the downtiler's node `mapping` -- the visitor rewires channel
  IDs even at pf=1, so pre-downtile channel IDs are useless as roots).
  Reached via a DATA input:
  - plain spill/feeder Bufferize -> rank := 1, evict_priority := 3,
    continue through its `data_outputs`;
  - ACCUMULATOR Bufferize (`accum_rank`/`accum_fn` set) -> untouched AND
    the walk STOPS (its output is the reduced stream, no longer
    per-chunk finals);
  - chunk-and-replay Bufferize (`self_loop_repeat > 1`, backs a frontend
    RepeatStatic) -> rank untouched (rank IS the replay unit), walk
    continues through data_outputs.
  Transparent set for traversal: Broadcast/Flatten/Promote/PromoteOuter/
  Reshape/TiledReshape/RepeatStatic/RepeatRef/TakeLast.
  Both hooks wired into `downtile_heterogeneous_with_mapping`; unchunked
  graphs untouched by construction (baseline suites green: cascade 12/12,
  prepack 24/24, scan; placer-test failures predate this change and never
  touch the downtiler).

The accum/replay exclusions are not speculative: run 1 (blanket rank-1)
measured the accumulator draining per-tile RUNNING PARTIALS (4 tiles out
where 2 reduced finals belong) and the replay Bufferize re-emitting every
partial x count (8 tiles onto a zip whose other side had 4), wedging the
PMU with an undrained load_buf so `phase8_end_token_forward`
(BSV_PMU.bsv:2402) could never fire -- hence no data end token, starved
writer, deadlock.

#### C. The fixture iteration loop (~2 min/cycle; iterate HERE, not on the layer)

1. (Re)generate the graph pb -- **the pb currently on disk is FD_SCANS=8
   batch=2 from the last experiment; runs 1-2 below used FD_SCANS=7. To
   restore that, run:**
   ```
   cd step_tl && FD_SCANS=7 FD_BUFFER_FASTPATH=1 PYTHONPATH=src:src/proto \
     ~/opt/anaconda3/envs/step_tl/bin/python \
     tests/test_flash_decode_chunked_cascade.py 2
   ```
   (argv[1]=batch; knobs: FD_SCANS, FD_CHUNKS, FD_BUFFER_FASTPATH,
   FD_BUFFER_RANK, FD_MERGE_GROUP -- see the top of the test file. It
   writes `hwsim/examples/flash_decode_chunked_cascade_c2.pb`. Run this
   OUTSIDE any sandbox; a torch import segfaults inside.)
2. Compile pb -> BSV:
   `cd hwsim && cargo test -p hwsim flash_decode_chunked_cascade_compiles_to_bsv -- --nocapture`
   (watch for the `chunked-finals Bufferize (node N): rank R -> 1` prints;
   emits `hwsim/examples/flash_decode_chunked_cascade_c2/PackedConfigs.bsv`).
3. Encode + replay (~90 s total):
   ```
   cd elasticy
   make lightning TOPFILE=<ABS path to that PackedConfigs.bsv> TOPMODULE=mkPackedConfigsSmoke
   DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. \
     ./build/bin/mkModernHeteroSystemTest_b_sim > run.log 2>&1
   ```
   No hex staging needed: the ctr load lowers to `AR_Const value=3`
   (= tc/C) baked into the BSV; readers 0/1 read `elasticy/{0,1}.hex`
   (any contents work; numerics are irrelevant to drainage).
4. Analyze: `python3 scripts/flash_decode_drivers/analyze_deadlock.py run.log`,
   plus the greps in D below. `DEBUG_RMU` is on in the prebuilt sim:
   `RMU[x,y]` lines show per-PMU store/replay/end-token-ack events (the
   x,y are NOT global tile coords; identify units by correlating with
   flit timestamps and `write_config` placements).

#### D. Fixture run history (all logs regenerable in ~90 s)

1. **Run 1** (FD_SCANS=7, FD_BUFFER_FASTPATH=1, batch 2; blanket rank-1
   pass): all 20/20 configs activated -- THE headline result, the request
   cascade works mid-stream, which is exactly what never happened on the
   layer. Merged tiles reached the output writer (4 data tiles, cycle
   ~880); deadlock 6,075 because the writer never got its Tag_EndToken.
   NOT a DRAM-grant bug: `AW_STUCK ... wr_bp=1` merely means "selected
   with empty input" (see dbg_aw_et_flags, ReconfigurableIOUnit.bsv
   ~2451). Root cause = the accum/replay rank clobbering in B above.
2. **Run 2** (same pb; refined pass -- only the fastpath feeder, node 26,
   goes rank 3 -> 1): 20/20 activate, compute+matmul schedulers now
   FINISH; deadlock 6,086 on the zip tile. The zip (PMU sid 4, the
   RepeatStatic-backing Bufferize, + in-tile SUB CU) received **8 tiles
   per side (16 total)** and emitted 8 to a writer whose declared
   tensor_shape is 4; no end token followed. Expected per graph semantics
   (B=2 invocations x C=2): m_final tap = 4 finals total; Accum(rank=1)
   reduces C -> 1/invocation; RepeatStatic(C) re-expands -> 4; zip -> 4.
   So BOTH sides are exactly DOUBLED. Unresolved: which upstream unit
   doubles (tap over-selection at B=2 vs accum chunking at its restored
   rank 2 vs replay interplay).
3. **Run 3** (FD_SCANS=8 batch 2 -- the per-side tee'd attribution
   variant): unusable as-is at B>1: its fast path is UNBUFFERED by
   construction, so it wedges early (9 configs dispatched / 4 activated)
   on the reconvergence jam the fixture docstring itself predicts
   (FD_SCANS=7 comment). Either add FD_BUFFER_FASTPATH support to the
   SCANS==8 arm, or skip it and attribute from run-2 logs.

#### E. The immediate next step (start here)

Answer one question from a run-2-style log: **does the m_final TakeLast
tap emit 4 or 8 tiles at B=2?** Count Tag_Data flits on ONE specific hop
(source tile -> destination tile pair from the tap group's `targets` in
its `write_config` line) -- do NOT count raw sid mentions; every flit
logs ~2 lines per interconnect hop, so only a fixed src->dst pair gives
tile counts.
- If the tap emits 8: the TakeLast/FilterLastTile rank-1 selection
  (`t_st >= 1`) over-selects at B=2 -- likely also passing the
  invocation-close tiles. Fix in the parser's TakeLast arm / packed
  codegen threshold (select exactly `t_st == 1`? measure the tap input's
  t_st histogram first, same method as the plan's section 1).
- If the tap emits 4: the doubling is inside the merge path -- next
  suspects are the accumulator's chunk boundary at its natural rank 2
  (does it drain once per st>=2 close AND once per end token?) and the
  replay Bufferize's chunk definition. The RMU[x,y] SELF_LOOP/DATA_OUT
  lines give per-unit in/out counts directly.
Then loop C until `Test complete` / all-done instead of
`DEADLOCK DETECTED`, ideally also at batch 1 and FD_CHUNKS=4.

#### F. After the fixture drains

1. Re-run the C=2 LAYER co-phased (`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0`)
   via `scripts/flash_decode_drivers/layer_v2.sh` (~1 h Bluesim; use the
   step-fire histogram from section 10, NOT raw loop-close counts). The
   request cascade now reaches the merge, so any residual starvation is
   visible to who_holds.py and fixable with `HWSIM_EARLY_RESERVE_GIDS`.
2. Then C=4 (`ELASTICY_FLASH_DECODE_CHUNKS=4`) per section 5.
3. In parallel/after: attention-phase PMU footprint cleanup (~15 of 30
   PMU groups are pure buffer hops) so merge + attention are co-resident
   at C=16; the packer may be rewritten if that is the cleaner path
   (explicitly user-approved).

#### G. Sharp edges for the next agent

- The `.pb` on disk does NOT match runs 1-2 (see C1). Regenerate first.
- `Bufferize.rank` is OVERLOADED: release threshold (plain), reduction
  boundary (accum), replay unit (self-loop repeat). Never change one
  without checking which role it plays. `visit_bufferize` also adds +2
  to every frontend rank during downtiling.
- Writer `tensor_shape` in AW_LinearCfg is the writer's ONLY termination
  bookkeeping besides its end token; a stream-count mismatch shows up as
  `AW_STUCK` spam and one unfinished IO in DONE_DBG.
- The `elasticy/*.hex` files currently hold the LAYER's data. The fixture
  doesn't care, but if you rerun the layer, re-sync hexes from
  `example/out/dynamic_combined_elasticy_fa/step/` (layer_v2.sh does it;
  pass ABSOLUTE out-dir paths to replay_outdir.sh or the sync silently
  misses -- see FLASH_DECODE_DEBUG_STATUS.md).
- Run `cargo` tests outside the sandbox (Symbolica + target-dir issues
  cause spurious SIGABRT/failures); several placer tests fail
  pre-existing on this branch either way.

---

## 5. C=4, then demonstrating the benefit

### C=4

Once C=2 drains, C=4 is `ELASTICY_FLASH_DECODE_CHUNKS=4` with the same stack.
Two things to expect:
- The merge grows (`RepeatStatic count=4`, 4 finals per invocation), so
  color_8's CU/PMU demand rises again and `HWSIM_SPILL_EW_TARGET` may need to
  drop further. Watch the phase plan: if `color_8` stops merging with
  `color_9`, that is the same blocker as section 3.
- `HWSIM_ACCUM_RANK` may need re-sweeping; 3 was optimal at C=2 but the
  correct value is a function of the chunked stream's t_st nesting.

### Demonstrating the benefit -- REQUIRES LARGER SEQUENCE LENGTHS

The current workload cannot show the win. Per-request KV tiles are
`[12, 14, 28, 4, 4, 12, 42, 14, 8, 8, ...]`, i.e. `T` = 2-22 tiles. Two
problems:

1. **Padding dominates.** Each request is padded up to a multiple of C, so the
   wall-clock penalty is bounded by `C/T` (average `(C-1)/2T`). At `T=4` and
   C=4 that is ~40%. The knee of a C-sweep on this config would be a PADDING
   artifact, not the ring's capacity `K`, and would be misread as "K is small".
2. **There is barely any `N` to exploit.** The whole thesis is that parallelism
   scales with context length. At `T=2-22` there is nothing to interleave.

At realistic decode lengths padding becomes negligible (`tileN = 32`
tokens/tile):

| context | T | avg padding overhead, C=16 |
|---|---|---|
| 2k | 64 | 12% |
| 4k | 128 | 5.9% |
| 16k | 512 | 1.5% |
| 128k | 4096 | 0.18% |

against an Amdahl ceiling of `1/(0.22 + 0.78/K)` ~ 3.7-4.1x for K ~ 16-23.

**So: use `ELASTICY_UNIFORM_TOKENS=<N>` to get long, uniform sequences.**
Uniform also removes raggedness as a confound. Recommended protocol:

- One binary, `HWSIM_PLACER_SEED` **and** `HWSIM_ANNEAL_SECS` pinned, each arm
  run twice to bound residual spread.
- Arms: C=1 (reference), C=2, C=4 at a long uniform length (start ~4k tokens,
  `T=128`), same length across arms.
- Report cycles and `scripts/hbm_util.py` utilization.
- **Normalize by UNPADDED tile count.** Padded tiles are really fetched from
  HBM, so `rd_grants` counts padding as useful traffic: utilization can IMPROVE
  while useful throughput gets worse. Not normalizing manufactures a win.

Framing to keep honest: `BASELINE_STATS.md` has FA at 136,224 vs naive's
34,731, so FA is 3.9x SLOWER than naive today. A 3-4x chunking win brings FA to
PARITY with naive, not past it. The claim that actually matters is **scaling
with context length**, where naive cannot follow because it materializes the
full attention matrix. That is why the long-context run is the demonstration,
not the C-sweep on the small config.

---

## 6. Do NOT retry (each measured and refuted)

| direction | result |
|---|---|
| `HWSIM_MIN_STORAGE_LIMIT` / buffer capacity | refuted TWICE, incl. under the correct phase structure (14,516 vs 15,439) |
| `HWSIM_REPEAT_RANK` | zero effect at any value |
| Removing the inert mask for capacity | unnecessary now (the spill frees the tile) AND it breaks C=1 -- see `ecbf257`, FA deadlocked at CC 24,705 |
| Co-phasing more colors | `color_8_color_9_color_10` == `color_8_color_9` (~20 invocations) |
| Retyping EW-only groups onto MMU without a Meta home | `MATMUL_0PRE_0POST = [Matmul, ElementWise]`, no Meta slot |
| Fusing `exp(a-b)` into one node | no composite `MapFn`; BSV emits one `opc` per compute slot |
| `Bufferize(off_chip=True)` | Python-only field, absent from proto and serializer |
| Reducing `ELASTICY_BATCH` (1/16/32) | identical stall; `BATCH=2` is not even expressible (tile dim must be a multiple of 16, or 1) |
| `ELASTICY_NUM_HEADS=4` | demand unchanged |
| Fabric CU bump | fabric is fixed |

---

## 7. The flow will lie to you -- guards required

Four separate ways a run reported a stale or truncated result as if it were new.
All are handled in the scratchpad drivers; keep the guards.

1. **Reader hexes.** `-cp` does NOT generate them; `-x` does (needs `-d`'s
   plan). Syncing after `-cp` copies STALE hexes. This made the fabric read
   halved trip counts (`[3,4,7,1,...]` vs `[6,7,14,2,...]`) and stalled
   everything. Correct order: `-c -d -x -p`, then sync, then VERIFY contents.
2. **PackedConfigs freshness.** A failed PnR leaves the PREVIOUS graph on disk
   and `run_flow` continues; the replay then silently uses it. Check the file is
   NEWER than the run, not merely present.
3. **Symbolica** allows ONE unlicensed instance per MACHINE. A concurrent flow
   aborts PnR with SIGABRT, `run_flow` continues, and you get (2). Pre-flight
   `pgrep -f "run_flow.py|target/debug/pnr"`. Orphaned children survive
   `pkill` of the wrapper -- kill by PID.
4. **Placement is not reproducible from the seed alone.** Annealing is
   WALL-CLOCK bounded (`placer.rs:1084`), so iteration count varies with machine
   load. Two runs with byte-identical graphs deadlocked at 11,800 and 82,988.
   Pin `HWSIM_ANNEAL_SECS` **and** `HWSIM_PLACER_SEED`.

Also: `run_flow` prints "All stages completed successfully" while a stage
reports `FAILED`; and dfsim defaults to a 15 s cap
(`HWSIM_DF_SIM_TIMEOUT_SECS`) which truncates the layer's ~990k records and
looks exactly like a deadlock -- pass `--dfsim-timeout-secs 0` and check
`terminated == active` before reading any count.

---

## 8. Code changes: what is a real fix vs a temporary override

Real bugs found; all default to previous behaviour, so nothing is committed to
yet. **The overrides need real derivations before landing.**

| change | file | status |
|---|---|---|
| `HWSIM_TAKELAST_RANK` | `simple_step_perf_parser.rs:2537` | override. Real bug: `TakeLast.keep_last` only widens the DECLARED shape (`ops.py:3966`) and reaches neither proto, serializer nor hwsim; hardware selects by `t_st >= rank` with rank hardcoded 2. Fixture-proven: rank=1 drains B=2/B=4 where rank=2 deadlocks. **Needs derivation from the input stream's logical rank** (the constant's own comment says so). |
| `HWSIM_ACCUM_RANK` | `downtiler.rs:2534 visit_accum` | override. Real bug: hardcodes `accum_rank = rank + 2 = 4`, DISCARDING the frontend's `Accum.rank` (proto field 7, carried correctly to `nodes::Accum::rank`). Sweep: 4 -> 4 invocations, 3 -> ~10, 5 -> 3. **Needs to honour `node.rank`.** |
| `HWSIM_SPILL_EW_TO_MMU`, `_TARGET`, `_PREFER_MMU` | `packed_packing.rs` | new pass. Legal because codegen fills slots BY NODE TYPE and emits `tagged Invalid` for empty ones, and the BSV group tolerates an unconfigured primary slot (precedent: PMU sid=74). |
| `HWSIM_META_REFOLD` | `packed_packing.rs run_packing` | new pass. Real bug: `ensure_port_safe`'s `make_singleton` burns a whole tile per evicted Meta (+6 measured). |
| `HWSIM_META_EVICT_TO_IO`, `_IO_MAX` | `packed_packing.rs make_singleton` | prefer idle IO tiles' Meta slots over PMU. |
| `HWSIM_MIN_STORAGE_LIMIT` | `packed_codegen.rs` | diagnostic only; refuted. Can be deleted. |
| `HWSIM_REPEAT_RANK` | `codegen_config.rs` | diagnostic only; no effect. Can be deleted. |
| `HWSIM_PACK_TRACE_EW`, `HWSIM_PACK_STAGE_COUNTS` | `packed_packing.rs` | diagnostics worth keeping; the stage counts are how the PMU/IO/CU arithmetic in section 3 was found. |
| `passthrough` plumbed end-to-end | both `ops.proto`, `ops_pb2.py`, `ops.py`, both serializers, parser, `nodes::Bufferize`, `codegen_config`, `packed_codegen`, `fabric_builder` | **incomplete: `passthrough: True` still appears 0 times in emitted BSV.** One link is missing. The fabric implements it (`BSV_PMU.bsv rg_passthrough`) and codegen previously hardcoded `False`. Worth finishing -- it is the mode a reconvergent fast path needs (a STORING Bufferize gates release on the token slot and made things worse). |
| `ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE`, `_SPLIT_MERGE`, `_SUB_WB`, `ELASTICY_NO_MASK`, `ELASTICY_BUFFER_QKT_FASTPATH` | `flashattn.py`, `dynamic_combined_elasticy.py` | frontend knobs. Only `MERGE_OWN_PHASE=0` is needed for the recipe; the others were experiments and can be reverted. |

### How strong is each change's correctness argument?

Ask this first. The changes are NOT equally justified, and **none of them is
validated by a completed flash-decode run, because no flash-decode run
completes.** Their support is (a) demonstrably dropped fields, and (b) monotone
improvement in an invocation count on a STILL-FAILING run -- which is weak
evidence of the kind that already produced two false conclusions this session
(a "3.7x" credited to a passthrough flag that was inactive in all 55 emitted
configs, and a spinning loop read as 5,093 invocations of progress).

**Tier 1 -- a dropped field, provable by inspection.** The BUG is certain; the
VALUE chosen for the fix is not.

- `TakeLast` rank. `keep_last` exists only in `ops.py`; absent from both
  `ops.proto` copies, both serializers, and all of hwsim (grep-verifiable). The
  frontend DECLARES C finals per invocation -- and that declaration sizes the
  downstream `AW_LinearCfg.tensor_shape` (measured `(2,2,1,1)` = B*C) -- while
  hardware selects by `t_st >= rank` with rank hardcoded 2. Declared and actual
  diverge by exactly C.
  Why rank=1: measured the `t_st` histogram on the tap's input at C=2,B=2 --
  `t_st=0 x8, t_st=1 x3, t_st=2 x1`, so `t_st >= 1` selects exactly 4 = B*C.
  dfsim then gave exactly B*C at B=1/2/4 (2/4/8), and Bluesim drains the
  fixture at rank=1 where rank=2 deadlocks. BUT this is right for THIS tap's
  nesting depth, not in general -- the parser comment asks for a derivation
  from the input stream's logical rank. At C=1 the correct value is plausibly
  2, which is what `verify_c1.sh` Arm B tests (it forces rank=1 at C=1).
- `visit_accum` discards `Accum.rank` (proto field 7 -> parser ->
  `nodes::Accum::rank`, then ignored; hardcodes `rank + 2 = 4`).

**Tier 2 -- semantically neutral: the dataflow graph is unchanged.** Same nodes,
same edges, same operations; only WHICH PHYSICAL TILE hosts a group, or which
color a node belongs to, changes.

- Spill passes. Legal because codegen fills slots BY NODE TYPE and emits
  `tagged Invalid` for empty ones, and the fabric demonstrably tolerates an
  unconfigured primary slot -- live precedent `PMU sid=74` (`pmu1` EMPTY,
  `cu1 BinaryMap`) in a WORKING build. `ensure_port_safe` re-validates
  afterwards, so violations get split rather than silently emitted.
- `ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0` -- a coloring choice, justified by
  the root cause: any phase split in `attention -> merge -> o_proj` deadlocks.
- `HWSIM_META_REFOLD` -- reuses an existing trusted pass and re-runs
  `ensure_port_safe` after, bounded to 3 rounds. WEAKER than the two above:
  that pass was designed to run BEFORE port safety, so running it after may
  produce configurations its author did not consider.

**Tier 3 -- fitted, not derived. Treat as suspect.**

- `HWSIM_ACCUM_RANK=3` is curve-fitting. The sweep is monotone (5->3
  invocations, 4->4, 3->10, 2->10, 1->9) but there is **no first-principles
  reason 3 is correct**. It may be masking the real defect rather than fixing
  it. The dropped-field BUG is real; the VALUE is a guess.
- `HWSIM_META_EVICT_IO_MAX=3` is tuned to this graph's arithmetic
  (`color_8_PMU + 7 <= 36` and `color_8_IO + 2 <= 12`), not derived.

**Tier 4 -- not correct at all; a workaround that DISABLES a safety mechanism.**

- `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1` suppresses boundary-barrier insertion to
  dodge a port-assignment panic. It papers over the real bug (port safety is
  not re-checked after `phase_concat` splices) and could remove barriers that
  are genuinely needed elsewhere. **Must not survive into anything landed.**

### Independent bugs found, not needed for this goal

- **Port safety is not re-checked after splicing.** `pnr.rs`: `run_packing`
  (incl. `ensure_port_safe`) -> `phase_concat` SPLICES boundary PMUs -> codegen
  `assign_ports` PANICS (`group N out-degree 5 exceeds usable_ports=4`).
  `ensure_port_safe`'s own degree count also ignores intra-group back-edges
  that `port_assignment` charges, and `merge_adjacent_groups` deliberately
  creates them (21 of 35 merges). Worked around with
  `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`.
- **`UnaryMap.opc` is never emitted.** BSV declares
  `{opc, input_idx, output_idx, constant}`; codegen emits only the two indices,
  so all 34 UnaryMaps (including both `Exp`s) ship with NO operation. Hidden
  because `mkALU::compute_unary` is a stub. This is a NUMERICS bug and matters
  for real hardware.
- **`ForwardBuffered` crossings are never capacity-checked.** The `[T1]` check
  validates only SPLICED barriers. Real hole, but NOT this failure's cause.
- **Six frontend fields do not reach hardware**: `keep_last`, `off_chip`,
  `passthrough`, `UnaryMap.opc`, `Accum.rank`, and passthrough-through-plumbing.
  A test asserting every `ops.py` parameter survives to the emitted BSV would
  catch the whole class.

---

## 9. Test status

`cargo test --lib -- take_last flash_decode --test-threads=1` : **26/26 pass.**

`--test-threads=1` is REQUIRED: `run_example` sets `HWSIM_DF_GRAPH_JSON` /
`HWSIM_DF_TRACE_FILE` via process-global `set_var`, so parallel dfsim tests race
and report shifting, spurious failures. A parallel before/after comparison is
worthless.

Pre-existing failures unrelated to this work: `downtiled_matmul_t_has_retile...`,
`downtiled_matmul_t_no_retile...`, `attention_pb_operator_graph_components`
(SIGABRT).

Adding the proto `passthrough` field broke a struct literal at
`simple_step_perf_parser.rs:6004` -- `cargo build` passed while `cargo test`
did not. Fixed. Watch for this when adding proto fields.

---

## 10. Metric warning

**Do not use a raw `is_last=1` count as progress.** It counts SPINNING. A C=2
run showed "5,093 loop closes" while doing 4 invocations of real work -- one
close refiring 5,093 times. Count `step i=N fired` per index instead:

- healthy: broad distribution (i=1:120, i=2:120, ... i=6:68)
- spinning: one index dominating (i=3:5,092 while i=1:62)

Invocations = (fires of a low step index) / (num Selects x num_contexts), e.g.
120 / (3 x 2) = 20.
