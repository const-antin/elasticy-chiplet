#!/usr/bin/env bash
# sweep_par.sh with the two integrity holes closed. Same interface:
#   sweep_par2.sh "<label>:<env>" ...
#
# HOLE 1 -- PHANTOM ARMS. sweep_par.sh gates on `grep -qE "^Phase '"` in the
# arm's OWN cdxp log. But run_flow prints the phase plan BEFORE the stage that
# writes PackedConfigs.bsv, so a PnR that fails AFTER planning leaves the
# PREVIOUS arm's PackedConfigs.bsv in $OUT -- which this driver then copies,
# encodes and replays under the new arm's name. Measured 2026-08-31: R8T0
# stashed a PackedConfigs.bsv byte-identical to R13's and would have been
# reported as an independent data point. Fixed by requiring (a) run_flow exit
# 0 and (b) PackedConfigs.bsv strictly newer than a touchstone dropped before
# the compile.
#
# HOLE 2 -- NO BUILD PROVENANCE. The fabric .so is NOT rebuilt by this script
# (`make lightning TOPMODULE=mkPackedConfigsSmoke` only re-encodes
# instructions.hex), so a stale fabric silently invalidates every arm. Measured
# 2026-08-31: the whole MASK_HANDOFF_2 scoreboard ran on a fabric 17h older
# than the BinaryMap.bsv fix those arms existed to test. Now stamped per run.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
PY="${FD_PY:-$HOME/opt/anaconda3/envs/step_tl/bin/python}"
SIM=$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim
SP=$R/example/out/fa_runs_logs
STAGE=/tmp/sweep_par; mkdir -p "$STAGE" "$SP"

export HWSIM_PLACER_SEED="${HWSIM_PLACER_SEED:-42}"
export HWSIM_ANNEAL_SECS="${HWSIM_ANNEAL_SECS:-30}"

# Staleness guard: any BSV newer than the fabric binary invalidates every result.
STALE=$(find "$R/elasticy/src" -name '*.bsv' -newer "$SIM.so" 2>/dev/null | head -3)
if [ -n "$STALE" ]; then
  echo "FATAL: fabric binary is STALE. Newer sources:"; printf '  %s\n' $STALE
  echo "  rebuild: cd elasticy && make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest"
  exit 1
fi
echo "fabric $(md5 -q "$SIM.so" | cut -c1-12) ($(stat -f '%Sm' -t '%m-%d %H:%M' "$SIM.so"))  seed=$HWSIM_PLACER_SEED anneal=${HWSIM_ANNEAL_SECS}s"

if pgrep -f "[r]un_flow.py" >/dev/null; then
  echo "FATAL: a run_flow.py is already active (Symbolica single-instance)"; exit 1
fi

LABELS=()
echo "===== phase 1: compile + encode, SERIAL ====="
for spec in "$@"; do
  lbl="${spec%%:*}"; env_str="${spec#*:}"
  PROG=dynamic_combined_elasticy_fa
  case " $env_str " in *" SP_PROG="*)
    PROG=$(printf '%s\n' $env_str | sed -n 's/^SP_PROG=//p')
    env_str=$(printf '%s\n' $env_str | grep -v '^SP_PROG=' | tr '\n' ' ') ;;
  esac
  OUT=$R/example/out/$PROG
  PC=$OUT/hwsim/graph/PackedConfigs.bsv
  D="$STAGE/$lbl"; rm -rf "$D"; mkdir -p "$D"
  echo "[$lbl] compile prog=$PROG ($env_str)"
  TOUCH=$STAGE/.touch_$lbl; : > "$TOUCH"; sleep 1
  # FD_FLOW_FLAGS lets an arm drop a stage. Needed for the FlatmapCounter
  # index: dfsim has no operator for it ("DF sim attach failed: unsupported
  # operator"), so `-d` fails and run_flow exits 1 even though PnR succeeded.
  # dfsim is a dataflow oracle, not required for a Bluesim replay.
  ( cd "$R" && env $env_str $PY scripts/run_flow.py "$PROG" ${FD_FLOW_FLAGS:--c -d -x -p} > "$SP/sp_${lbl}_cdxp.log" 2>&1 )
  RC=$?
  if [ $RC -ne 0 ]; then
    echo "[$lbl] SKIP: run_flow exit=$RC"
    grep -aiE "cannot supply|cannot be placed|Some stages failed" "$SP/sp_${lbl}_cdxp.log" | tail -2 | sed 's/^/    /'
    continue
  fi
  if [ ! "$PC" -nt "$TOUCH" ]; then
    echo "[$lbl] SKIP: PackedConfigs.bsv not regenerated (would have replayed the PREVIOUS arm's program)"
    grep -aiE "cannot supply|cannot be placed|Some stages failed" "$SP/sp_${lbl}_cdxp.log" | tail -2 | sed 's/^/    /'
    continue
  fi
  cp "$PC" "$SP/sp_${lbl}_PackedConfigs.bsv"
  cp "$OUT/hwsim/graph/bluesim_channel_map.json" "$SP/sp_${lbl}_channel_map.json" 2>/dev/null || true
  cp "$OUT/hwsim/graph_packing.txt" "$SP/sp_${lbl}_graph_packing.txt" 2>/dev/null || true
  cp "$OUT"/step/*.hex "$R"/elasticy/ 2>/dev/null || true
  ( cd "$R/elasticy" && LC_ALL=C LANG=C make lightning TOPFILE="$PC" \
      TOPMODULE=mkPackedConfigsSmoke > "$SP/sp_${lbl}_enc.log" 2>&1 )
  [ -f "$R/elasticy/instructions.hex" ] || { echo "[$lbl] SKIP: no instructions.hex"; continue; }
  cp "$OUT"/step/*.hex "$D"/ 2>/dev/null || true
  for f in "$R"/elasticy/*.hex; do b=$(basename "$f"); [ -e "$D/$b" ] || cp "$f" "$D/$b"; done
  cp "$R/elasticy/instructions.hex" "$D"/
  cp "$R"/elasticy/dpi/stackfix.dylib "$D"/ 2>/dev/null || true
  echo "[$lbl] staged, instructions md5 $(md5 -q "$D/instructions.hex" | cut -c1-8)"
  LABELS+=("$lbl")
done

# Cross-arm dedupe: two arms with the same program are one data point, not two.
echo "===== program identity check ====="
for lbl in "${LABELS[@]}"; do printf '%s %s\n' "$(md5 -q "$STAGE/$lbl/instructions.hex")" "$lbl"; done \
  | sort | awk '{if($1==p){print "  DUPLICATE: "l" and "$2" share a program"} p=$1; l=$2}'

echo "===== phase 2: Bluesim replays, PARALLEL (${#LABELS[@]} arms) ====="
for lbl in "${LABELS[@]}"; do
  ( cd "$STAGE/$lbl" && DYLD_INSERT_LIBRARIES=./stackfix.dylib LD_LIBRARY_PATH=. \
      "$SIM" > "$SP/sp_${lbl}_bsim.log" 2>&1 ) &
done
wait

echo "===== verdicts ====="
bash "$R/scripts/flash_decode_drivers/arm_summary.sh" "${LABELS[@]}"
echo SWEEP_PAR_DONE
