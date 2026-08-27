# Issue #2 — Second deadlock investigation (cycle 3,648,664)

**Status: ROOT CAUSE FOUND AND FIXED (Aug 4). System confirmation run in progress.**
**Still unpushed pending that run (user request).**

## ROOT CAUSE (Aug 4) — page identity compared by VP number alone

Pages read from LOCAL memory self-chain: `phase8_issue_load_req` follows `mem_np` itself
and issues the successor page on its own. Pages read from a NEIGHBOR do not: the responder
streams the frames of one set from a single request and hands back the `NEXT_SET` target,
and the ONLY code that ever requests that successor is the baton branch in `do_ack`
(`phase5_noc_receive_load` merely delivers tiles; `phase8` is gated solely on
`rg_next_pending_load`).

That baton branch tested `nloc.vp != e.loc.vp` — the VP NUMBER only. VP spaces are
per-PMU and numbers are recycled constantly, so when a remote page's successor happened
to reuse the same number, the branch was skipped, `rg_next_pending_load` was never armed,
and the read stopped permanently with nothing in flight.

Matches every observed fact at the death: last tile `vp=24 idx=7 owner=(2,4)` (last frame
of a REMOTE page — the case with no self-chain); no `ACK_BATON` (that print sits behind
the failing guard); `st=0` (next was Valid, no terminator restamp); `pend_load=0`, empty
load buffer, no off-chip credit demand; and NO `STALL_PROBE` in the final ~8,900 cycles
(that rule requires a valid pending load). It needed the reader to free a VP and the
writer to reallocate that number as the chain's immediate successor — LIFO freelist plus
lockstep made it inevitable but rare, hence 3.6M cycles.

### Fix
`vpLocSamePage(a,b)` in `PMUTypes.bsv` compares owner AND number; the baton arms on page
identity. A naive version of this regressed: for LOCAL pages the self-chain has already
issued the successor, so the baton re-requested a page whose read was in flight
(neighbor test froze at 14800/16384). Final condition also suppresses re-arming the page
`phase8` last issued (`rg_last_issued_page`). Both halves verified load-bearing by A/B runs.

### Evidence method (for next time)
Trace-level `ISSUE`/`ARM_BATON` prints in a 60-second unit test settled in minutes what
three 24-hour system runs could not. Remote chains show exactly one `ARM_BATON` + one
`ISSUE` per page; local chains show `ISSUE` per frame and self-jump at the last frame.

---

Date saved: Aug 3, 2026 ~9:00 AM, before user's computer restart.

## Context

- The two earlier Issue #2 fixes (off-chip read chain re-arm via `pw_ofc_chain_next_frame`,
  and `prefetch_next_set` freelist guard) **work**: original wedge at ~137k cycles, this run
  reached 3.65M (26x further). Off-chip LOAD RSP bursts chain fine to the very end.
- Run: tiny_linear_two (elasticy/debug/PackedConfigsTinyLinearTwo.bsv), full debug logging.
  Watchdog (5000 idle cycles) fired at cycle 3,648,664. Original 2.1GB log was
  /tmp/tl2_sysbuild2.log (lost on restart). Saved extracts in this folder:
  - `tl2_death.log.gz` — last 286MB of log (cycle ~3.49M to death), gzipped to 14MB.
  - `tl2_final_window.log` — cycle >= 3,638,000 only (3.5MB).
  - `scratch_pmu_events_full_run.log` — ALL EVICT/ACK_BATON/EMITTING/TOKEN_IN/STALL_PROBE
    events of the scratch PMU[0,1] over the entire run (from cycle 43k).
  - `snapshots_tail.log` — last PMU_SNAP/OC_CREDIT/DEADLOCK lines.
- Both sims are dead; nothing is running. The quiet run was killed (same ~68 cycles/s as
  the logged run — logging was NOT the slowdown; bluesim just runs ~70Hz on this design).

## Unit mapping (internal PMU[x,y] -> grid (gx,gy) -> role)

- PMU[0,0]=(2,1)=s0 opA buffer, PMU[1,0]=(4,1)=s1 opB buffer,
  **PMU[0,1]=(1,2)=s2 SCRATCH (Bufferize rank=2, storage_limit=5, token self-loop)**,
  PMU[1,1]=(3,2)=s3 output buffer (rank=4; vpfl_empty=1 at death; received exactly 8192
  tiles from CU, never emitted — probably waiting for more input, NOT the wedge origin),
  PMU[0,3]=(1,4)=s6.
- CU at (2,2) = COMPUTE_DIRECT `AccumBigTile{rank:3, partial_input/output: port 0 (scratch),
  input_idx 1 (MMU results), output_idx 2 (-> s3)}`. RMW loop: writes partial chunks to
  scratch, reads previous chunk back as echoes.

## Death anatomy (all verified from log)

- Chunk structure: scratch rank=2 chunks of exactly 1024 tiles (32 rows x 32 tiles;
  st=1 every ~32 stores; st=2 closes chunk -> `EMITTING` -> head token -> reader
  baton-walks the chunk's VP linked list, dealloc=1 as it reads).
- Totals at death: 35,080 stored = 34x1024 closed chunks + 264 tiles (8 rows) of open
  chunk 35. Echoes 34,056 = 33x1024 fully-read chunks + **264 tiles of chunk 34** —
  reader was mid-chunk-34, in lockstep with CU writing chunk 35.
- **Reader wedged FIRST**: finished vp=24 idx=7 (DATA_OUT at cycle 3,639,798), then no
  ACK_BATON handoff ever fired — vp=24's frame-7 next-pointer read as end-of-chain even
  though ~760 more tiles of closed chunk 34 were stored and waiting. `e.next` was Invalid.
- Reader then parked waiting for a NEW head token (only emitted at chunk close). CU starved
  of echoes, stalled ~2k cycles later (stopped consuming MMU at 3,642,102 — 14 flits stuck;
  RS_DBG RepeatStatic frozen at count=18/32, out_pending=1). Total freeze; watchdog fired.
- Scratch final STATE_PROBE: lbuf_ne=0 pend_ack=0 ackdl_ne=0 vpfree_ne=0 vpfl_empty=0
  pf_valid=0 nf_valid=1 evicting=0 pend_load=0 — internally "healthy", just chain-ended.
- Last batons: ...23 -> 20 -> 22 -> 25 -> 28 -> 24 (all pend_valid=0). Then nothing.
- Last EMITTING (chunk 34 head, vp=17-ish) at 3,617,542. Stores of chunk 35 continued to
  3,641,929 (8 st=1 rows), all emit_now=0 (correct: below rank=2).

## Hypotheses

1. ~~Eviction race clobbers next-pointer~~ — **FALSIFIED**: `scratch_pmu_events_full_run.log`
   shows ZERO `EVICT_START` for PMU[0,1] over the whole run. With storage_limit=5, overflow
   goes off-chip via DIRECT off-chip allocation in the store path (phase7_store else-branch,
   `loc_map.kind==LOC_OFFCHIP`, BSV_PMU.bsv ~line 948), not via the eviction copier.
2. **CURRENT LEAD — next-pointer patch race in the direct off-chip store path**:
   When a new VP's first tile (idx==0) is stored, the store rule patches the PREVIOUS VP's
   last frame with NEXT_SET + np pointer (BSV_PMU.bsv lines 922-945 onchip / 956-982 offchip).
   The patch resolves the previous VP's location via `w_lw_vp_map` at patch time and writes
   either mem_nk/mem_np (on-chip) or oc_nk_bram/oc_np_bram (off-chip). Candidate races:
   a. Previous VP's mapping changes between the patch and the read (e.g. dealloc + set reuse
      by a concurrent store: mem_np is indexed by PHYSICAL SET (`mem_np.upd(pack(set),...)`),
      so a set reused by a new tenant OVERWRITES np for any stale reader/patch ordering).
   b. `rg_pending_nk_none_on/oc[1]` (deferred "clear nk to NONE" for the newly written frame)
      might land AFTER the successor's NEXT_SET patch to the same address, wiping it.
      Check the rule that drains rg_pending_nk_none_* and its ordering vs phase7_store of the
      NEXT tile. vp=24's frame 7 would have gotten NEXT_SET patched when its successor's
      idx=0 store happened; if the NONE-clear for some other write to that address (set reuse
      after dealloc!) came later, chain breaks. NOTE reads dealloc sets immediately
      (TOKEN_IN dealloc=1 -> fifo_pending_ack_dealloc -> freelist) and chunk-35 stores reuse
      them concurrently — set reuse traffic is heavy at death time.
3. Also unexplained: why vp numbering reached 206/212 etc. (VP ids recycled via vp_freelist);
   the baton "to vp=24" was itself fine (reader DID read vp=24 frames 0-7 on-chip).

## Next steps

1. Trace in the death log what happened to vp=24's storage: find its idx=0 store time for
   chunk 34, its successor VP's idx=0 store, and any dealloc/set-reuse of the involved
   physical set between the NEXT_SET patch and the read at 3,639,798. Key greps:
   `rg "vp=24 " tl2_final_window.log` and correlate SET ids via STORE/DATA_OUT prints.
   (May need to decompress tl2_death.log.gz for the chunk-34 store window ~3.61-3.64M.)
2. Read the drain rule for `rg_pending_nk_none_on/oc` and the ack/dealloc -> freelist ->
   set-reuse path; check orderings that can lose a NEXT_SET/np patch (hypothesis 2a/2b).
3. Build a targeted unit test: extend elasticy/test/PMUScratchEchoTest.bsv to mimic the
   AccumBigTile RMW pattern: rank=2 chunks of 1024, storage_limit=5, reader deallocs while
   writer concurrently stores the next chunk (lockstep echo), run several chunk generations
   to trigger set/VP reuse races. Should reproduce in seconds vs 14h system sim.
4. Fix, rerun unit test + PMU regression, then rerun tiny_linear_two system sim (expect
   ~15h at 70 cyc/s — budget accordingly; maybe reproduce first in the unit test only).
5. User explicitly said: find root cause first, DO NOT push yet.

## Misc

- The watchdog egress-change detection fix in ModernHeteroSystem.bsv is validated by this run.
- OC_CREDIT at death: rd_grants=241,540 rd_stalls=45,151 wr_grants=2,040,784 wr_stalls=1,053,386
  (bulk of write traffic is s0/s1 operand buffers spilling, not the scratch).
- RS_DBG "stage=1 count=18 num_repeats=32" is believed to be inside the CU (2,2) meta chain
  (repeat of operand stream), a symptom of echo starvation, not a cause.
- terminal 1 shows user ran `make lightning ... > recompile.txt` themselves at some point;
  system binary state after restart should be checked before any rerun.
