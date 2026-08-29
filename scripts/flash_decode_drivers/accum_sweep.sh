#!/usr/bin/env bash
# Sweep HWSIM_ACCUM_RANK on the C=2 layer. accum_rank is applied in the
# DOWNTILER (-p stage) and the .pb does not change, so -p + replay suffices.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
OUT=$R/example/out/fa_c2_splice
# Symbolica: ONE unlicensed instance per MACHINE. A concurrent flow aborts PnR,
# run_flow continues, and the replay silently reuses the PREVIOUS PackedConfigs.
if pgrep -f "run_flow.py|target/debug/pnr" >/dev/null; then
  echo "FATAL: another flow holds the Symbolica lock"; exit 1
fi
for AR in "$@"; do
  echo "================ HWSIM_ACCUM_RANK=$AR"
  cd "$R" || exit 1
  HWSIM_ACCUM_RANK=$AR HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 \
    HWSIM_SPILL_EW_TO_MMU=1 ELASTICY_FLASH_DECODE_CHUNKS=2 \
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 HWSIM_TAKELAST_RANK=1 \
    $PY scripts/run_flow.py dynamic_combined_elasticy_fa -p --out-dir "$OUT" \
    > "$SP/ar${AR}_pnr.log" 2>&1
  PNR_RC=$?
  if [ $PNR_RC -ne 0 ]; then
    echo "  PNR FAILED (exit $PNR_RC) - SKIPPING, result would be stale"
    continue
  fi
  echo "  emitted accum_rank: $(grep -o 'accum_rank: tagged Valid *[0-9]*' "$OUT/hwsim/graph/PackedConfigs.bsv" | sort | uniq -c | tr '\n' ' ')"
  "$SP/replay_outdir.sh" "$OUT" "ar$AR" 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
  echo "  step fires: $(grep -o 'step i=[0-9]* fired' "$SP/r_ar${AR}_bsim.log" | sort | uniq -c | sort -rn | head -3 | tr '\n' ' ')"
done
