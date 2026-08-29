#!/usr/bin/env bash
# Test the ForwardBuffered-reservation capacity hole: raise every Bufferize's
# storage_limit so the merge Div's boundary buffer can hold the crossing
# volume. accum_rank=3 (measured optimum) held fixed.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
OUT=$R/example/out/fa_c2_splice
while pgrep -f "run_flow.py|target/debug/pnr|bluetcl" >/dev/null; do sleep 15; done
for SL in "$@"; do
  TAG="sl${SL}"
  echo "================ HWSIM_MIN_STORAGE_LIMIT=$SL (accum_rank=3)"
  cd "$R" || exit 1
  HWSIM_MIN_STORAGE_LIMIT=$SL HWSIM_ACCUM_RANK=3 HWSIM_ANNEAL_SECS=30 \
    HWSIM_PLACER_SEED=42 HWSIM_SPILL_EW_TO_MMU=1 ELASTICY_FLASH_DECODE_CHUNKS=2 \
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 HWSIM_TAKELAST_RANK=1 \
    $PY scripts/run_flow.py dynamic_combined_elasticy_fa -p --out-dir "$OUT" \
    > "$SP/${TAG}_pnr.log" 2>&1
  RC=$?
  if [ $RC -ne 0 ]; then echo "  PNR FAILED ($RC) - skipping"; continue; fi
  echo "  storage limits: $(grep -o 'storage_limit: *[0-9]*' "$OUT/hwsim/graph/PackedConfigs.bsv" | sort -k2 -n | uniq -c | tr '\n' ' ')"
  "$SP/replay_outdir.sh" "$OUT" "$TAG" 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
  echo "  step fires: $(grep -o 'step i=[0-9]* fired' "$SP/r_${TAG}_bsim.log" | sort | uniq -c | sort -rn | head -3 | tr '\n' ' ')"
done
