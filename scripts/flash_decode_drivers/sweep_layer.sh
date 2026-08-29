#!/usr/bin/env bash
# Run several layer arms sequentially and print one compact comparison table.
# Cheap while the layer is BROKEN (a deadlocking run is ~5 min); a draining run
# is ~30 min, so expect the table to take much longer once an arm succeeds.
#
#   sweep_layer.sh <C> <label>:<extra env>...   e.g.
#   sweep_layer.sh 2 ar4: nosplice:HWSIM_NO_UPSTREAM_BARRIER_SPLICE=
set -u
ROOT=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
C=$1; shift
BASE="HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1 \
HWSIM_META_REFOLD=1 HWSIM_SPILL_EW_TARGET=13 HWSIM_SPILL_EW_TO_MMU=1 \
HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0"
declare -a RESULTS
for spec in "$@"; do
  label="${spec%%:*}"; extra="${spec#*:}"
  echo "=================== arm: $label   extra: ${extra:-<none>} ==================="
  while pgrep -f "[m]kModernHeteroSystemTest" >/dev/null; do sleep 5; done
  env $BASE $extra "$ROOT/scripts/flash_decode_drivers/layer_v2.sh" "$C" "$label" 2>&1 | tail -8
  L=$ROOT/example/out/fa_runs_logs/l2_${label}_bsim.log
  if [ -f "$L" ]; then
    end=$(grep -oE "DEADLOCK DETECTED at cycle [0-9]+|Test complete at cycle [0-9]+" "$L" | tail -1)
    n=$(grep -c 'Next config' "$L"); e=$(grep -c "ERROR" "$L")
    inv=$(grep -oE 'step i=1 fired' "$L" | wc -l | tr -d ' ')
    # A fabric $error (e.g. "BinaryMap received inputs with different stop
    # tokens") kills the sim with NO deadlock and NO completion marker. Reporting
    # only the two markers makes such a run look like a clean one -- it is not.
    if [ -z "$end" ]; then
      if [ "$e" -gt 0 ]; then
        end="FATAL ERROR (no terminator): $(grep -m1 'ERROR' "$L" | cut -c1-70)"
      else
        end="NO TERMINATOR (truncated/killed?)"
      fi
    fi
    RESULTS+=("$label|$end|activated=$n|ERRORs=$e|i=1 fires=$inv")
  else
    RESULTS+=("$label|NO LOG|-|-|-")
  fi
done
echo; echo "================= SWEEP SUMMARY (C=$C) ================="
printf '%s\n' "${RESULTS[@]}" | column -t -s'|'
