#!/usr/bin/env bash
# Pipelined arm sweep: serialize what must be serial, parallelize the rest.
#
# WHAT SERIALIZES (and why -- do not try to parallelize these):
#   * run_flow / PnR -- unlicensed Symbolica permits ONE instance per machine;
#     a second one aborts with SIGABRT and run_flow continues past it, leaving a
#     STALE PackedConfigs.bsv that the replay happily uses.
#   * `make lightning ... mkPackedConfigsSmoke` -- writes the single shared
#     elasticy/instructions.hex.
#
# WHAT PARALLELIZES: the Bluesim replay. It only needs a directory containing
# instructions.hex plus every *.hex sidecar the config reads. Staging a PRIVATE
# directory per arm is what makes that safe -- layer_v2.sh instead runs from the
# shared elasticy/, so concurrent arms clobber each other's instructions.hex and
# silently produce results for the wrong program (this cost a whole queue).
# Staging mirrors run_decode_layer.sh, which already does it correctly.
#
# WHY EVERY ARM MUST GO THROUGH THIS DRIVER: a Bluesim run holds OPEN FILE
# HANDLES on its sidecar hex for the whole run -- verified with lsof on a live
# run (an open fd on elasticy/90.hex at cycle 155k). So a run started from the
# shared elasticy/ directory PINS that directory: no other arm can encode while
# it lives, and arms cannot be overlapped at all. Run every arm from a private
# stage dir and they all overlap freely.
#
#   sweep_par.sh "<label>:<env>" ...
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
PY="${FD_PY:-$HOME/opt/anaconda3/envs/step_tl/bin/python}"
OUT=$R/example/out/dynamic_combined_elasticy_fa
SIM=$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim
SP=$R/example/out/fa_runs_logs
STAGE=/tmp/sweep_par; mkdir -p "$STAGE"
mkdir -p "$SP"

if pgrep -f "[r]un_flow.py" >/dev/null; then
  echo "FATAL: a run_flow.py is already active (Symbolica single-instance)"; exit 1
fi

LABELS=()
echo "===== phase 1: compile + encode, SERIAL ====="
for spec in "$@"; do
  lbl="${spec%%:*}"; env_str="${spec#*:}"
  D="$STAGE/$lbl"; rm -rf "$D"; mkdir -p "$D"
  echo "[$lbl] compile ($env_str)"
  ( cd "$R" && env $env_str $PY scripts/run_flow.py dynamic_combined_elasticy_fa \
      -c -d -x -p > "$SP/sp_${lbl}_cdxp.log" 2>&1 )
  PC=$OUT/hwsim/graph/PackedConfigs.bsv
  [ -f "$PC" ] || { echo "[$lbl] FATAL: no PackedConfigs.bsv"; continue; }
  grep -qE "^Phase '" "$SP/sp_${lbl}_cdxp.log" || { echo "[$lbl] FATAL: no phase plan (PnR incomplete)"; continue; }
  cp "$PC" "$SP/sp_${lbl}_PackedConfigs.bsv"   # sids are reassigned per PnR run
  # sidecars into elasticy/ so the encoder sees them, then encode
  cp "$OUT"/step/*.hex "$R"/elasticy/ 2>/dev/null || true
  # TOPFILE must be the GENERATED config ($OUT/hwsim/graph/PackedConfigs.bsv),
  # not src/System/PackedConfigs.bsv. layer_v2.sh uses $PACKED for this reason.
  # Encoding the wrong file yields a valid-looking instructions.hex for the WRONG
  # program, and the build dir is keyed on the TOPFILE path so it would not even
  # collide -- it would just silently be wrong.
  ( cd "$R/elasticy" && LC_ALL=C LANG=C make lightning TOPFILE="$PC" \
      TOPMODULE=mkPackedConfigsSmoke > "$SP/sp_${lbl}_enc.log" 2>&1 )
  [ -f "$R/elasticy/instructions.hex" ] || { echo "[$lbl] FATAL: no instructions.hex"; continue; }
  # PRIVATE stage dir: generated sidecars first, tracked ones never overwriting
  cp "$OUT"/step/*.hex "$D"/ 2>/dev/null || true
  for f in "$R"/elasticy/*.hex; do b=$(basename "$f"); [ -e "$D/$b" ] || cp "$f" "$D/$b"; done
  cp "$R/elasticy/instructions.hex" "$D"/
  cp "$R"/elasticy/dpi/stackfix.dylib "$D"/ 2>/dev/null || true
  echo "[$lbl] staged $(ls "$D"/*.hex | wc -l | tr -d ' ') hex, instructions md5 $(md5 -q "$D/instructions.hex" | cut -c1-8)"
  LABELS+=("$lbl")
done

echo "===== phase 2: Bluesim replays, PARALLEL (${#LABELS[@]} arms) ====="
for lbl in "${LABELS[@]}"; do
  ( cd "$STAGE/$lbl" && DYLD_INSERT_LIBRARIES=./stackfix.dylib LD_LIBRARY_PATH=. \
      "$SIM" > "$SP/sp_${lbl}_bsim.log" 2>&1 ) &
done
wait

echo "===== verdicts ====="
for lbl in "${LABELS[@]}"; do
  L=$SP/sp_${lbl}_bsim.log
  end=$(grep -aoE 'Test complete at cycle [0-9]+|DEADLOCK DETECTED at cycle [0-9]+' "$L" | tail -1)
  printf '  %-16s %-46s ERR=%s\n' "$lbl" "${end:-NO TERMINATOR}" "$(grep -acE '\bERROR\b' "$L")"
done
echo SWEEP_PAR_DONE
