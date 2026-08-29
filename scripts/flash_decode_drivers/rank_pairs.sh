#!/usr/bin/env bash
# Sweep (HWSIM_ACCUM_RANK, HWSIM_REPEAT_RANK) pairs on the C=2 layer.
# Theory: chunking shifts the whole t_st level accounting by one, so the
# accum FLUSH level and the repeat REPLAY level must move together or the
# re-expansion desynchronises from the finals stream.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
OUT=$R/example/out/fa_c2_splice
# wait for any in-flight flow to release the Symbolica lock
while pgrep -f "run_flow.py|target/debug/pnr|bluetcl" >/dev/null; do sleep 15; done
for PAIR in "$@"; do
  AR=${PAIR%%:*}; RR=${PAIR##*:}
  TAG="a${AR}r${RR}"
  echo "================ accum_rank=$AR repeat_rank=$RR"
  cd "$R" || exit 1
  HWSIM_ACCUM_RANK=$AR HWSIM_REPEAT_RANK=$RR HWSIM_ANNEAL_SECS=30 \
    HWSIM_PLACER_SEED=42 HWSIM_SPILL_EW_TO_MMU=1 ELASTICY_FLASH_DECODE_CHUNKS=2 \
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 HWSIM_TAKELAST_RANK=1 \
    $PY scripts/run_flow.py dynamic_combined_elasticy_fa -p --out-dir "$OUT" \
    > "$SP/${TAG}_pnr.log" 2>&1
  RC=$?
  if [ $RC -ne 0 ]; then echo "  PNR FAILED ($RC) - skipping, result would be stale"; continue; fi
  echo "  accum_rank: $(grep -o 'accum_rank: tagged Valid *[0-9]*' "$OUT/hwsim/graph/PackedConfigs.bsv" | sort | uniq -c | tr '\n' ' ')"
  echo "  repeat rank: $(grep -o 'RepeatConfig { count: *[0-9]*, rank: *[0-9]*' "$OUT/hwsim/graph/PackedConfigs.bsv" | sort | uniq -c | tr '\n' ' ')"
  "$SP/replay_outdir.sh" "$OUT" "$TAG" 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
  echo "  step fires: $(grep -o 'step i=[0-9]* fired' "$SP/r_${TAG}_bsim.log" | sort | uniq -c | sort -rn | head -3 | tr '\n' ' ')"
done
