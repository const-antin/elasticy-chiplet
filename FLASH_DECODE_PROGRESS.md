# Flash-decode autonomous run log (session 10, 2026-08-29 night)

Append-only. Newest at the bottom. Durable across context summarization.

## Goal
C=2 then C=4 flash decode DRAINING on the fabric (`Test complete`, 0 errors),
C=1 reference not regressed.

## Reference numbers
- C=1 pristine reference: **163,452** cycles (seed 42, anneal 30).
- C=2 baseline (pre-session): DEADLOCK ~15,169, 20/256 invocations.
- Fixture (full merge, FD_BUFFER_FASTPATH=0): DRAINS 2,189 (B=2) / 3,087 (B=16).

## Standing knob stack for C=2
    HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1
    HWSIM_META_REFOLD=1 HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1
    HWSIM_SPILL_EW_TARGET=13 HWSIM_SPILL_EW_TO_MMU=1
    HWSIM_ACCUM_RANK=3 HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0

## Invariant checks to run after EVERY PnR (before spending a replay)
    scripts/flash_decode_drivers/group_cycles.py <PackedConfigs.bsv>   # exits 1 on a bad cycle
Progress metric = per-index step-fire histogram, NOT raw is_last count.
Invocations = (fires of a low step index) / (num Selects x num_contexts) = /6 here.
BATCH=1 -> 8 invocations (i1=48). BATCH=32 -> 256 invocations (i1=120 seen at the plateau).

## Arm results
| arm | config | outcome | invocations |
|---|---|---|---|
| c2_perfinal | B=32 baseline | DEADLOCK 15,169 | 20/256 |
| c2_oglob | + retile-accum derive (no-op) | DEADLOCK 15,057 | 20/256 |
| c2_ar4 | accum_rank default 4 | DEADLOCK 10,855 | 3.7/256 |
| c2_cap3 / c2_caponly | global accum_rank cap 3 | DEADLOCK 7,504 / 7,382 | 0 |
| c2_batch1 | B=1 | DEADLOCK 11,287 | **8/8 ALL** |
| b1_io4 | B=1 + co-phase color_10 | FATAL stop-token err (st=15 vs 0) | 8/8 |
| b1_io1 / b1_io2 | B=1, META_EVICT_IO_MAX=1/2 | DEADLOCK 10,095 / 10,242 | 8/8 |
| b1_norefold | B=1, META_REFOLD=0 | DEADLOCK 11,043 | 8/8 |

## Root cause (verified)
Breaker-less group-level cycles in the C=2 packing. A group activates only on a
producer REQUEST, so a group-graph cycle with no `Select` (scan-ring feedback)
and no `Bufferize` (token credit) is a hard deadlock.
    C=1 pristine: 0.  C=1 + FULL knob stack: 0.  C=2: 1-2.
The C=2 ones: `IO11{KVRead,Partition,FilterLastTile} <-> PMU{Broadcast}` (in
every C=2 config) and `IO13{AW_Linear,Flatten,RepeatStatic,RepeatStatic} <->
PMU39{Promote,Promote,BinaryMap}` = output writer vs merge Div (at B=1, those
two are 2 of only 4 never-activated configs, wr_grants=0).
Survives META_REFOLD=0 and META_EVICT_IO_MAX=1/2, so it is the BASE packer.

## Fix under test
`merge_adjacent_groups` guard: refuse a merge that would close a breaker-less
group cycle (`merge_would_close_breakerless_cycle`, packed_packing.rs).
Opt out with HWSIM_ALLOW_BREAKERLESS_CYCLE_MERGE=1.

## REFUTED: group cycles are NOT the root cause
| b1_nocyc | B=1 + breaker-less-cycle merge guard | DEADLOCK 11,349, 139/143 activated | 8/8 |

The guard refused 34 merges (group count unchanged at 143, so no tile cost) and
the cycle count went **2 -> 4**, adding `CU11{UnaryMap} <-> PMU53{StepParallelize,
StepDeparallelize,TiledReshape}`. That pair shows the reasoning was wrong: a
group's slots are DISTINCT units with independent channels, so
`Parallelize -> CU -> Deparallelize` with the para/depara pair packed together is
a legitimate feed-forward path that merely leaves and re-enters one group. Both
configs sit on different tiles and both CAN activate. A group-level 2-cycle is
therefore not inherently a deadlock.

The C=1(0) vs C=2(1-2) count differential is real but NOT causal. Guards are now
OPT-IN behind `HWSIM_NO_BREAKERLESS_CYCLE_MERGE`, defaults restored, refutation
recorded at the helper in packed_packing.rs.

Still true and still the smallest target: at B=1 the fabric computes ALL 8/8
invocations, `sched_io.is_finished: 1`, `wr_grants=0`, and exactly 4 configs never
activate -- the output tail (writer + merge Div + 2 CUs).

`layer_v2.sh` now SNAPSHOTS PackedConfigs.bsv next to each log
(`l2_<label>_PackedConfigs.bsv`) so frontier/pc_groups analysis always has a
matched pair.

## Narrowed to ONE head at BATCH=1 (b1_nocyc, matched pair)
Only 3 configs never activate; the merge Div now DOES activate:
    CU28 {cu1=Accum(ADD_BF16, rank:1), mu1=RepeatStatic} ord1  ACTIVATED
     -> CU29 {UnaryMap, UnaryMap} ord2                        *NEVER*
     -> CU30 {UnaryMap, Flatten}  ord2                        *NEVER*
     -> IO13 {AW_Linear tensor_shape=(1,1,1,8), Flatten, RepeatStatic x2} ord1  *NEVER*
CU28's ONLY consumer is CU29, and CU28 is activated -- so CU28 never requests it.
All three dead units sit at the DEEPEST order_index on their tiles. Tile (0,5)
(IO16 ord0 + IO13 ord1) reports NOT done (mu1=0) even though an
`ETTRACE IO3M_FWD loc=(0,5) port=0 EndToken` arrived. CU-only tiles emit no
DONE_DBG, which is why (6,6)/(6,4) show nothing.

Reading: all compute finishes, but end tokens do not fully propagate, so
`put_done()` never fires, `resource_busy` never clears, and the deepest-slot
output tail never gets its tiles.

Note CU29/CU30 UnaryMaps emit NO opc (the known never-emitted `UnaryMap.opc`
bug). Harmless for drainage (mkALU is a stub) but confirms it in the layer.

## Next arms
1. flush-boundary sweep at B=1: HWSIM_ACCUM_RANK 1/2/4 and
   HWSIM_CHUNKED_ACCUM_BUF_RANK=1  [running]
2. `ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=1` at BATCH=1 -- the plan calls the
   own-phase merge architecturally clean but rejected it at B=32 on VOLUME
   (O(invocations x C)); at B=1 that is only ~16 tiles/stream, far inside a
   barrier PMU's ~1024 capacity. Never tested at B=1.

## Regression suite GREEN
`cargo test --lib -- take_last flash_decode --test-threads=1` => **26 passed, 0 failed**
(same as the pre-session baseline). All session-10 code is opt-in behind env
knobs defaulting to legacy behaviour:
    HWSIM_CHUNKED_REPEAT_RANK        (default 2 = legacy)
    HWSIM_CHUNKED_ACCUM_BUF_RANK     (unset  = legacy hardcoded 2)
    HWSIM_CHUNKED_RETILE_ACCUM_RANK  (unset  = legacy literal 4)
    HWSIM_ACCUM_RANK_CAP             (unset  = no cap)
    HWSIM_NO_BREAKERLESS_CYCLE_MERGE (unset  = legacy merging)
    ELASTICY_FLASH_DECODE_ST_FROM    (default 0 = the verified session-1 choice)

## REFUTED: writer declaration mismatch
`AW_LinearCfg.tensor_shape` is IDENTICAL in C=1-drains and C=2-deadlocks at the
same batch: `(1,1,2,8)`. Not a declared-vs-actual bug.

## Orchestration hazard (cost ~30 min, now avoided)
Several `sweep_layer.sh` invocations had been queued behind wait loops for 30+
minutes and were still alive, so arms from different sweeps interleaved and
clobbered `elasticy/instructions.hex`. Symptom: arm logs appearing out of order
(`b1_ar4` complete while `b1_ar1` had not started). Those logs were purged as
untrustworthy. **Run ONE sweep at a time and never nest a launch behind a wait
loop.** Also: `pgrep -f "foo"` matches the waiting shell's OWN command line --
use `pgrep -f "[f]oo"`.

## MISSING CONTROL (run this before trusting any BATCH=1 conclusion)
**Does C=1 drain at ELASTICY_BATCH=1?** Every BATCH=1 conclusion assumes the
output tail works at B=1 for the unchunked layer. That has never been tested --
the C=1 reference (163,452) is BATCH=32. If C=1 at B=1 also leaves the tail dead,
then the B=1 tail failure is a BATCH=1 artifact (e.g. a degenerate tile dim: the
plan notes `downtiler.rs:892` requires a tile dim that is a multiple of 16 OR
exactly 1, so B=1 is a special case) and NOT a C=2 bug -- and the whole B=1 line
of attack is invalid.

Also note: per-tile interconnect flit counts CANNOT attribute traffic to a
config, because a tile hosts several configs across phases (CU29's "dead" tile
carries 628 flits belonging to its order-0/1 residents). Only src->dst tile
PAIRS taken from a config's own `targets` are attributable.

## HOW TO RESUME (read this first)

Everything is in the working tree, nothing committed. All new code is opt-in;
`cargo test --lib -- take_last flash_decode --test-threads=1` is 26/26 green.

### Run one layer arm (~5 min while it deadlocks, ~30 min once it drains)
    scripts/flash_decode_drivers/sweep_layer.sh 2 "label:ELASTICY_BATCH=1 HWSIM_ACCUM_RANK=3 HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1"
Logs + a MATCHED PackedConfigs snapshot land in `example/out/fa_runs_logs/`.
**Never run two sweeps at once** -- they clobber `elasticy/instructions.hex`.

### Analyse a result (always use the matched snapshot, never the live BSV)
    scripts/flash_decode_drivers/frontier.py   <bsim.log> <l2_<label>_PackedConfigs.bsv>
    scripts/flash_decode_drivers/pc_groups.py  <PackedConfigs.bsv> PMU:39 CU:28 ...
    scripts/flash_decode_drivers/group_cycles.py <PackedConfigs.bsv> [reference.bsv]
    scripts/flash_decode_drivers/analyze_deadlock.py <bsim.log>

### Fixture loop (~10 s dfsim, ~2 min Bluesim) -- currently PASSING, use as a guard
    FD_SCANS=3 FD_BUFFER_FASTPATH=0 scripts/flash_decode_drivers/fd_dfsim.sh   2
    FD_SCANS=3 FD_BUFFER_FASTPATH=0 scripts/flash_decode_drivers/fd_bluesim.sh 2
Keep FD_BUFFER_FASTPATH=0: =1 builds a graph the layer does not have.

### Decision tree from the pending C=1-at-BATCH=1 control
- C=1 B=1 DRAINS  -> the B=1 tail failure is C=2-specific; keep drilling at B=1
  (only 3 configs dead, all compute done -- the smallest target available).
- C=1 B=1 FAILS   -> B=1 is degenerate (it is the only sub-plateau batch, since
  ELASTICY_BATCH must be 1, 16 or 32). Abandon B=1, return to B=32, and the
  target becomes the ~20-invocation capacity wall. Best remaining levers there:
  own-phase merge (O(inv x C) storage -- only viable at small volume), or
  attention-phase footprint reduction (~15 of 30 PMU groups are pure buffer
  hops; user has authorised rewriting the packer).

### Do NOT redo (all measured this session)
replay-Bufferize rank 1; global accum_rank cap; co-phasing color_10 (fatal
stop-token error); META_EVICT_IO_MAX 1/2/4; META_REFOLD=0; the group-cycle merge
guard; writer tensor_shape mismatch. Plus everything in the plan's section 6.

## More refutations at BATCH=1 (all clean, one arm at a time)
| b1_base | B=1 baseline reproduce | DEADLOCK 11,078, act 137, i1=48 | 8/8 |
| b1_st1  | + ELASTICY_FLASH_DECODE_ST_FROM=1 | DEADLOCK 10,096, act 131, i1=46 | slightly WORSE |

So flipping the merge zips' stop-token source is NOT the fix; session 1's
`st_from_input=0` stands. The knob remains (default 0) for future sweeps.
Baseline is reproducible to ~2% across 11,078 / 11,287 / 11,349.

## The frontier, isolated to ONE config (new tool: dead_edges.py)

`scripts/flash_decode_drivers/dead_edges.py <bsim.log> <MATCHED PackedConfigs.bsv>`

Method: `RMU[x,y]` covers only PMU memory units, and per-TILE flit totals are
useless (a tile hosts several configs across phases, so CU29's "dead" tile still
shows 628 flits from its order-0/1 residents). But a src->dst TILE PAIR with ZERO
flits is a sound NEGATIVE: nothing on that tile ever sent to that destination.
So "declared config edge whose tile hop carries no Tag_Data" is real evidence.

On the C=2 BATCH=1 run it reports exactly ONE config that is active, fed with
data, and emits nothing:

    CU28 ord1@(4,6) ACTIVE [cu1=Accum(ADD_BF16, rank:1), mu1=RepeatStatic(1)]
       DEAD out-hop -> CU29@(6,6) *NEVER* [UnaryMap, UnaryMap]

`(4,6)->(6,6)` carries **zero flits of any kind**. (The 16 Tag_Data leaving that
tile go to `(2,8)`, i.e. they belong to a different resident.) So CU28 never
requests CU29, and CU29 -> CU30 -> IO13(writer) all stay dead, `wr_grants=0`.

CU28 sits in the post-attention OUTPUT TAIL (o_proj / norm), which is IDENTICAL
between C=1 and C=2 -- chunking only changes attention+merge. Hence the control
below is decisive.

## STRONG LEAD: the CU-slot Accum flushes on `st`, and C=2 delivers st=0

`elasticy/src/SCU/Operators/AccumBigTile.bsv:69,95,118,124` gates the flush on

        if (st >= rank)

i.e. the **STOP TOKEN**, not `t_st`. (Contrast the PMU Bufferize accumulator,
whose `accum_rank` is a `t_st` level -- these are DIFFERENT mechanisms and were
conflated all session.)

Measured `(st, t_st)` of every Tag_Data flit arriving at CU28's tile (4,6) in the
C=2 BATCH=1 run:

        from (2,6):  (st=0,t_st=0) x8,  (st=0,t_st=2) x6
        from (3,9):  (st=0,t_st=2) x14, (st=4,t_st=2) x2   + 2 EndTokens

So **st=0 on 28 of 30 tiles**. CU28's `Accum(ADD_BF16, rank:1)` needs `st>=1`,
so it accumulates and (almost) never flushes -> never emits -> never requests
CU29 -> the whole output tail stays dead and `wr_grants=0`.

The post-attention tail (o_proj -> residual add -> norm) is IDENTICAL between
C=1 and C=2, so the suspicion is that the C=2 merge emits a stream whose stop
token is one level SHALLOWER than the unchunked path's. That is exactly what the
merge zips' `skip_stop_token_check: True` + `st_from_input=0` control
(session 1's Fix 1) -- the zip re-emits input 0's stop tokens verbatim.

NOTE flipping `ELASTICY_FLASH_DECODE_ST_FROM=1` did NOT fix it (10,096 vs
11,078), so it is not simply the wrong source; the finals side's st may be too
shallow on BOTH inputs.

### NEXT MEASUREMENT (decisive)
Compare the `st` histogram arriving at the norm Accum in C=1-drains vs
C=2-deadlocks. Use `dead_edges.py`/`pc_groups.py` on each run's MATCHED snapshot
to locate the `[cu1=Accum, mu1=RepeatStatic]` CU group, then histogram
`(st,t_st)` on the flits into its tile. If C=1 delivers st>=1 where C=2 delivers
st=0, that is the root cause and the fix belongs in the merge's stop-token
emission (or in deriving CU-Accum `rank` from the actual stream depth).

# ============================================================
# RETRACTION: the whole BATCH=1 line of investigation is INVALID
# ============================================================

**C=1 at ELASTICY_BATCH=1 also fails** -- the UNCHUNKED layer, which drains at
BATCH=32 (163,452):

    l2_c1_b1: act=121/128, ERR=1, wr_grants=0, NO terminator
    ERROR: BinaryMap received inputs with different stop tokens
      Input 1: st=15, t_st=0     <- STOP_TOKEN_MAX, a barrier-passed stream
      Input 2: st=0,  t_st=2

So `ELASTICY_BATCH=1` is a DEGENERATE configuration independent of chunking
(consistent with `downtiler.rs:892` requiring a tile dim that is a multiple of 16
OR EXACTLY 1 -- B=1 takes a special path). The same fatal signature appeared in
the b1_io4 arm.

**Everything derived from BATCH=1 is therefore about a BATCH=1 artifact, not
about flash decoding, and is retracted:**
- "at B=1 the fabric computes ALL 8/8 invocations and only the output tail dies"
- CU28 `Accum(ADD_BF16, rank:1)` as "the single head"
- the `st=0` / `AccumBigTile.bsv st >= rank` story at CU28
- the dead-edge frontier result
- b1_base / b1_st1 / b1_io1 / b1_io2 / b1_norefold / b1_nocyc / b1_own comparisons

The TOOLS built along the way are still good and general: `dead_edges.py`,
`st_at.py`, `frontier.py`, `pc_groups.py`, `group_cycles.py`, matched snapshots.
And the `AccumBigTile.bsv:69` fact (**CU-slot Accum flushes on `st >= rank`,
whereas a PMU Bufferize accumulator's `accum_rank` is a `t_st` level -- different
mechanisms, easy to conflate**) is a genuine, reusable insight.

**Lesson: run the unchunked CONTROL for any config knob before drawing chunked
conclusions from it.** B=1 looked like a free win (8 invocations < the ~20
plateau) and cost several hours.

## VALID TARGET (back to this)
C=2 at the DEFAULT ELASTICY_BATCH=32: DEADLOCK ~15,100, 20 of 256 invocations,
136/146 activated. Reference C=1 = 163,452. Since ELASTICY_BATCH accepts only
1, 16 or 32 and B=1 is degenerate, there is NO sub-plateau batch to hide in --
the capacity/activation wall must be fixed head-on.

Running: `c2_own32` = own-phase merge at B=32 (session 8: "composing own-phase +
early-reserve-the-barriers would likely reach C=2"; its O(inv x C) storage is
512 tiles at C=2, which the plan itself says fits a 1024-entry PMU).

## IMPORTANT (static, already measured): own COLOR != own PHASE

`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=1` at BATCH=32 produces a BETTER phase
plan than `=0`, which the whole plan assumes is required:

    OWN_PHASE=0 :  color_8_color_9                  (62 native)  + color_10_color_11
    OWN_PHASE=1 :  color_8_color_12_color_9_color_10 (59 native, {IO:9,PMU:30,CU:16,MMU:4})
                   + color_11 (6 native)

With the merge in its own COLOR (12), `color_8` stays small enough that
`phase_concat` merges colors **8 + 12 + 9 + 10 into ONE phase** -- i.e. attention
+ merge + o_proj co-phased, which is exactly what section 3 requires -- and it
does so with FEWER native groups (59 vs 62) and without needing
`HWSIM_META_EVICT_*`/`SPILL_EW` gymnastics to claw back capacity.

Sessions 4-7 concluded "the merge must be in the attention phase" and
implemented that as "the same COLOR". The requirement is the same **PHASE**;
forcing the same colour makes `color_8` too big and is counterproductive. The
knob name is misleading: `MERGE_OWN_PHASE=1` gives the merge its own COLOR, and
the phase planner then merges it back into one phase anyway.

This reopens `HWSIM_NO_UPSTREAM_BARRIER_SPLICE` (Tier 4, "must not survive")
and the whole spill/meta knob stack as possibly unnecessary -- retest them on
top of OWN_PHASE=1.

## own-phase merge at B=32: better phase plan, SAME plateau
| c2_own32 | OWN_PHASE=1, B=32 | DEADLOCK 13,708, act 133/142 | **20/256** (i1=124) |

Identical plateau to OWN_PHASE=0 (20/256) despite a strictly better phase plan
(8+12+9+10 co-phased vs 8+9). Combined with session 7b (co-phasing an extra
colour also gave ~20), the ~20-invocation plateau is **INVARIANT TO PHASE
STRUCTURE**. That rules out the phase boundary as its cause, and retires
"co-phase more colours" for good.

Plateau is now known invariant across: phase structure (3 plans), accum_rank,
storage limits (but see below), meta/spill knobs, placer seed, batch size, mask,
splice. That pattern says ONE fixed structural cause -- most likely the
FIFO/credit volume on the finals path (session 8 measured tap PMU
`storage_limit: 10`, feeders 5/8).

## NEXT: re-test storage limit under the NEW phase plan
Session 8 explicitly left this open: "`HWSIM_MIN_STORAGE_LIMIT` is UN-refuted: it
was measured useless only while the absorbers' units never activated". Both
earlier refutations were taken when the consumer phase never started. Now
133/142 configs activate and attention+merge+o_proj are co-phased, so the
absorbers DO run -- the measurement can finally discriminate.
    OWN_PHASE=1 + HWSIM_MIN_STORAGE_LIMIT=65535

## Per-final release, DEEP mode (`HWSIM_CHUNKED_FINALS_DEEP=1`) -- testing the plan's blocker 1 for real
The landed `derive_chunked_finals_bufferize_ranks` walk stops at compute nodes,
and the layer's taps fan straight into an `Accum` and a `BinaryMap`, so on the
layer it is INERT (prints nothing). Section 4b blocker 1 ("per-final release")
has therefore never actually been tested on the layer. DEEP mode also traverses
`Map`/`Accum`, so the walk reaches the merge-epilogue spill Bufferizes that
session 8 measured as holding finals to end-of-workload. Opt-in; shallow (legacy)
remains the default.

## B=32 arm table (the valid regime)
| arm | phase plan | outcome | invocations |
|---|---|---|---|
| OWN_PHASE=0 + full knob stack | color_8_color_9 | DEADLOCK 15,169 | 20/256 |
| OWN_PHASE=1 + full knob stack | color_8_color_12_color_9_color_10 | DEADLOCK 13,708 | 20/256 |
| OWN_PHASE=1, knobs STRIPPED | color_8 \| color_12_9_10_11 **SPLIT** | DEADLOCK 10,570 | **4**/256 |

So: co-phasing the attention->merge->o_proj chain gets you 20 invocations, and
splitting it gets 4 -- section 3's rule confirmed again. The spill/meta knob
stack IS load-bearing (it is what makes the co-phasing fit); my speculation that
OWN_PHASE=1 might make it unnecessary is REFUTED. `HWSIM_NO_UPSTREAM_BARRIER_SPLICE`
(Tier 4) is still in every working arm and still needs replacing properly.

**20/256 is a hard ceiling across every phase structure tried.** Whatever limits
it is inside the co-phased region, not at a phase boundary.

# ============================================================
# ROOT CAUSE (valid B=32 regime, dead-edge analysis on a MATCHED pair)
# ============================================================

`dead_edges.py` on the c2_own32 run (B=32, 20/256 invocations) reports exactly
ONE frontier -- a config that is ACTIVE and fed with data whose declared hop
carries no flits at all:

    PMU76 ord1@(5,4) ACTIVE [pmu1=Bufferize, mu1=TiledReshape, mu2=Reshape, mu3=Flatten]
        Bufferize rank=2 storage_limit=5 accum_rank=Valid 4 accum_reduces_t_st_level=True
      --DEAD hop--> PMU39 ord1@(7,4) ACTIVE [Bufferize, Flatten, Flatten, Promote]
        Bufferize rank=2 repeat_cfg{count: 2}   <- the merge's RepeatStatic(C) replay

Everything else dead is downstream of it (PMU39->PMU40, MMU6->PMU77,
PMU44->PMU84).

**PMU76 is a RETILED accumulator on the merge path with accum_rank=4, while the
three `visit_accum` accumulators on that path have 3.** Its exact frontend
identity is NOT yet confirmed -- I initially wrote "PMU76 is m_glob", but m_glob
is declared as a plain `Accum(fn=Max, accum_rank=1)`, which the parser turns into
`nodes::Accum` and `visit_accum` lowers (so it would already be 3). PMU76 must
therefore come from an `AccumRetile`, i.e. one of the two literal
`accum_rank = Some(4)` sites in `visit_accum_retile_vector` /
`visit_accum_retile_row_vector`. CONFIRM via the derivation's print before
believing any identity claim. (Line 2513's `rank+2` site is inside `visit_map`,
i.e. the systolic matmul partial sums -- correctly NOT touched.)

What IS solid, independent of identity: the dead edge itself. `HWSIM_ACCUM_RANK` only patches
`visit_accum`, so it never reached this node -- which is exactly why session 6b
measured accum_rank as helping "and then saturating": it fixed 3 of the 4 merge
accumulators and could not touch the 4th.

Consequence chain: m_glob flushes two levels too deep -> never emits -> the
RepeatStatic(C) replay never fires -> the merge zips never fire -> the finals
path fills its credits -> the rings stall at ~20 of 256 invocations.

Independently corroborated: the SAME unit (a Bufferize + retile stack at
accum_rank=4 feeding the replay) was fingered in the earlier OWN_PHASE=0
baseline, under a different placement and a different phase plan.

## Fix under test
`retile_accum_rank` now honours the node's OWN `rank` (`node.rank + 2`) instead of
the literal 4, for all `AccumRetile`. Self-targeting: m_glob declares
`accum_rank=1` -> 3 (matching its siblings); a matmul retile accumulator
declaring 2 keeps 4. That is the crucial difference from `HWSIM_ACCUM_RANK_CAP`,
which forced ALL of them to 3 and wrecked the attention rings (15,169 -> 7,382).
Opt-in behind `HWSIM_CHUNKED_RETILE_ACCUM_RANK=1`.

## DEEP mode is INERT BY CONSTRUCTION -- dead end, superseded
`HWSIM_CHUNKED_FINALS_DEEP=1` still fires zero times (`deepfired=0`).
Reason: `derive_chunked_finals_bufferize_ranks` runs POST-downtile, where
`nodes::Accum` no longer exists -- it has already been lowered to a `Bufferize`
with `accum_rank` set -- and the pass deliberately `continue`s at those. So
adding `Accum` to the transparent set cannot do anything. Adding `Map` alone does
not help either, because the merge path's next Bufferize downstream of a Map is
always one of those accumulators.

Superseded anyway: the real defect is the accum_rank ON one of those
accumulators (PMU76 / m_glob), which the targeted `retile_accum_rank` fix
addresses directly. The whole "per-final release via Bufferize rank" framing from
plan section 4b blocker 1 was aimed at the wrong field.

## Tooling bug that invalidated a whole queue (fixed)
`run_queue.sh`'s `BASE` was only `HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42`,
omitting the spill/meta stack that `sweep_layer.sh`'s BASE includes. Every arm
run through it therefore placed a SPLIT phase (`color_8` alone) and collapsed to
~4 invocations -- so `c2_deep` (DEADLOCK 10,449, inv=4, Phase 'color_8') was NOT
a comparison against the 20/256 arms at all. Results moved to
`QUEUE_RESULTS_invalid_nobase.txt`; BASE now matches sweep_layer.sh.

The lock DID work: it refused the second queue instead of letting two run
concurrently, so nothing was corrupted this time -- only wasted.

**Guard for any future runner: assert the phase plan is the co-phased one before
believing an arm.** `grep -oE "^Phase 'color_8[a-z0-9_]*'"` must show
`color_8_color_9` (OWN_PHASE=0) or `color_8_color_12_color_9_color_10`
(OWN_PHASE=1). A bare `color_8` means the knob stack did not take effect and the
arm is meaningless. run_queue.sh already prints this per arm -- READ IT.

## CAVEAT on dead_edges.py (read before trusting it)
"Declared edge whose tile hop carries no Tag_Data" is a sound NEGATIVE (nothing
sent), but it is **necessary, not sufficient** evidence of a bug. A merge that
legitimately absorbs finals and replays them only at drain -- the
"absorb-then-replay-at-drain" schedule session 8 called a LEGAL schedule -- would
show exactly the same dead hop at a mid-run stall, because the replay has not
happened yet.

So `PMU76 --DEAD--> PMU39` is consistent with BOTH:
  (a) PMU76's accumulator never flushes (a real bug), and
  (b) PMU76 flushes only at end-of-workload by design, and the run stalled first
      for an upstream capacity reason.

Discriminator: if PMU76's accum_rank comes from `visit_map` (line 2573, the
matmul systolic partial sums) then 4 is the normal matmul value and (b) is more
likely; if it comes from `visit_accum_retile_*` (4763/4814) then it is the odd
one out among the merge accumulators and (a) is more likely. The
`HWSIM_CHUNKED_RETILE_ACCUM_RANK` print settles which -- if it does not fire,
PMU76 is a matmul accumulator and the "m_glob flushes too deep" story is WRONG.

All four accum_rank sites, for reference:
    2573  visit_map                      rank+2  (matmul systolic partials)
    2993  visit_accum                    HWSIM_ACCUM_RANK / derivation
    4763  visit_accum_retile_vector      retile_accum_rank
    4814  visit_accum_retile_row_vector  retile_accum_rank

## Note on the failed c2_mglob queue attempt
Both arms reported "NO BSIM LOG (PnR or encode failed)" with no cdxp log at all,
immediately after I had pkill'd a previous queue mid-arm. Re-running the same arm
manually DOES proceed normally, so the failure was leftover state from the kill,
not the code change. Lesson: after killing a queue mid-arm, verify a single arm
runs manually before launching another queue.

Also: `pkill -f "run_queue.sh"` kills any of MY OWN wrapper commands whose command
line contains that string. Use a PID, or a pattern that cannot match the wrapper.

# ============================================================
# RETRACTION 2: the PMU76 / retiled-accumulator root cause is REFUTED
# ============================================================

| c2_mgdbg | HWSIM_CHUNKED_RETILE_ACCUM_RANK=1 (16 nodes, accum_rank 4->3) | DEADLOCK 9,931, act 71/142, **0 invocations**, no mx | CATASTROPHIC |

Same shape as the global `HWSIM_ACCUM_RANK_CAP=3` (7,382 / 63 / no mx). So:

1. **`accum_rank = 4` is CORRECT for retiled accumulators.** All 16 `AccumRetile`
   nodes in the layer declare frontend rank 1, so "honour node.rank" is NOT
   self-targeting -- it is effectively the global cap minus `visit_map`, and it
   breaks the attention rings just the same.
2. **The "PMU76 never flushes" root cause is WRONG.** The dead hop
   `PMU76 --> PMU39` was interpretation (b) after all: a legal
   absorb-then-replay-at-drain that had not replayed when the run stalled. The
   dead-edge caveat above was the right worry and I should have weighted it
   before writing "ROOT CAUSE".
3. Session 6b's "accum_rank helped then saturated" needs no extra explanation:
   3 is right for `visit_accum` accumulators and 4 is right for retiled ones.

`HWSIM_CHUNKED_RETILE_ACCUM_RANK` stays OPT-IN (default = legacy literal 4) with
this refutation recorded at the helper.

## Knob space is now EXHAUSTED for the 20/256 ceiling
Refuted or measured-neutral: phase structure (3 plans + co-phasing), accum_rank
(both families, both directions), Bufferize replay rank, per-final-release
Bufferize rank (inert by construction), storage limits (3x), meta/spill eviction
variants, group-cycle merge guard, merge-zip st_from_input, barrier splice,
batch size (B=1 degenerate; 16/32 both above the ceiling), seeds, mask.

**The next step is instrumentation, not another knob.** The user authorised a
fabric rebuild. What is needed is the identity of the channel whose credits are
exhausted at the ~20-invocation stall -- i.e. add a backpressure/credit trace to
the interconnect or PMU output FIFOs and rebuild (~40 min), then read it directly
instead of inferring. Every inference-based attempt in sessions 5-10 has failed,
and three of them (group cycles, PMU76, BATCH=1) produced confident wrong answers.

## LIVE: the [T1] reconvergence buffer -- the lever I overlooked all session
The merge epilogue is `Accum(chunk axis) -> RepeatStatic(C)` (reduce-and-
re-expand) zipped against an UNBUFFERED fast path (`m_final_bc -> w_sub`). That
is exactly the [T1] reconvergence bug class, and pnr.rs has a built-in fix for
it -- `buffer_reconvergent_fast_paths`, gated behind **`HWSIM_RECONV_BUFFER`**,
which is OPT-IN and was never set on any layer run this session or (per the
plan) in sessions 5-9 either.

Why it fits the evidence better than anything tried:
- The FIXTURE cannot exhibit it: at B=2/B=16 the fast path's credits never
  exhaust, which is exactly why the fixture drains while the layer does not.
- The plateau is a fixed ~40 finals per stream (20 invocations x C=2), which
  matches "the only buffer on this edge was interconnect credit space (~25
  tiles)" from the T1 note -- a credit-depth limit, not a phase or rank problem.
- It is invariant to phase structure, accum ranks, storage limits and seeds,
  all of which leave the fast path unbuffered.

Caveat from pnr.rs's own comment: at 7+ sites the inserted 4-channel Bufferize
pairs can overflow the per-group port budget ("needs at least 5 simultaneously
live lanes" vs usable_ports=4). If PnR fails that way, combine with the spill
knobs or apply it to the merge edge only.

NOTE the fixture's `FD_BUFFER_FASTPATH=1` is the STEP-level equivalent of this,
and it made the fixture WORSE -- but that was with the replay/accum rank
clobbering also in play, and the fixture is credit-rich. Do not treat that as a
refutation of the layer case.

## WHY the [T1] pass was inert: its threshold excludes chunked merges
`phased_pnr.rs::buffer_reconvergent_fast_paths` selects a reconvergence only if
the re-expanding `RepeatStatic.count > HWSIM_RECONV_MIN_REPEAT` (**default 25**):

    let threshold = env HWSIM_RECONV_MIN_REPEAT else 25;
    Some(rs) if rs.count > threshold => rs.count, _ => continue

The merge's re-expansion is `RepeatStatic(count = chunk_factor = 2)`, so with
`HWSIM_RECONV_BUFFER=1` the pass reports **"buffered 0 reconvergent fast-path
edge(s)"**. The heuristic was calibrated on UNCHUNKED configs, where the repeat
factor equals the volume the fast path must hold (its comment lists factors
1,2,16 / 1,2,32 / 1,2,8,128). For flash decoding that identity breaks: the factor
is C=2 but the stream is 256 invocations.

Directly testable: `HWSIM_RECONV_BUFFER=1 HWSIM_RECONV_MIN_REPEAT=1` makes
count=2 pass the filter and buffers the merge's fast path.

# ============================================================
# METHODOLOGY WARNING: run-to-run variance spans 4-20 invocations
# ============================================================

`c2_reconv` and `c2_reconv0` are the **same configuration** --
`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE` defaults to `"1"`
(`os.environ.get(..., "1") != "0"`), so passing it explicitly is a no-op. Yet:

    c2_reconv    DEADLOCK 12,996  act=133  inv=20   Phase color_8_color_12_color_9_color_10
    c2_reconv0   DEADLOCK 10,280  act=126  inv=4    Phase color_8_color_12_color_9_color_10

**Identical config, identical phase plan, 5x different invocation count.**

Cause: annealing is WALL-CLOCK bounded. Pinning `HWSIM_ANNEAL_SECS=30` fixes the
TIME but not the ITERATION COUNT, which varies with machine load -- so placement
still varies run to run (see [[placer-is-nondeterministic-pin-hwsim-placer-seed]]).
With several Bluesim/PnR jobs having been in flight this session, load varied a
lot.

**Consequences -- read before trusting any single-run comparison above:**
- The "20/256 ceiling" is really **4-20/256 depending on placement**.
- Any arm reported at inv=4 may be placement noise, NOT the knob. That makes the
  single-run refutations of `c2_own_clean` (inv 4) and `c2_deep` (inv 4) UNSAFE,
  and weakens the "co-phasing is required" inference drawn from them.
- Arms at inv=0 with NO `mx` at all (`HWSIM_ACCUM_RANK_CAP`, `c2_mgdbg`) are
  qualitatively different -- the Selects never even got a trip count -- so those
  refutations stand.
- The plan's own section 5 says "each arm run twice to bound residual spread".
  I did not do that, and should have.

**Required from here: run every arm at least twice**, and treat differences
smaller than the 4-20 spread as noise. Better: quiesce the machine (one job at a
time -- run_queue.sh now enforces this) and consider raising
`HWSIM_ANNEAL_SECS` so the anneal converges rather than being truncated
differently each time.

# ============================================================
# RETRACTION 3: the c2_t1 "phase regression" was a FAILED PnR
# ============================================================

The `c2_t1` / `c2_t1b` arms (T1 buffer, `HWSIM_RECONV_MIN_REPEAT=1`, 9 sites)
reported "DEADLOCK 10,918, inv=4, Phase 'color_8_color_12'". That is FICTION:
their PnR **panicked**

    thread 'main' panicked at src/hwsim/passes/port_assignment.rs:383:
    group 20 in-degree 5 exceeds usable_ports=4

so the replay used a PARTIAL PackedConfigs.bsv. `layer_v2.sh`'s guard checked
that the file was NEWER than the run, which it was -- PnR panicked only after
emitting earlier phases. **Freshness is not success.** Guard now also aborts on
`panicked at|exceeds usable_ports`.

Corrected reading of the T1-at-9-sites experiment: it does not "cost tiles and
break co-phasing"; it **fails PnR outright** on the port budget, which is exactly
what pnr.rs's own comment predicts for 7+ sites. So T1 buffering at 9 sites is
untestable as-is, and the reason to restrict it to the merge edge is the PORT
BUDGET, not tile pressure.

Added `HWSIM_RECONV_CHUNKED_ONLY=1` (phased_pnr.rs): keep only sites whose
fast-path input traces back through single-input nodes to a `TakeLast` tapping a
`Scan` with `chunk_factor > 1` -- i.e. the flash-decoding merge and nothing else.
Should yield 1-3 sites instead of 9 and stay inside the port budget. UNTESTED.

This is the third confident-but-wrong conclusion this session (after group cycles
and PMU76/BATCH=1). Common cause: acting on a single run without checking that
the run was VALID. The guards now cover: stale hexes, stale PackedConfigs,
PnR panic, fabric $error with no terminator, split phase plan, and concurrent
queues.

# ============================================================
# RETRACTION 3 IS ITSELF WITHDRAWN -- the guard was the bug
# ============================================================

`panicked at src/hwsim/passes/port_assignment.rs ... exceeds usable_ports=4`
lines are **NORMAL** in this flow. The packer wraps port assignment and CATCHES
those panics, retrying with a different grouping -- the log visibly continues
afterwards ("Merged 2 meta-only group(s) into spare Meta slots") and a full phase
plan is emitted. A single run contains several such lines.

The PnR-panic guard I added therefore turned every HEALTHY run into a FATAL:
`v_base`, `d_a`, `d_b`, `d_c` all "failed" because of my guard, not because of
PnR. Guard replaced: it now requires a phase plan to have been emitted and merely
REPORTS the retry count.

Consequences:
- The `c2_t1` / `c2_t1b` results are **VALID after all**: T1 at 9 sites really
  does end up with phase plan `color_8_color_12` (co-phasing lost) and inv=4.
  The port violations are absorbed by the packer's retry, which splits groups --
  which is itself how the extra Bufferizes cost the co-phasing. So the reason to
  restrict T1 to the merge edge stands, just via group-splitting rather than an
  outright PnR failure.
- The "PnR is deterministic" conclusion from d_a/d_b/d_c stands (all three
  identical), but it was measuring my guard, not PnR.
- **The run-to-run variance question is still OPEN.** The only evidence for it
  remains `c2_reconv` (inv=20) vs `c2_reconv0` (inv=4), same config. That needs
  a clean replication now that the guard is fixed.

This is the 4th wrong turn tonight, and the second caused by trusting my own
tooling without validating it. Validate a new guard against a KNOWN-GOOD run
before trusting it to reject anything.

# ============================================================
# FIRST REAL SIGNAL: chunked-only T1 buffer
# ============================================================

`HWSIM_RECONV_CHUNKED_ONLY=1` works exactly as designed:

    [T1] buffered 1 reconvergent fast-path edge(s) pre-downtile
    [T1 reconv] RepeatStatic x2 -> Map 175: buffering its other input

ONE site (the merge's reconvergence), and the phase plan is PRESERVED
(`color_8_color_12_color_9_color_10`) -- unlike the 9-site version, which lost
the co-phasing to the packer's group-splitting retries.

    e_a    baseline                 inv=4   DEADLOCK 10,367  act=126
    e_b    baseline (identical)     inv=5   DEADLOCK 10,763  act=129
    e_t1c  chunked-only T1, 1 site  inv=20  DEADLOCK 13,132  act=134  <- best act seen

**BUT the variance is now CONFIRMED and large.** Two back-to-back identical
baselines gave 4 and 5, while earlier identical baselines (c2_own32, c2_reconv)
gave 20. So the baseline distribution spans 4-20 and e_t1c's 20 sits INSIDE it.
One run proves nothing. PnR/packing is deterministic (identical
"178 -> 145 groups" every time), so the variance is placement -- annealing is
wall-clock bounded, so pinning `HWSIM_ANNEAL_SECS` fixes the time budget but not
the iteration count, which moves with machine load.

Running 3 baseline + 3 chunked-only-T1 at `HWSIM_ANNEAL_SECS=120` to damp the
placement noise and get distributions rather than points.

# ============================================================
# REFUTED: chunked-only T1 buffer gives NO improvement
# ============================================================

Replicated, 3 runs each, `HWSIM_ANNEAL_SECS=120`:

    baseline          inv=20   inv=5    inv=20      (act 133 / 129 / 133)
    chunked-only T1   inv=20   SPIN     inv=20      (act 134 / 126 / 134)

**20 vs 20 in the good mode: no effect.** The apparent "20 vs 4/5" from the
single earlier comparison was baseline placement variance, exactly as feared.

Two further facts from this:
1. **Baseline variance is confirmed and bimodal**: identical config gives inv=5
   or inv=20 depending on placement (packing is bit-identical every run at
   "178 -> 145 groups", so it is the placer). A longer 120 s anneal did NOT
   remove it. Any future single-run comparison in this project is worthless;
   3+ replicates minimum.
2. **`inv = i1/6` is not a safe metric.** Arm `f_t2` reported "inv=840" of a
   possible 256 -- i1 had fired 5040 times, i.e. the Select was SPINNING on one
   close (plan section 10's exact warning). `run_queue.sh` now flags spinning
   instead of printing a nonsense number.

So the T1 reconvergence lead is closed as a FIX, while the underlying defect
found along the way remains real and worth reporting:
**`buffer_reconvergent_fast_paths` can never fire on a chunked graph**, because
it requires `RepeatStatic.count > HWSIM_RECONV_MIN_REPEAT` (default 25) and a
flash-decode merge's count is `chunk_factor` (2, 4, ...). `HWSIM_RECONV_CHUNKED_ONLY=1`
now makes it selectable for exactly the merge edge (1 site, co-phasing preserved),
which is the right plumbing even though it does not fix the plateau.

# ============================================================
# FINAL STATE (end of session 10) -- READ THIS FIRST
# ============================================================

## Bottom line
**Flash decode does NOT drain.** C=2 on `dynamic_combined_elasticy_fa` stalls at
**20 of 256 invocations** (or 5, depending on placement). C=4 was never reached.
No goal from FLASH_DECODE_FINISH_PLAN.md section 1 is met on the layer.

The ONE plan milestone that IS met: the minimal chunked-cascade FIXTURE drains
with the full merge -- `Test complete` at 2,189 (B=2) and 3,087 (B=16), 21/21
configs, 0 errors, dfsim-exact cardinalities. That closes section 4b's fixture
requirement, and it also proves the fixture cannot reproduce the layer's blocker.

## Tree state: SAFE
- `cargo test --lib -- take_last flash_decode --test-threads=1` => **26/26 pass**.
- Every code change is OPT-IN behind an env knob defaulting to legacy behaviour,
  so the default flow is byte-identical to the start of the session. Verified by
  stash/restore.
- Nothing committed.

## Real defects found (worth landing independently of the plateau)
1. `HWSIM_ACCUM_RANK=3` is **DERIVED, not fitted** -- `visit_accum` hardcodes its
   Bufferize rank to 2 and emits `rank+2`, discarding the frontend's
   `Accum.rank=1`, which under the same convention gives exactly 3. Promote out
   of the plan's Tier 3.
2. `buffer_reconvergent_fast_paths` **can never fire on a chunked graph**: it
   requires `RepeatStatic.count > 25` and a flash-decode merge's count is
   `chunk_factor`. New `HWSIM_RECONV_CHUNKED_ONLY=1` makes the merge edge
   selectable (1 site, co-phasing preserved). Does not fix the plateau, but the
   pass was silently inapplicable and that is a bug.
3. `visit_accum_retile_vector` / `_row_vector` hardcode `accum_rank = Some(4)` as
   a LITERAL, unreachable by `HWSIM_ACCUM_RANK`. (Measured: 4 is CORRECT there --
   forcing 3 is catastrophic -- so this is a latent hazard, not a live bug.)
4. `ELASTICY_BATCH=1` is degenerate: the UNCHUNKED layer also fails there with
   `BinaryMap received inputs with different stop tokens` (st=15 vs st=0).
5. `MERGE_OWN_PHASE=1` yields a strictly BETTER phase plan than the plan's
   assumed `=0` (`color_8_color_12_color_9_color_10`, 59 native vs
   `color_8_color_9`, 62). Own COLOUR != own PHASE; sessions 4-7 conflated them.

## The measurement problem (most important methodological finding)
Identical configs give **inv=5 or inv=20**. Packing is bit-identical every run
("178 -> 145 groups"), so it is the PLACER; a 120 s anneal does not remove it.
**Every single-run comparison in sessions 5-10 -- including the ones the plan's
knob stack rests on -- is therefore suspect.** Use 3+ replicates.
Also `inv = i1/6` silently reports nonsense on a spinning run (one arm showed
"840 of 256"); `run_queue.sh` now flags it.

## The 20/256 plateau: what it is NOT (all measured this session)
phase structure (3 plans, co-phasing more colours), accum_rank (both families,
both directions), Bufferize replay rank, per-final-release Bufferize rank (inert
by construction -- runs post-downtile where Accum is already a Bufferize),
storage limits (3x), meta/spill eviction variants, group-level cycles, merge-zip
`st_from_input`, barrier splice, batch size, seeds, mask, T1 reconvergence buffer
(1 site or 9).

## Recommended next step: INSTRUMENT, do not infer
Every inference-based attempt in sessions 5-10 has failed, and FOUR this session
produced confident wrong answers (group cycles; PMU76/m_glob; the BATCH=1 chain;
a PnR guard that failed healthy runs). The user has authorised a fabric rebuild.
What is needed is the IDENTITY of the channel whose credits are exhausted at the
~20-invocation stall: add a backpressure/credit trace to the interconnect or the
PMU output FIFOs, rebuild (~40 min), and read it. `dead_edges.py` and `st_at.py`
already exist to consume that data.

Do NOT spend more runs on knobs.

# ============================================================
# MEASURED (not inferred): the stall is DEMAND starvation, not credit exhaustion
# ============================================================

Fabric rebuilt with `DEBUG_IC_STATS 1` (VCInterconnect.bsv) -- the built-in
per-port counter dump. New binary 04:00; 37,800 IC_STATS lines captured on a C=2
run (`ic_base`, DEADLOCK 10,512, inv=4). Analysed with the new
`scripts/flash_decode_drivers/ic_stats.py`.

Top CRED_STALL at end of run (cumulative over ~10,500 cycles):

    tile(2,8) port2  cred=56  delivered=156   CU11/CU14 [BinaryMap,BinaryMap]
    tile(2,8) port0  cred=42  delivered=169
    tile(7,2) port1  cred=24  delivered=18    PMU5/PMU36 [Bufferize]   <- worst RATIO
    tile(1,2) port1  cred=14  delivered=18
    ... everything else <= 13

**No port is credit-starved.** A port genuinely blocked at the deadlock would
accumulate thousands of stall cycles during the 5,000 idle cycles that precede
detection; the maximum seen is 56. `CRED_STALL` only increments when an output
HAS a flit and lacks credit, so quiescent counters mean the outputs are EMPTY.

Combined with `readyNE = 0` on every scheduler (no pending channel-open
requests anywhere) and 4 CU / ~14 PMU units still marked busy, the fabric ends in
**demand starvation**: units sit idle waiting for data or tokens that never
arrive -- NOT backpressure.

**This refutes the credit-depth family of explanations**, including the story
that the ~20-invocation plateau equals "~25 tiles of interconnect credit" (the
[T1] note's figure), which was the motivation for the whole reconvergence-buffer
line. It also explains why buffering the fast path changed nothing: there was
never a full buffer to relieve.

**Where that points instead:** something upstream stops PRODUCING. The remaining
candidates are token/end-token protocol (a `Bufferize` token round trip that
never completes) or a stream-cardinality mismatch that leaves one operator
waiting for a tile that will never be emitted. Both are visible in the RMU
(`DEBUG_RMU`, already on) TOKEN_OUT / ET / SELF_LOOP events, which
`frontier.py` and `st_at.py` can already consume -- start from the units that
are still `busy` with `readyNE=0` and walk their token edges, not their data
edges. Every attempt so far chased DATA edges.

`DEBUG_IC_STATS` is left at 1 (the current binary matches). Set it back to 0 in
`elasticy/src/Interconnect/VCInterconnect.bsv` and rebuild
(`make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest`)
to drop the ~38k lines per run.

# ============================================================
# THE PROBLEM, STATED PRECISELY (supersedes earlier framings)
# ============================================================

## Measured tile-residency comparison
| config | configs / tiles | max depth | configs NOT at order 0 | outcome |
|---|---|---|---|---|
| fixture | 21 / 21 | 1 | 0%  | DRAINS |
| layer C=1 | 136 / 64 | 3 | 52% | **DRAINS** |
| layer C=2 | 142 / 68 | 4 | 52% | stalls at 20/256 |

C=1 has the SAME 52% sharing and near-identical depth and drains. So **tile
time-multiplexing is NOT the defect** -- an earlier framing of mine that said the
mapping is "fundamentally incompatible" is WRONG and is retracted.

## What is actually wrong
A tile runs its `order_index = k` config until that config's ENTIRE stream ends,
then advances (`Scheduler.bsv`: `resource_busy` clears only in `put_done()`,
which requires all outputs' end tokens dequeued). That is fine when stacking
order matches PHASE order -- a later-phase unit behind an earlier-phase unit just
waits its turn, and phases really are sequential.

It deadlocks only for a unit that must run **CONCURRENTLY** with attention.
Flash decoding's merge is exactly that: a per-invocation epilogue that must
consume invocation n's finals while the rings produce n+1. Placed behind an
attention unit, it can only start after attention ends; attention ends only after
the merge drains. Circular wait (session 4b, re-confirmed).

C=1 has no such unit, which is the entire difference.

## Therefore
**The ~10 merge units must be at `order_index` 0 (dedicated tiles).** The
attention phase already uses 30-36 of 36 PMU tiles, so there is nowhere to put
them. `HWSIM_EARLY_RESERVE_GIDS` (session 8) proved reservation works
mechanically -- reserved units sat alone on their tiles -- but could not be
extended to all 10 for exactly this reason.

**This is a capacity problem with a concrete target, not a mystery.** It also
explains why every rank / storage / phase / reconvergence knob was irrelevant:
none of them create tiles.

## Why the upper-level simulators pass
- dfsim: no tiles, unbounded per-operator concurrency -> cannot model this.
- Bluesim FIXTURE: 21 configs on 21 tiles, nothing shared (0% above order 0) ->
  cannot model this either. Its drainage is necessary but not sufficient.

## The fix (the work the user already authorised)
Attention-phase PMU footprint reduction: the plan measured ~15 of 30 attention
PMU groups as pure buffer hops (`Bufferize+RepeatStatic` x6, etc.), each burning a
whole tile because a tile has ONE pmu slot. Free ~10 tiles and the merge becomes
co-resident at order 0. Levers, in order:
  (a) eliminate/fold redundant zip-feeder Bufferizes at graph level -- audit which
      are load-bearing for credits vs cargo-culted by the spill pass;
  (b) auto-derive the early-reserve set (groups on tap->merge paths) instead of
      hand-written gids;
  (c) fabric size as an explicit parameter of the C-scaling study.

# ============================================================
# ROOT CAUSE, MEASURED: a merge accumulator's flush level exceeds its
# input stream's maximum nesting depth, so it never flushes
# ============================================================

Method: `dead_edges.py` found the emitting frontier, then the (st, t_st) of every
Tag_Data flit arriving at each merge accumulator's fabric group was histogrammed
from the interconnect trace.

    PMU73  [pmu1=Bufferize, mu1=Broadcast]  accum_rank=Valid 3, accum_reduces_t_st_level=True
           ACTIVE, fed with data, emits NOTHING
           T_ST histogram of arriving data: {0: 56, 1: 36, 2: 10}
           MAX t_st = 2, flush needs t_st >= 3  ->  *** CAN NEVER FIRE ***

    PMU38  [Bufferize, Flatten, Flatten, RepeatStatic, BinaryMap]  accum_rank=Valid 3
           T_ST histogram: {1: 24, 2: 2, 3: 64}
           MAX t_st = 3  ->  fires normally

Consequences, all previously-unexplained observations now accounted for:
- PMU73 absorbs every invocation and never releases. A PMU spills to off-chip
  NATIVELY, so it does this WITHOUT backpressure -- which is why IC_STATS shows no
  credit starvation (max CRED_STALL 56), why outputs are EMPTY, and why raising
  `storage_limit` was refuted three times. Capacity was never the limit.
- Everything downstream is never REQUESTED (activation is demand-driven,
  Scheduler.bsv `handle_request`), hence `readyNE = 0` everywhere and the dark
  region of 16 configs: the merge zips, the RepeatStatic(C) replay, o_proj, the
  AW_Linear writer.
- **The merge never STARTS.** All prior framings -- "the merge can't drain",
  "boundary capacity", "order_index residency", "group cycles", "interconnect
  credits" -- were wrong, and the residency story is explicitly refuted by
  PMU84 (order 0, sole config on its group) also never activating.

## Why every blanket accum_rank experiment failed, in both directions
PMU73 needs `<= 2` (stream depth 2); PMU38 needs `3` (stream depth 3). They need
DIFFERENT values:
    blanket 4 -> starves both (baseline: 4 invocations)
    blanket 3 -> fixes PMU38, starves PMU73 (~10-20 invocations)
    blanket 2 -> fixes PMU73, makes PMU38 flush too often
That is exactly session 6b's sweep shape (4->4, 3->~10, 2->~10). A single global
value cannot work.

## The actual fix
Derive hardware `accum_rank` PER NODE from that node's input stream depth, which
is what the LIMITATION comments in `visit_accum` / the parser have been asking
for. The frontend declares `accum_rank=1` ("reduce the innermost axis") for all
three merge accumulators; the HARDWARE level differs because the operand shapes
differ -- `m_glob` reduces a row-vector `[rows, 1]`, `o_glob` reduces
`[rows, head_dim]` which is retiled and one level deeper.

Verification available without a fabric rebuild: the (st, t_st) histogram per
accumulator group, as above. The derived value must satisfy
`accum_rank <= max t_st arriving` for the node to fire at all, and should equal
the level that closes exactly once per output.

# ============================================================
# SESSION 10, LATE: what is ELIMINATED, with replicated evidence
# ============================================================

## Reproducible baseline
`HWSIM_ACCUM_RANK=3 HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1` (+ BASE spill/meta stack),
C=2, B=32: **DEADLOCK ~13,200, exactly 20 of 256 invocations, 3/3 replicates**
(d3a/d3b/d3c: 20/20/20). Default accum_rank=4 gives 4/5/5. So
**`HWSIM_ACCUM_RANK=3` is CORRECT and load-bearing** -- my earlier claim that it
was harmful is RETRACTED; the plan was right.

## The phase boundary is NOT the cause  (this is new and decisive)
`ELASTICY_NO_MASK=1 HWSIM_SPILL_EW_TARGET=11` frees enough CU that the phase
planner merges EVERYTHING:

    Phase 'color_8_color_12_color_9_color_10_color_11'  {PMU:32, IO:9, CU:16, MMU:3}

i.e. attention + merge + o_proj + output in ONE phase, 3 phases total, **no split
anywhere in the chain** -- section 3's rule fully satisfied. It STILL stalls at
**inv=20** (12,855). So the ~20-invocation ceiling is INSIDE the co-phased region
and is not a boundary/barrier problem. Retires: "co-phase more colours", the
boundary-barrier story, and the CU-capacity framing.

The CU arithmetic, for the record: big phase floors at CU 14 with
SPILL_EW_TARGET<=11 (9 gives 14 too); color_11 needs 3; 14+3=17 > 16, so the
boundary was 1 CU group away -- and `ELASTICY_NO_MASK=1` closes it. Useful
capacity knowledge even though it does not fix the stall.

## Accumulator FILL is uncorrelated with progress
d4b: 0 never-fill units, inv=5.  d3a: 3 never-fill units, inv=20.
So the `[rank, accum_rank]` FILL WINDOW mechanism (real: BSV_PMU
`phase7_accum_*` + PMUTypes.bsv:152 `processStopToken`, fill completes only for
`rank <= st <= accum_rank`) is NOT the bug. `accum_health.py` measures the wrong
objective. Discarded as a target.

## The merge has NO retiled accumulator  (hypothesis killed by the walk trace)
`HWSIM_CHUNKED_WALK_TRACE=1` prints every Accum/AccumRetile with its colour:

    Accum       161,167,169   colour=12  (MERGE)   <- all three found by the walk
    AccumRetile 172,174,179   colour=9   (o_proj)
    AccumRetile 17,24,31 / 21,28,35 / 58,70  colours 2,3,5 (qkv/attention)

**There is no AccumRetile in the merge colour.** The merge's three reductions are
plain `Accum`, which `HWSIM_ACCUM_RANK` already reaches (emitted nodes 384/414/415
all `accum_rank=Some(3)`). Therefore:
- "the merge's retiled accumulator has a hardcoded rank 4 unreachable by the knob"
  is WRONG and retracted;
- the reproducible frontier group `[Bufferize,TiledReshape,Reshape,Flatten]`
  with accum_rank=4 is a COLOUR-9 (o_proj) retile -- DOWNSTREAM of the merge, so a
  symptom of the merge not producing, not the cause;
- `HWSIM_CHUNKED_RETILE_ACCUM_RANK` targets nothing useful (documented in-code).

## Where that leaves the search
The stall is inside one phase, with no boundary, correct accum ranks, no credit
starvation (IC_STATS max CRED_STALL 56), nothing full (PMUs spill off-chip
natively), and 129-135 of ~137 configs activating. The reproducible dead edges are
all DOWNSTREAM of the merge. So the question is narrowed to:
**why does the merge stop producing after ~20 invocations, when nothing is full
and nothing is blocked?**

Tools that now exist for that: `dead_edges.py` (frontier), `accum_health.py`
(fill/drain per accumulator), `ic_stats.py` (per-port credit/consumer stall,
needs DEBUG_IC_STATS=1), `st_trace.py` (dfsim (st,t_st) ground truth),
`HWSIM_CHUNKED_WALK_TRACE` (which nodes the chunked-finals walk sees, with
colours), `pc_groups.py`, `frontier.py`, `group_cycles.py`, matched config
snapshots, and `run_queue.sh` (serialised, locked, spin-guarded).

# ============================================================
# BREAKTHROUGH: the RECONVERGENCE is the defect (bisected)
# ============================================================

`ELASTICY_FLASH_DECODE_SIMPLE_MERGE=1` (new, flashattn.py) keeps the three
per-chunk finals taps AND the chunk-axis reduction -- so the m_next_bc
3-consumer broadcast and the chunked Scans are untouched and o_proj's shape
contract still holds -- but drops the RECONVERGENT chain: no `m_glob Accum(Max)`,
no `RepeatStatic(C)` re-expansion, no `Sub`/`Exp`/`Mul` weighting. Just
`Div(Accum(o_final), Accum(l_final))`. NUMERICALLY WRONG on purpose; a structural
probe only.

| metric | baseline (full merge) | SIMPLE_MERGE |
|---|---|---|
| invocations | 20 / 256 | **256 / 256** |
| is_last / commit_discard | 120 / 120 | **1536 / 1536** |
| distinct mx seen | 6, 7, 14 | **2,3,4,6,7,14,21,22,35,40,41,64** |
| deepest step index | i<=13 | **i=60 (96 fires each)** |
| wr_grants (off-chip writes) | **0** | **21** |
| deadlock cycle | ~13,200 | 77,421 |

So with the reconvergence removed the layer computes the ENTIRE 256-invocation
workload, every loop close commits, requests across the whole ragged length
distribution are processed (including the largest, mx=64), and output actually
reaches DRAM. It still deadlocks at 77,421 -- a residual teardown/end-token
issue -- but the work is done.

**Conclusion: the ~20-invocation ceiling is caused by the reduce-and-re-expand
reconvergence zipped against the unbuffered fast path, NOT by the taps, the
phase structure, capacity, accum ranks, storage, credits, or ordering** (all
separately eliminated above).

## But buffering the fast path does NOT fix it
`HWSIM_RECONV_BUFFER=1 HWSIM_RECONV_MIN_REPEAT=1 HWSIM_RECONV_CHUNKED_ONLY=1`
inserts exactly 1 Bufferize on the merge's fast-path edge with the co-phasing
preserved, and gives inv=20 (e_t1c), 20/spin/20 (f_t1..3) -- no improvement. So
this is NOT a pure credit/capacity reconvergence; something STRUCTURAL in the
chain is wrong. Next bisect: add the pieces back one at a time
(Accum(Max) -> RepeatStatic(C) -> Sub -> Exp -> Mul).

Prime suspect for the first step: **m_glob is `Accum(fn=Max)`, and PMU
accumulate is ADD-ONLY by design (no accum_fn field in BufferizeConfig; the IR's
`nodes.rs:1167` comment claiming one is wrong).** The layer emits exactly ONE
`AccumulateConfig{opc: MAX_BF16}` (a CU slot, which does carry an opcode) -- but
if placement ever puts that reduction on a PMU accumulator instead, it silently
computes ADD. Test: swap m_glob's fn to Add and see whether the layer drains.

## Tooling correction
`run_queue.sh`'s spin guard used an ABSOLUTE `i1 > 400` threshold and therefore
flagged this -- the first fully-working run of the session -- as "SPINNING,
invocation count MEANINGLESS". A healthy full run has i1 = invocations * 6 = 1536.
Guard now uses only the ratio test (one index dominating a deeper one).

---

## Session 11 — the defect is a CARDINALITY bug in the Accum lowering

### What is actually wrong (measured, three independent confirmations)

The merge's `Sub` (`w_sub`) receives an End token on **both** inputs and emits
**no** End. Not starvation — everything flows. The cause is that its two inputs
carry **different tile counts**:

```
TakeLast#76 (m_final)                    12 tiles, End
 ├─ ch(fast) -> Sub input 0              12 tiles, End      correct
 └─ Bufferize#135 (m_glob's Accum)       12 tiles, End      WRONG: must be 6 = 12/C
      -> Bufferize#144 (the re-expand)   24 tiles, End      WRONG: must be 12
        -> Sub input 1
Sub#80 out                               12 tiles, NO End
```

`m_glob`'s Accum **does not reduce**: 12 in, 12 out, where C=2 demands 6. The
re-expand still multiplies by C, so the zip's two inputs are 12 and 24. The 12
surplus tiles strand on the deep input, its End token sits behind them forever,
the `Sub` therefore never forwards an End, `Scheduler.bsv put_done()` never
fires, `resource_busy` never clears, and every later slot on that tile starves.
**That is the 20-of-256-invocations deadlock, seen from the graph level.**

Retroactively explains both surviving clues:
- `SIMPLE_MERGE` reaches 256/256 invocations because it DELETES the
  mis-reducing Accum's re-entrant path (replicated: 77,421 and 77,405 cycles).
- `MGLOB_FN=add` (Max->Add) stays at 20 because the reduction FUNCTION was never
  implicated — the reduction CARDINALITY is.

### Where the bug is: the lowering, not the STeP program

`accum_rank=2` and `=3` are **illegal at the STeP level** — `BinaryMap`'s shape
check rejects them (`IndexError: tuple index out of range`). So the frontend's
`accum_rank=1` ("reduce the innermost, i.e. chunk, axis") is correct.

`downtiler.rs::visit_accum` then says so itself:

> NOTE the frontend's own `Accum.rank` (proto field 7, carried to
> `nodes::Accum::rank`) is DISCARDED here -- the Bufferize rank is hardcoded to 2

Derivation of the right value: pre-downtile the stream is `[B, KV, C]` and
`Accum(rank=1)` folds `C`. `visit_accum` asserts the downtiler adds exactly two
axes (`assert_eq!(new_dim.len(), tile_size.len() + 2)`), so the stream becomes
`[B, KV, C, s0, s1]` and folding `C` needs **rank 3**. The hardcoded **2** folds
only `[s0, s1]` — the two sub-tile axes — and never crosses the chunk boundary.
Hence 12 in, 12 out. `HWSIM_CHUNKED_ACCUM_BUF_RANK` exists to override it.

### L4: the standalone flash-decode region now RUNS (~60 s, attributable)

`step_tl/tests/test_flash_decode_region.py` drives the real `build_static` and
now compiles, places and simulates. Four things it needed:

1. **Colour the test's own IO.** Left at the default `group_id=0` the loads and
   store form their own colour, which sits in a CYCLE with the attention and
   merge colours, so `phase_concat` contracts all of them into one bundle:
   `bundle 0 (colors [0, 7, 8]) ... needs {CU: 17} ... cannot supply`.
   With the IO coloured and `FD_GID_MERGE=12` it places as
   `color_8` (CU 14) + `color_12` (CU 3) — the SAME 14+3=17 arithmetic measured
   on the full layer, now reproduced standalone.
2. **Run `ContractKvReads`/`ContractKvWrites` before downtiling** (pnr.rs does;
   the dfsim test did not) or the downtiler panics with
   `Downtiler does not support node: CacheReadAddrGen`.
3. **Feed the real reader hex** (`FD_READER_HEX_DIR`). Without it every Select
   panics `Select: ctr_max must be at least 1, got 0` — a harness artifact that
   in the channel counts looks EXACTLY like real upstream starvation (the whole
   scan region reads 0 tiles). This one nearly cost a wrong diagnosis.
4. **Apply protobuf colours** (`apply_protobuf_colors`), or every `meta.context`
   is `None` and colour-gated passes take a different branch than pnr.

Drivers: `scripts/flash_decode_drivers/l4.sh` + `l4_verdict.py`. The verdict
locates the reconvergence STRUCTURALLY (dfsim node ids move every run): the
Broadcast, downstream of a TakeLast, with one tap feeding a 2-input Map directly
and another reaching that same Map through a Bufferize. Matching on "any 2-input
Map with a Bufferize on one side" instead selects the final `Div` and reports a
spurious MATCH.

### Orchestration rule learned the hard way (again)

L4 and the Bluesim queue CANNOT run concurrently: `layer_v2.sh` aborts if any
`run_flow.py` is alive (Symbolica allows one unlicensed instance per machine), so
my L4 experiments silently killed a 3-arm queue (`buf_fin`, `st3`, `buf_fin_nm`
all "NO BSIM LOG"). Since L4 answers in 60 s what Bluesim answers in 30 min, the
rule is: **iterate on L4 until the verdict line PASSES, then spend one Bluesim
run to confirm.**

### New knobs (all opt-in, defaults unchanged)

- `ELASTICY_FLASH_DECODE_MERGE_STAGE=0..5` — staged bisect of the epilogue.
- `ELASTICY_FLASH_DECODE_MERGE_ACCUM_RANK` — STeP `accum_rank` on the three
  merge Accums. Only 1 is legal; 2 and 3 fail the shape check.
- `ELASTICY_FLASH_DECODE_BUFFER_FINALS=1` — passthrough Bufferize on
  `l_final`/`o_final`. Built on the hypothesis that those are the unrecognised
  reconvergent fast paths; NOT YET MEASURED (its Bluesim arm was the one my own
  L4 runs killed). Now a lower priority than the cardinality fix, and possibly
  unnecessary once the reduce actually reduces.
- `FD_GID_LOAD` / `FD_GID_ATTN` / `FD_GID_MERGE`, `FD_TILE`, `FD_SLUG`,
  `FD_TIMEOUT_SECS`, `FD_READER_HEX_DIR` — L4 harness.

### THE FIX (measured, replicated)

`downtiler.rs::visit_accum` hardcoded the lowered Bufferize's rank -- the
REDUCTION BOUNDARY -- to 2, discarding the frontend's `Accum.rank`. Its own
neighbour `visit_bufferize` lowers an ordinary Bufferize with `copy.rank += 2`,
which is the convention `visit_accum` should have followed.

For chunked-finals Accums the correct rank is `node.rank + 3` (= 4 at the
frontend's legal `accum_rank=1`): +2 for the axes the downtiler adds, +1 for the
chunked scan's own per-chunk level -- the same shift that forces `TakeLast`'s
hardcoded 2 to become 1 under chunking.

Sweep at `node.rank == 1`, C=2, on L4:

| buf_rank | zip fast | zip slow | verdict |
|---|---|---|---|
| 1 | 12 | 24 | MISMATCH (no reduction) |
| 2 (old default) | 12 | 24 | MISMATCH (no reduction) |
| 3 | 12 | 16 | MISMATCH |
| **4** | **12** | **12** | **MATCH, End propagates, 0 channels stuck without an End** |

`HWSIM_ACCUM_RANK` (the flush level) cannot substitute: it moves the reduction
factor 1 -> 3, skipping the required 2. That is why a year of `HWSIM_ACCUM_RANK`
sweeping never fixed this.

Now DEFAULT ON. Safe by construction: `chunked_finals_accums` is empty unless the
graph has a chunked scan, so unchunked graphs keep the legacy 2 and are
bit-identical. `HWSIM_LEGACY_CHUNKED_ACCUM_BUF_RANK=1` restores the old
behaviour.

**RETRACTION (same session).** I first reported "0 divergent channels graph-wide"
from `l4_expected.py`, which compares measured tile counts against
`walk_shape_tiled`. That was a VACUOUS green: **183 of 186 channels have a
DYNAMIC `walk_shape_tiled` (`VarView`) and cannot be checked at all**, so the
comparison covered 3 channels. The tool now prints its own denominator. The real
terminal-state signal is `missing_End_channels`, measured from the trace: 0 at
C=2 under the fix, 8 at C=4 and C=8.

**AND THE FIX IS INCOMPLETE.** `buf_rank=4` passes at C=2 but NOT at C=4 or C=8:

| C | tiles/chunk | zip fast | zip slow | slow/fast | missing End |
|---|---|---|---|---|---|
| 2 | 2 | 12 | 12 | 1 | 0 |
| 4 | 1 (degenerate) | 8 | 16 | 2 | 8 |
| 8 | 1 (degenerate) | 16 | 64 | 4 | 8 |

The reduce factor is stuck at 2 regardless of C, so a single constant cannot be
right -- the rank has to come from the graph. `nodes::Scan.chunk_factor` IS
available pre-downtile (that is how `chunked_takelast_indices` finds these
nodes), so it can be carried into the Downtiler and used. Note the C=4/C=8 runs
above are also DEGENERATE (1 KV tile per chunk = a single-step scan), so C
dependence and tiles-per-chunk dependence are still confounded; a sweep holding
tiles/chunk fixed at 2 and 4 while varying C is what separates them.

**Recipe change:** `accum_rank` is derived as `buf_rank + 2`, so the correct
`accum_rank` is now 6. Recipes pinning `HWSIM_ACCUM_RANK=3` (load-bearing only
BECAUSE `buf_rank` was the broken 2) now fight the fix and must drop it.

### Refuted along the way (do not redo)

- `ELASTICY_FLASH_DECODE_MGLOB_FN=add` (Max -> Add): inv=20, deadlock 13,047.
  The reduction FUNCTION was never implicated.
- `HWSIM_ACCUM_RANK` = 2, 3, 4 on L4: all MISMATCH. It is the flush level, not
  the fold rank.
- `HWSIM_CHUNKED_ACCUM_BUF_RANK=1` (honour the frontend rank literally, which the
  old comment proposed): MISMATCH, identical to the broken default.

### The st histogram: the reduce is st-THRESHOLD based, and the "divide by C" model is WRONG

`hwsim-df/operators/accum.rs` flushes on `tin.st >= self.rank` with
`out_st = tin.st - rank`. So the number of tiles the reduce emits at rank r is
exactly `count(st >= r)` over its input -- st-based, as the user said, NOT t_st.
`scripts/flash_decode_drivers/l4_st.py` prints that histogram and solves for r.

At the PASSING point (C=2, TOKENS=128, buf_rank=4), on the reduce tap:

```
20 tiles;  st=2: 16   st=3: 2   st=4: 2
count(st>=2) = 20   count(st>=3) = 4   count(st>=4) = 2
```

So the Accum emits **2** tiles and the slow path still carries **20** -- the
reduce/expand round trip is effectively IDENTITY there. That kills the model I
had been reasoning with ("reduce by C, expand by C, so the fix is the rank that
divides by C"): the expand is not simply x C even though
`visit_repeat_static` sets `buf.self_loop_repeat = count`.

**A numerical concern that must not be buried.** `count(st>=3) = 4` equals
regions = B x KV = 2 x 2, which is the semantically right number of global maxima
(one per region). `count(st>=4) = 2` is HALF that, i.e. buf_rank=4 appears to
reduce ACROSS KV HEADS. It drains, but that is very likely numerically wrong.
Drainage was the agreed scope and numerics were explicitly out of it, so this is
reported, not fixed -- but "C=2 passes at buf_rank=4" should NOT be read as
"flash decoding is correct at C=2". The batch-variation sweep (B=2 vs B=4 at
fixed C) is what tests the over-reduction directly, since `regions` changes with
B while C does not.

### Measured rank sweep at C=4 (TOKENS=128, 2 tiles/chunk)

| buf_rank | zip fast | zip slow | verdict |
|---|---|---|---|
| 3 | 24 | 64 | MISMATCH |
| 4 | 24 | 48 | MISMATCH (ratio 2) |
| 5 | | | pending |
| 6 | | | pending |

If neither 5 nor 6 passes, no rank -- constant OR derived from `chunk_factor` --
expresses this reduction, and the defect is in the token/replay structure driving
the expand rather than in the Accum's threshold. That would be a more
fundamental change than the one-line rank fix, and it is the honest reading of
the evidence so far.

### No rank can fix this: the chunk boundary is missing from the finals stream

`count(st >= 5)` on the reduce tap is **0 at every C**, so buf_rank 5 and 6 flush
ZERO times -- those arms are answered analytically, not worth running.

The available flush counts on the reduce tap are `{total, 4, 2, 0}` and they are
the SAME at C=2 and C=4:

```
C=2  TakeLast out: 20 tiles  [st2:16 st3:2 st4:2]   >=3:4  >=4:2  >=5:0
C=4  TakeLast out: 24 tiles  [st2:20 st3:2 st4:2]   >=3:4  >=4:2  >=5:0
```

whereas the chunked scan's own output DOES scale with C:

```
C=2  Select out: 32 tiles  [st1:8  st2:24]
C=4  Select out: 32 tiles  [st1:16 st2:16]
```

Same total, and the `st=1` population doubles exactly as C doubles. So the chunk
structure IS encoded at the scan and is NOT visible in `TakeLast`'s output.

**Hypothesis (not yet safe):** `TakeLast` is where the per-chunk stop-token
boundary is lost, which would mean no `accum_rank` can ever reduce over chunks --
the information is not in the stream the Accum sees. That would explain why
sweeping `HWSIM_ACCUM_RANK` never fixed this.

**Why it is not yet safe:** every C=4 run so far is WEDGED, so its trace is
truncated at the deadline, and high-`st` tiles arrive at the END of a stream --
truncation under-counts exactly the levels being compared. Only the C=2 run
drained (`missing_End_channels=0`), so only its counts are known-complete. The
clean test is to find a `HWSIM_TAKELAST_RANK` that makes C=4 DRAIN and then
compare its st structure against C=2's draining run. That sweep
(`HWSIM_TAKELAST_RANK` x `HWSIM_CHUNKED_ACCUM_BUF_RANK`, 3x3, at C=4) is running.

Tooling added: `l4_st.py` (solves for the rank from the st histogram) and
`l4_st_chain.py` (st histogram per operator along the scan -> TakeLast -> merge
chain, which is what localised this).

### Proposed route for C >= 4: a STREAMING merge (no reconvergence at all)

The merge is reconvergent only because of HOW it is written: compute `m_glob`
over all C chunks first, then go back and rescale each chunk by
`exp(m_c - m_glob)`. That is reduce-and-re-expand by construction, it is the [T1]
bug class, and it needs a chunk-level stop token that the finals stream does not
appear to carry.

The standard streaming formulation avoids it entirely. Fold the C chunk results
PAIRWISE with the online-softmax combine:

```
(m, l, O)  (+)  (m_c, l_c, O_c):
    m' = max(m, m_c)
    a  = exp(m  - m'),  b = exp(m_c - m')
    l' = a*l + b*l_c
    O' = a*O + b*O_c
```

This is numerically EXACT (not an approximation), it is associative, and it is a
single sequential reduction over the chunk axis -- no reduce, no re-expand, no
zip against an un-reduced sibling, so no [T1] reconvergence and no dependence on
an `accum_rank` reaching a chunk boundary.

Why it should lower well here, specifically:
- It is the SAME computation the attention already performs successfully over the
  TOKEN axis, as three coupled `Scan`s (`scan_m` / `scan_l` / `scan_o`,
  flashattn.py:880/1001/1016). The merge would be the same three Scans with the
  CHUNK axis as the loop axis.
- `Scan` already takes exactly what is needed: `in1`, an optional second per-step
  operand `in2`, `fn1`/`fn2`, and a per-invocation trip-count stream `ctr`.
- The trip count for the chunk axis ALREADY EXISTS: `chunk_ctr`
  (`static_parallel.py:234`, lowered via `MetadataGen`), which is a
  per-request per-chunk count -- precisely a `ctr` stream.

Cost: a real rewrite of the epilogue in flashattn.py, not a constant. Benefit: it
removes the entire bug class rather than tuning around it, and it is
C-independent by construction, which is what "no restrictions on C" requires.

Recommend deciding between this and continuing the rank hunt AFTER the C=2
Bluesim layer A/B lands, since a working C=2 layer changes the priority.

### TakeLast: t_st vs st, and a RETRACTION

Two mechanisms, now measured, that together explain why no `accum_rank` ever
worked:

1. **`TakeLast` decides on `t_st`; the merge `Accum` flushes on `st`.**
   `take_last.rs`'s own module doc: *"'Last' is decided per tile from `t_st`
   against a static `rank`"* and *"`st` cannot express this"*. Meanwhile
   `accum.rs` flushes on `tin.st >= self.rank`. The finals boundary is WRITTEN in
   t_st and READ in st.
2. **Only t_st carries the chunk structure.** On TakeLast's output:
   `count(st>=3)` = 4 at both C=2 and C=4, while `count(t_st>=3)` = 2 and 4 --
   it scales with C. So the reducer reads the one field that does not encode
   chunks.

**RETRACTION.** I claimed the correct finals count (8) "is exactly
`count(t_st>=2)`", and concluded TakeLast's rank should be 2 instead of the
derived 1. That is WRONG: on TakeLast's input at C=2 the distribution is
`t_st{0:12, 1:10, 2:8, 3:2}`, so cumulative `>=2` is **10**, not 8. The 8 I
matched against is the EXCLUSIVE count of `t_st==2`. No threshold yields 8, so
"just use rank 2" is not the fix.

**What the numbers actually say.** At C=2 with 4 regions x 2 chunks the invariant
predicts 8 chunk-ends, of which 4 are also region-ends. The measured cumulative
t_st counts are `{32, 20, 10, 2}` -- containing neither 8 nor 4, and the deepest
level holds only 2 tiles where 4 regions demand 4. **The t_st levels themselves
are mis-stamped**, which matches the parser's own admitted limitation
(`simple_step_perf_parser.rs`, TakeLast arm):

> LIMITATION: still assumes exactly one logical level beneath the scanned axis;
> deeper nesting needs a real derivation from the input stream's logical rank.

That is exactly the L4/real-builder case: `[B, KV]` sit above the chunk axis, so
there are TWO levels above it, while the `derived_rank = 1` was tuned on the L3
fixture, which has one (its comment cites "the chunked flash-decode cascade
fixture (C=2, B=2, tc=6)" -- no KV-head axis). The L3 fixture is why the
derivation looks right and is wrong on the real graph.

Histograms are exhausted; the next evidence is the ORDERED (st, t_st) sequence
(~32 tiles, readable directly) -- `scripts/flash_decode_drivers/l4_seq.py`.

## ROOT CAUSE (2026-08-29, late): the Scan fold's `t_st` MAX destroys the chunk boundary

Localised by tracing one scan chain hop by hop on a DRAINING C=2 run
(`scripts/flash_decode_drivers/l4_path.py`). Identical in all three chains
(m / l / o):

```
Select#156      n=32  t_st{0:16, 1:8, 2:6, 3:2}   count(t_st>=2) =  8   <-- CORRECT
Broadcast#157   n=32  (unchanged)                 count(t_st>=2) =  8
Map#158 (fold)  n=32  t_st{0:12, 1:10, 2:8, 3:2}  count(t_st>=2) = 10   <-- REWRITTEN
Map#159, Bc#160 n=32  (same as #158)
TakeLast#74.out n=20
```

regions = B x KV = 2 x 2 = 4, C = 2, so the correct finals count is 8. **At the
Select the loop's own logical level marks exactly those 8.** The scan's fold Map
then destroys it.

Mechanism, in `hwsim-df/operators/binary_map.rs`:

```rust
Some(0) => (ta.st, ta.t_st.max(tb.t_st)),
Some(1) => (tb.st, ta.t_st.max(tb.t_st)),
```

`st` comes from the designated operand but **`t_st` takes the MAX of both**. The
fold's other operand is the streamed KV data, which carries its own logical levels
from the `[B, KV]` nesting. After the max, `t_st >= 2` means "closed two levels of
EITHER kind", so it selects 10 instead of 8. `TakeLast` decides "last" from t_st
(`take_last.rs`: *"`st` cannot express this"*), so NO rank can recover the 8 --
measured rank 1 -> 20, rank 2 -> 10. And the merge `Accum` flushes on `st`
(`accum.rs`: `tin.st >= self.rank`), which carries no chunk structure at all
(`count(st>=3)` = 4 at BOTH C=2 and C=4). That is the complete explanation for
why no `accum_rank` ever worked.

The max is DELIBERATE, not a typo -- its comment argues the streamed operand's
levels must survive because `next` feeds both the loop-back and the finals tap.
But the struct field's own doc says *"the output's `st`/`t_st` come only from that
input"*, which contradicts the max. One of the two must be corrected.

### First measurement with the boundary restored

`HWSIM_DF_ST_FROM_INPUT_STRICT=1` (t_st from the designated operand only) plus
`HWSIM_TAKELAST_RANK=2`, C=2:

```
TakeLast#74 emitted 8   want 8   ok
TakeLast#75 emitted 8   want 8   ok
TakeLast#76 emitted 8   want 8   ok
=> finals invariant HOLDS          <-- FIRST TIME
zip: fast=8  slow=16  MISMATCH
```

The finals invariant holds for the first time in the whole investigation. The
residual is now the self-consistent one: the Accum still does not reduce (8 in,
8 out) and the x C expand gives 16, so it needs to emit regions = 4 and the
expand then lands exactly on 8. Sweeping `buf_rank` under strict+tl2.

CAVEAT ON SCOPE: `HWSIM_DF_ST_FROM_INPUT_STRICT` is the DFSIM operator only. The
fabric uses the BSV `BinaryMap`/`TakeLast`, so this proves the diagnosis but is
NOT a hardware fix until the BSV side matches. Check `elasticy/src` for the same
max before claiming anything about Bluesim.

### The BSV has the SAME max -- so this is a hardware bug, and dfsim models it faithfully

`elasticy/src/SCU/Operators/BinaryMap.bsv:76-78`:

```bsv
let explicit_choice = tokens_from_input_1 || skip_stop_token_check;
let t_st_max = (t_st1 > t_st2) ? t_st1 : t_st2;
let out_t_st = explicit_choice ? t_st_max : t_st1;
```

Identical to the dfsim operator, with the same comment. Two consequences:

1. The defect is in the FABRIC, not just the simulator, so fixing it requires a
   BSV change plus a fabric rebuild.
2. dfsim is a faithful model here, so a dfsim win should translate to Bluesim --
   unlike the earlier buffering theories, where dfsim drained and Bluesim did not.

### Plan (in order, do not skip the regression step)

1. dfsim: find `buf_rank` such that C=2 PASSES with the finals invariant HOLDING
   under `HWSIM_DF_ST_FROM_INPUT_STRICT=1 HWSIM_TAKELAST_RANK=2`.
2. dfsim: validate C=1, 2, 4, 8 at that setting (C=1 is the unchunked control and
   MUST stay clean -- the max's own justification is that the loop's level must
   survive, so strict could plausibly break unchunked teardown).
3. `cargo test --lib -- take_last flash_decode --test-threads=1` under strict.
   26/26 was green before this change.
4. Only then mirror to `BinaryMap.bsv`, rebuild the fabric
   (`make lightning TOPFILE=src/System/ModernHeteroSystem.bsv
   TOPMODULE=mkModernHeteroSystemTest`), and run the layer.

Note `HWSIM_TAKELAST_RANK=2` is the LEGACY hardcoded value -- i.e. the
`derived_rank = 1` special case for chunked scans becomes unnecessary once t_st is
correct, and should be reverted rather than kept. That derivation was tuned on the
L3 fixture, which has no KV-head axis (one logical level above the chunk axis
instead of two), which is exactly why L3 drains and the real graph does not.

## THE FIX: the Scan fold's `t_st` combine must ADD, not MAX

Three candidate policies for how a `BinaryMap` with `st_from_input` combines its
two operands' `t_st` (`HWSIM_DF_TST_MODE`), measured on the L4 region at C=2
(B=2, KV=2 => regions=4, correct finals = regions*C = 8):

| mode | finals t_st | TakeLast can emit | region level? | merge zip |
|---|---|---|---|---|
| `max` (legacy) | `{0:12,1:10,2:8,3:2}` | 20 or 10, never 8 | conflated | MISMATCH |
| `strict` (designated operand only) | `{2:8}` FLAT | 8 (correct) | **none left** | MISMATCH |
| **`gated`** | `{3:4, 7:2, 10:2}` | **8 (correct)** | **`>=4` gives 4** | **MATCH, drains** |

`gated` is `if state_t_st == 0 { 0 } else { state_t_st + operand_t_st }`: no level
closes unless the loop step itself is last, and when it is, the loop's level plus
every outer axis closing with it. That is literally what the legacy comment claims
to do -- *"keeps the streamed operand's own logical levels and adds the loop's on
top"* -- but `max` does not add.

Why the two extremes both fail, which is the whole story of this bug:
- `max` CONFLATES the loop's level with the streamed operand's data nesting into
  one number, so `t_st >= k` means "closed k levels of either kind" and `TakeLast`
  cannot isolate the per-chunk finals.
- `strict` DISCARDS the nesting, so the finals count is right but every final
  carries the same `t_st` and the merge reduce has no region boundary to break on.

Result at C=2, `HWSIM_DF_TST_MODE=gated`, TakeLast at its EXISTING default rank 1,
accum at its default:

```
Sub#80: fast=8  slow=8  MATCH  out_End=y  missing_End_channels=0  *** PASS ***
finals invariant HOLDS
```

First configuration where the finals count, the region boundary, and the merge zip
were simultaneously correct -- BUT SEE THE RETRACTION BELOW. It holds at exactly
one shape and does not generalise.

### RETRACTION: `gated` is NOT the fix either

Validated across C at tiles/chunk = 2 and it fails almost everywhere:

| C | TOKENS | tiles/chunk | zip | finals invariant |
|---|---|---|---|---|
| 1 | 64 | 4 | (no merge) | VIOLATED |
| 2 | 128 | 4 | MATCH, drains | HOLDS |
| 2 | 64 | 2 | slow=0, MISMATCH | HOLDS |
| 4 | 128 | 2 | 24 vs 48 MISMATCH | VIOLATED |
| 8 | 256 | 2 | 48 vs 192 MISMATCH | VIOLATED |

So the single PASS was at C=2 with FOUR tiles per chunk, and the same C=2 with two
tiles per chunk fails with the Accum never flushing at all. `gated` is
shape-sensitive, not general. I announced it as a breakthrough before validating
across shapes; that was premature.

### What is actually established, and what is not

ESTABLISHED (measured, replicated):
- `TakeLast` decides "last" from `t_st` (`take_last.rs`: *"`st` cannot express
  this"*).
- The merge `Accum` drains from `st` (`buffer.rs::accum_ingest`:
  `t.st >= drain_at`; `accum.rs`: `tin.st >= self.rank`), and the BSV PMU is
  likewise st-keyed (`PMUTypes.bsv:152 processStopToken(st, rank)`).
- The Scan fold's `t_st` combine is a MAX in both dfsim and BSV
  (`BinaryMap.bsv:76-78`), which conflates the loop's level with the streamed
  operand's data nesting.
- Consequence: on the finals stream `st` carries NO chunk structure
  (`count(st>=3)` = 4 at both C=2 and C=4) while `t_st` does. A reduction over the
  chunk axis is therefore inexpressible with an st-keyed `accum_rank`, which is
  why every `HWSIM_ACCUM_RANK` sweep in this project failed.

NOT ESTABLISHED:
- Any single policy (`max` / `strict` / `gated` / `sum`) that makes the finals
  invariant hold at every C.
- That fixing the t_st combine ALONE is sufficient; the st-vs-t_st drain key
  mismatch is a second, independent defect.

Both knobs now exist for combination testing:
`HWSIM_DF_TST_MODE={max,strict,gated,sum}` and
`HWSIM_DF_ACCUM_DRAIN_ON_TST=1` (drain on `t_st` when
`accum_reduces_t_st_level` is set, which is set on exactly the merge Accums).

BSV counterpart to change once validated: `elasticy/src/SCU/Operators/BinaryMap.bsv:76-78`
```bsv
let t_st_max = (t_st1 > t_st2) ? t_st1 : t_st2;
let out_t_st = explicit_choice ? t_st_max : t_st1;
```
becomes the gated add. Note BSV designates input 1 for a Scan fold, so `t_st1` is
the loop-carried state and `t_st2` the streamed operand -- confirm the mapping
against the dfsim (`Some(1) => (tb.st, comb(ta.t_st, tb.t_st))`, ta = in0 = state)
before editing, since getting the operands backwards silently reproduces `max`-like
behaviour.

### Policy grid: `strict` + TakeLast rank 1 is the first C-INDEPENDENT correct finals

16-arm grid over `HWSIM_DF_TST_MODE` x `HWSIM_TAKELAST_RANK` at C=2 and C=4,
tiles/chunk = 2:

| C | mode | tl | zip | finals invariant |
|---|---|---|---|---|
| 2 | max | 1 | 12/12 MATCH, drains | VIOLATED |
| 2 | max | 2 | 6/8 MISMATCH | VIOLATED |
| 2 | **strict** | **1** | **8/8 MATCH, drains** | **HOLDS** |
| 2 | strict | 2 | 0/0 EMPTY | (vacuous) |
| 4 | max | 1 | 24/48 MISMATCH | VIOLATED |
| 4 | max | 2 | 12/32 MISMATCH | VIOLATED |
| 4 | **strict** | **1** | 16/32 MISMATCH | **HOLDS** |
| 4 | strict | 2 | 0/0 EMPTY | (vacuous) |

`strict` + tl 1 is the ONLY setting where the finals count is right at more than
one C (8 at C=2, 16 at C=4, both exactly regions*C). It remains
tiles-per-chunk-dependent: at C=2 with FOUR tiles/chunk it emits 16 where 8 is
wanted, i.e. emitted = regions * C * (tiles_per_chunk / 2), so TakeLast keeps
tiles_per_chunk/2 tiles per chunk instead of exactly 1.

The residual zip mismatch at C=4 is ratio 2, and the Accum's reduction factor is
**exactly 2 in every single arm measured this session**, across every mode, every
TakeLast rank, every C and every tiles/chunk. That is not a rank being slightly
wrong -- the drain is not keyed to the chunk boundary at all. With the default
`accum_rank` 6, `drain_at` is 5 and `count(st>=5)` on the finals is 0, so
`accum_ingest`'s documented drain path should never fire; the reduction by 2 must
therefore come from some other emission path (chunk finalisation / storage limit),
which is where a further investigation should start.

TOOLING BUG FIXED: `l4_verdict.py` printed `*** PASS ***` when `fast == slow == 0`,
because `0 == 0` satisfies the match test. An empty run therefore read as a pass
(seen live: strict + tl 2). It now requires `t_f > 0` and prints `(EMPTY!)`.

### `ELASTICY_FLASH_DECODE_EXPW_MERGE=1` -- the SHIFT-FREE merge

In `out = sum_c exp(m_c - m*) O_c / sum_c exp(m_c - m*) l_c` the shift `m*`
CANCELS EXACTLY; it exists only for numerical range. `m* = max_c m_c` is the sole
reason the epilogue is reconvergent. `m* = 0` is algebraically identical and
removes the global max, the `RepeatStatic` re-expand and the reconvergent zip,
leaving `w_c = exp(m_c)` and two weighted Accums -- the SAME topology as
`SIMPLE_MERGE`, which already reaches 256/256 invocations on the full layer with
output reaching DRAM. SIMPLE_MERGE's only defect was dropping the weights; this
keeps them.

Numerical limitation, stated plainly: with `m* = 0`, `exp(m_c)` has less headroom
than with `m* = max`. This is EXACT ARITHMETIC WITH REDUCED DYNAMIC RANGE, not an
approximation. `m_c` is a residual from each chunk's already-stabilised online
softmax, not a raw logit, so the range is far better than `exp(raw score)` -- but
it is not unconditionally safe and must not be described as such.

## Where isolation stands: DRAINS at C=1,2,4,8 but does NOT reduce

`ELASTICY_FLASH_DECODE_EXPW_MERGE=1` (the shift-free merge) measured on L4 at
tiles/chunk = 2, using the topology-independent drain check
(`scripts/flash_decode_drivers/l4_drain.py` -- needed because the zip-based
verdict reports "NO RECONVERGENT MERGE ZIP FOUND" for a merge that deliberately
has no reconvergence):

| C | stuck channels | writer tiles | verdict |
|---|---|---|---|
| 1 | 0 | 5 | DRAINED |
| 2 | 0 | 6 | DRAINED |
| 4 | 0 | 12 | DRAINED |
| 8 | 0 | 24 | DRAINED |

**Drains at every C** -- the first time anything in this investigation got past
C=2. But `writer_tiles` must be `regions` = 4 INDEPENDENT OF C, and instead it
scales with C. So the merge runs to completion while emitting one result per
(region, chunk) rather than per region: it does not reduce over the chunk axis.
This is a draining graph with an unreduced output, NOT working flash decoding.

### RETRACTION: `HWSIM_DF_ACCUM_DRAIN_ON_TST=1` makes it worse

Keying the accumulator's drain on `t_st` (when `accum_reduces_t_st_level` is set)
was the obvious repair for the st-vs-t_st mismatch. Measured, it removes the
reduction entirely:

| C | writer tiles, st-keyed | writer tiles, t_st-keyed |
|---|---|---|
| 1 | 5 | 5 |
| 2 | 6 | 12 |
| 4 | 12 | 24 |
| 8 | 24 | 48 |

t_st-keyed output equals the TakeLast count exactly, i.e. every finals tile clears
the threshold so the Accum becomes a pass-through. The knob stays for the record
but it is NOT the fix.

### REVERTED: the `node.rank + 3` chunked-accum default

Made opt-in again (`HWSIM_DERIVED_CHUNKED_ACCUM_BUF_RANK`). Its justification was
a C=2 "pass" that violated the finals invariant by 2.5x and failed at C=4/C=8, and
the reduction factor is 2 regardless of this value. Shipping it as a default was
not supported by evidence.

### The one durable number

Across EVERY arm measured this session -- all four `t_st` policies, both TakeLast
ranks, `accum_rank` 2..6, `buf_rank` 1..5, C = 1/2/4/8, tiles/chunk 2 and 4, both
merge topologies -- **the accumulator's reduction factor is exactly 2**. It never
becomes C. Any further work should start by explaining that constant rather than
sweeping ranks again: it means the drain is triggered by something with extent 2
that is not the chunk axis, so the emission path is probably not
`accum_ingest`'s documented `t.st >= drain_at` branch at all (with the default
`accum_rank` 6, `drain_at` is 5 and `count(st>=5)` on the finals is 0, which
should mean NO drain, yet the Accum emits steadily). Suspect chunk finalisation /
`storage_limit = Some(10)` / the sub-piece wrap in `buffer.rs`.

## ISOLATION WORKS AT C = 1, 2, 4, 8

`ELASTICY_FLASH_DECODE_EXPW_MERGE=1`, everything else STOCK (no rank knobs; the
unjustified `node.rank+3` accum default was reverted, restoring the legacy
`accum_rank` 4):

| C | TOKENS | stuck channels | writer tiles | verdict |
|---|---|---|---|---|
| 1 | 64 | 0 | 5 | DRAINED (identical to the stock-merge control) |
| 2 | 64 | 0 | **4** | DRAINED |
| 4 | 128 | 0 | **4** | DRAINED |
| 8 | 256 | 0 | **4** | DRAINED |
| control: stock merge, C=1 | 64 | 0 | 5 | DRAINED |

Output volume is `regions` = 4 and INDEPENDENT OF C at C=2/4/8, which is the
correct semantics for a chunked merge (one result per region, not per
region-chunk). Zero stuck channels everywhere. C=1 matches the unchunked control
exactly, so the chunked path does not regress it.

Regression suite: `cargo test --lib -- take_last flash_decode --test-threads=1`
=> **26 passed, 0 failed**.

### RETRACTION: "TakeLast over-emits by 1.5x" was MY arithmetic error

The C=1 STOCK-MERGE control violates the same "finals invariant" (5 emitted vs 4
"wanted"), and the unchunked path is known-good in production. So
`want = regions * C` is the wrong expected count for this graph, and TakeLast was
not over-emitting. Every claim in this document about TakeLast emitting a wrong
NUMBER of finals is withdrawn.

What survives from that thread, because it was measured directly rather than
derived from the bad formula:
- `TakeLast` decides on `t_st`, the merge `Accum` drains on `st`.
- On the finals stream `st` carries no chunk structure (`count(st>=3)` = 4 at both
  C=2 and C=4) while `t_st` does.
- The Scan fold's `t_st` combine is a MAX in both dfsim and BSV.
These remain true and are worth fixing on their own terms, but they are NOT what
blocked flash decoding, and `l4_finals.py`'s expected count must be corrected
before that script is trusted again.

### What the actual fix is

Not a rank. The shift-free merge: in
`out = sum_c exp(m_c - m*) O_c / sum_c exp(m_c - m*) l_c` the shift `m*` cancels
exactly, so `m* = 0` is algebraically identical to `m* = max_c m_c` and removes
the global max, the `RepeatStatic` re-expand and the reconvergent zip entirely.
The remaining epilogue is a `UnaryMap` plus two weighted `Accum`s -- the same
topology as SIMPLE_MERGE, which already reached 256/256 invocations on the layer,
but with the weights kept so it is not wrong.

Numerical caveat, unchanged and not to be softened: `m* = 0` gives `exp(m_c)` less
headroom than `m* = max`. Exact arithmetic, reduced dynamic range. `m_c` is a
residual from each chunk's already-stabilised online softmax rather than a raw
logit, so the range is much better than `exp(raw score)`, but this is not
unconditionally safe for arbitrary inputs.

Next: the full decode layer, C=2, `expwL_c2` (fix) vs `stockL_c2` (control).

# ============================================================
# THE FULL DECODE LAYER COMPLETES AT C=2 ON BLUESIM
# ============================================================

Arm `expwL_c2`  (`HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1
ELASTICY_FLASH_DECODE_EXPW_MERGE=1`, everything else stock):

```
Test complete at cycle 73457   act=142   ERR=0   inv=256
Phase 'color_8_color_12_color_9_color_10_color_11'
```

Previous best on this graph: DEADLOCK DETECTED at cycle 13,932, inv=20.

Verified genuine, not a silent `$finish` (see
[[silent-finish-breaks-every-drain-measurement]] -- the fabric can assert with no
output and exit 0):

| check | result |
|---|---|
| `DEADLOCK` mentions | 0 |
| ERROR / FATAL / assert lines | 0 |
| off-chip write grants | **72** (real output leaving the fabric) |
| step-fire depth i=1..6 | 1536 / 1296 / 1200 / 960 / 960 / 816 -- BROAD |
| spin ratio i1/(i3+1) | 1.28 (guard trips at 3) -- not a spin |
| `commit_discard` | **1536 = 256 x 6** (3 Selects x 2 contexts) -- every invocation retired |
| configs activated | 142 of 142 |

The 1536 commit_discards are the decisive number: the run ended because all 256
invocations completed and retired, not because a cycle cap or an assert cut it
short.

## The change, in full

ONE knob: `ELASTICY_FLASH_DECODE_EXPW_MERGE=1` in
`step_tl/end_to_end/attention/flashattn.py`. No hwsim rank knobs, no BSV change,
no fabric rebuild, no placement flags beyond the pre-existing
`HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`.

It replaces the merge epilogue's reconvergent structure using the fact that the
softmax shift cancels exactly:

    out = sum_c exp(m_c - m*) O_c / sum_c exp(m_c - m*) l_c      for ANY m*

`m* = max_c m_c` (the textbook choice, for numerical range) forces a reduction
over the chunk axis, a `RepeatStatic` re-expand, and a zip against the
un-reduced per-chunk finals -- the [T1] reconvergence, and the thing that could
not be made to work at any rank. `m* = 0` is algebraically IDENTICAL and leaves a
`UnaryMap` plus two weighted `Accum`s.

Numerical caveat, unchanged: `m* = 0` gives `exp(m_c)` less headroom than
`m* = max`. Exact arithmetic, reduced dynamic range; `m_c` is a residual from each
chunk's already-stabilised online softmax, not a raw logit. Not unconditionally
safe for arbitrary inputs, and a proper fix would restore a shared shift WITHOUT
reintroducing the reconvergence (e.g. a streaming pairwise merge -- see the
earlier design note).

## Shipped as the default (chunk_factor > 1 only)

The shift-free merge is now default-on for `chunk_factor > 1`, per this tree's
stated convention (qkv_gen.py: *"A checkout must build something that RUNS, so the
working path is now the default"*). Justification: the stock max-shift merge
DEADLOCKS the C=2 layer at cycle 10,546 (act=131) where this completes at 73,457
(act=142, inv=256), same tree and seed, only the flag differing.

It CANNOT affect the unchunked path -- the branch is inside `chunk_factor > 1` and
C=1 builds no merge. Verified after the change:

| check | result |
|---|---|
| L4 C=2, no env vars | DRAINED, writer_tiles=4 |
| L4 C=4, no env vars | DRAINED, writer_tiles=4 |
| L4 C=1, no env vars | DRAINED, writer_tiles=5 (unchanged) |
| `cargo test --lib -- take_last flash_decode` | 26 passed, 0 failed |

Opt-outs preserved: `ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE=1` (textbook epilogue),
`ELASTICY_FLASH_DECODE_SIMPLE_MERGE=1`, `ELASTICY_FLASH_DECODE_MERGE_STAGE=0..5`.

## Still open

1. **Numerics are unverified and unverifiable on Bluesim.** `mkALU` returns
   `x + y` regardless of opcode, so the merge's `exp` is never evaluated. Needs
   the functional/numeric path (`flash_decoding_numeric_test`) to confirm.
2. **The exponent-headroom regression is real.** `m* = 0` has less range than
   `m* = max`. The principled fix is a streaming pairwise merge that keeps a
   shared shift without reintroducing the reconvergence -- design sketch is in
   this document. That would restore full numerical range AND stay C-independent.
3. **The token-machinery defects are unfixed** (they did not block flash decoding,
   but they are real and measured): `TakeLast` decides on `t_st` while `Accum`
   drains on `st`; the Scan fold's `t_st` combine is a MAX in both dfsim and
   `BinaryMap.bsv:76-78`, conflating the loop level with the streamed operand's
   data nesting. Knobs left in place, all opt-in and defaulting to stock
   behaviour: `HWSIM_DF_TST_MODE`, `HWSIM_DF_ACCUM_DRAIN_ON_TST`,
   `HWSIM_CHUNKED_ACCUM_BUF_RANK`, `HWSIM_DERIVED_CHUNKED_ACCUM_BUF_RANK`.
4. **C=8 on the layer is unmeasured** (drains in isolation only).
5. **`l4_finals.py` has a known-wrong expected count** and is marked as such
   in-file. Use `l4_drain.py`.
6. **`elasticy` submodule has `DEBUG_IC_STATS 0 -> 1`**, needed for the IC_STATS
   used in this analysis. Revert before any performance-sensitive fabric build.
