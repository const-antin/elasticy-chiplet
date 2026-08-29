#!/usr/bin/env bash
# Spill EW groups down to a CU TARGET so phase_concat can merge color_9
# (o_proj) into color_8 (attention+merge) -- making the crossing intra-phase,
# which is exactly why C=1 drains.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
OUT=$R/example/out/fa_c2_phasemerge
mkdir -p "$OUT"
while pgrep -f "run_flow.py|target/debug/pnr|bluetcl" >/dev/null; do sleep 15; done
for T in "$@"; do
  echo "================ HWSIM_SPILL_EW_TARGET=$T"
  cd "$R" || exit 1
  HWSIM_SPILL_EW_TARGET=$T HWSIM_ACCUM_RANK=3 HWSIM_ANNEAL_SECS=30 \
    HWSIM_PLACER_SEED=42 HWSIM_SPILL_EW_TO_MMU=1 ELASTICY_FLASH_DECODE_CHUNKS=2 \
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 HWSIM_TAKELAST_RANK=1 \
    $PY scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p --out-dir "$OUT" \
    > "$SP/pm${T}_cdxp.log" 2>&1
  RC=$?
  echo "  spill: $(grep -c 'Spill EW->MMU: retyped' "$SP/pm${T}_cdxp.log") line(s): $(grep -o 'retyped [0-9]* singleton' "$SP/pm${T}_cdxp.log" | head -1)"
  echo "  PHASES:"; grep -oE "Phase '[a-z0-9_]+' \(ctxs \{[^}]*\}\): [0-9]+ native[^;]*; native per type: \{[^}]*\}" "$SP/pm${T}_cdxp.log" | sed 's/^/    /'
  if [ $RC -ne 0 ]; then echo "  PNR FAILED ($RC) - skipping replay"; continue; fi
  "$SP/replay_outdir.sh" "$OUT" "pm$T" 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
  echo "  step fires: $(grep -o 'step i=[0-9]* fired' "$SP/r_pm${T}_bsim.log" | sort | uniq -c | sort -rn | head -3 | tr '\n' ' ')"
done
