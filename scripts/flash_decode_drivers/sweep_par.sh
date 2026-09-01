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

# PIN THE PLACEMENT. Omitting these is a real bug, not a nicety: the placer is
# nondeterministic AND annealing is wall-clock bounded (placer.rs), so two
# compiles of the SAME config produce different programs. Measured live: the same
# scale-4 C=8 config compiled to instructions.hex da288233 (deadlocked at cycle
# 10,285) and e3f4ef3a (ran past 41,000 cycles). Without pinning, a "C=8
# deadlocks" conclusion is a placement lottery. layer_v2.sh pins both for exactly
# this reason.
export HWSIM_PLACER_SEED="${HWSIM_PLACER_SEED:-42}"
export HWSIM_ANNEAL_SECS="${HWSIM_ANNEAL_SECS:-30}"
echo "placement pinned: seed=$HWSIM_PLACER_SEED anneal=${HWSIM_ANNEAL_SECS}s"
mkdir -p "$SP"

if pgrep -f "[r]un_flow.py" >/dev/null; then
  echo "FATAL: a run_flow.py is already active (Symbolica single-instance)"; exit 1
fi

LABELS=()
echo "===== phase 1: compile + encode, SERIAL ====="
for spec in "$@"; do
  lbl="${spec%%:*}"; env_str="${spec#*:}"
  # SP_PROG=<prog> in the env string picks the program for this arm, so naive
  # (dynamic_combined_elasticy) and FA arms can share one parallel batch. It is
  # stripped before the env is applied.
  PROG=dynamic_combined_elasticy_fa
  case " $env_str " in *" SP_PROG="*)
    PROG=$(printf '%s\n' $env_str | sed -n 's/^SP_PROG=//p')
    env_str=$(printf '%s\n' $env_str | grep -v '^SP_PROG=' | tr '\n' ' ') ;;
  esac
  OUT=$R/example/out/$PROG
  D="$STAGE/$lbl"; rm -rf "$D"; mkdir -p "$D"
  echo "[$lbl] compile prog=$PROG ($env_str)"
  ( cd "$R" && env $env_str $PY scripts/run_flow.py "$PROG" \
      -c -d -x -p > "$SP/sp_${lbl}_cdxp.log" 2>&1 )
  PC=$OUT/hwsim/graph/PackedConfigs.bsv
  [ -f "$PC" ] || { echo "[$lbl] FATAL: no PackedConfigs.bsv"; continue; }
  grep -qE "^Phase '" "$SP/sp_${lbl}_cdxp.log" || { echo "[$lbl] FATAL: no phase plan (PnR incomplete)"; continue; }
  cp "$PC" "$SP/sp_${lbl}_PackedConfigs.bsv"   # sids are reassigned per PnR run
  # channel map + packing are per-PnR too; stash them or later compiles clobber
  # the only artifacts that let a flit log be decoded (autopsy needs a matched set)
  cp "$OUT/hwsim/graph/bluesim_channel_map.json" "$SP/sp_${lbl}_channel_map.json" 2>/dev/null || true
  cp "$OUT/hwsim/graph_packing.txt" "$SP/sp_${lbl}_graph_packing.txt" 2>/dev/null || true
  cp "$OUT/hwsim/graph_packing.dot" "$SP/sp_${lbl}_graph_packing.dot" 2>/dev/null || true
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
  printf '  %-16s %-46s ERR=%-3s prog=%s\n' "$lbl" "${end:-NO TERMINATOR}" \
    "$(grep -acE '\bERROR\b' "$L")" "$(md5 -q "$STAGE/$lbl/instructions.hex" 2>/dev/null | cut -c1-8)"
  # A hard $fatal (e.g. "BinaryMap received inputs with different stop tokens")
  # halts Bluesim with NO terminator line and exit 0, so it reads as a deadlock
  # whose cycle count happens to be low. That misdiagnosis cost hours once --
  # always surface the first ERROR when the run produced no terminator.
  if [ -z "$end" ]; then
    first_err=$(grep -aE '\bERROR\b' "$L" 2>/dev/null | head -1)
    [ -n "$first_err" ] && printf '    ^ halted on: %s\n' "${first_err:0:120}"
  fi
done
echo SWEEP_PAR_DONE
