# WORKING CONFIGURATION (2026-08-27) -- both layers complete

## The config
    elasticy  b0ab1d1 + 2 uncommitted MetaDataGen fixes (ReconfigurableIOUnit.bsv)
    hwsim     ee0afdf (+ your uncommitted EliminateSingletonBroadcastPass wiring)
    step_tl   555b483  (#8 of 13)
    fabric    build/bin/mkModernHeteroSystemTest_b_sim  (built 11:14 from the above)

## Results
    naive  dynamic_combined_elasticy      Test complete at cycle  33,834   (ref 40,663)
    FA     dynamic_combined_elasticy_fa   Test complete at cycle 136,372   (ref 156,111)
  naive also completes at step_tl HEAD (all 13) with ELASTICY_NO_NORM_BUFFER=1 -> 34,690

## Recipe (compiler-only; no fabric rebuild needed)
    export PATH=/Users/nathansobotka/opt/anaconda3/envs/step_tl/bin:$PATH
    export HWSIM_PLACER_SEED=20260825 LC_ALL=C LANG=C
    git -C step_tl checkout 555b483
    python scripts/run_flow.py <prog> -c -p --out-dir <OD>
    # retag: MetaDataGen -> SelectGen, its 3 file ids -> 1/2/3.hex, ALL other ids -> -1
    #   (1.hex == 93.hex and 2.hex == 94.hex in VALUE -- verified -- just 128-bit format)
    cd elasticy && make lightning TOPFILE=<OD>/hwsim/graph/PackedConfigs.bsv \
                                  TOPMODULE=mkPackedConfigsSmoke
    # run from a private dir holding 1/2/3.hex + instructions.hex
    <abs path>/build/bin/mkModernHeteroSystemTest_b_sim > run.log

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
