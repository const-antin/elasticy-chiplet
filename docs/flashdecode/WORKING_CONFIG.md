# WORKING CONFIGURATION (2026-08-27) -- both layers complete

## The config
    elasticy  b0ab1d1 + 2 uncommitted MetaDataGen fixes (ReconfigurableIOUnit.bsv)
    hwsim     ee0afdf (+ your uncommitted EliminateSingletonBroadcastPass wiring)
    step_tl   555b483  (#8 of 13)
    fabric    build/bin/mkModernHeteroSystemTest_b_sim  (built 11:14 from the above)

## Results -- OUT OF THE BOX (no env vars, no retag)

    scripts/run_decode_layer.sh dynamic_combined_elasticy       Test complete at  34,731
    scripts/run_decode_layer.sh dynamic_combined_elasticy_fa    Test complete at 136,224

Real Tag_MetaDataGen reading the flow's own generated 32-bit sidecars. No
MetaDataGen->SelectGen retag, no ELASTICY_* or HWSIM_* knobs set.

### KNOWN ISSUE: cycle counts are not reproducible to better than ~13%

The same programs, same commits, same pinned HWSIM_PLACER_SEED, produced:

    naive  40,013 (17:08 run)  vs  34,731 (17:26 run)   -13%
    FA    156,324 (17:08 run)  vs 136,224 (17:50 run)   -13%

The only tree difference was step_tl ecbf257 -> f1a0462, which is provably inert
here (both configurations end with the norm buffer OFF -- old code with
ELASTICY_NO_NORM_BUFFER=1 takes the same branch as new code with nothing set).
So a ~13% swing remains unexplained, and it matches HANDOFF_NEXT.md's note that
"placement alone moved a config 13% once". Earlier in the same session two
nominally identical pnr invocations produced different PackedConfigs md5s
(cfg_fa8 0d78992f vs cfg_wide e710407e, same size).

DO NOT PUBLISH A CYCLE COUNT UNTIL THIS IS RESOLVED. 13% is larger than most
effects worth measuring. Suspect: HashMap iteration order in pnr (Rust's
RandomState is per-process, so HWSIM_PLACER_SEED does not constrain it).
First step: run pnr twice on identical inputs and diff the configs.

## What was wrong (both regressions are in step_tl)
  naive: #9-11 (6ea44b0/b507f93/e59ea0f) RMSNorm fast-path Bufferize. Reconvergence
         with nothing holding a row. Knob ELASTICY_NO_NORM_BUFFER=1 unblocks, but the
         buffer is LOAD-BEARING at hidden_dim>=512 (6ea44b0 measured DEADLOCK 5,994
         without it), so a real fix is still needed before scaling.
  FA:    #13 (bf59198) removed the inert mask chain, leaving Broadcast(qkt,2) with one
         live consumer. A Broadcast cannot retire a tile until every branch takes it.
         Candidate fix = EliminateSingletonBroadcastPass (removes 6 Broadcast nodes).

## Fabric bugs fixed today (uncommitted, in ReconfigurableIOUnit.bsv mkMetaDataGen)
  1. stream bound was hardcoded `nextIdx < 64`; now numLines = prodActive(tensor_shape).
     Decode layer needs 32 -- confirmed by dfsim_reader_hex_plan.json total_tiles=32
     and by 93.hex holding exactly idx 0..31. It was emitting 32 real + 32 zeros.
  2. stop-token level was 4/3; mkSelectGen uses 3/2. mkKvCacheRead latches idx_st and
     emits st+req_st+1, so the extra level tripped BinaryMap's st1!=st2.
  NOTE: not yet exercised by a green run -- every passing config retags to SelectGen.

## Validated, keep
  All 12 elasticy fabric commits: naive 40,369 -> 34,828 (-13.7%), and 1.02 vs 1.31
  read credits per delivered tile. All 29 hwsim commits (on naive).
  The a202dd1 all-old vintage does NOT reproduce FA (deadlock 139,866) -- the modern
  config is both working AND faster. Do not roll back.
