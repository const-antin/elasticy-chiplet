#!/usr/bin/env bash
# Correct layer run. Two things the doc's recipe and my earlier script both got
# wrong:
#
#  1. `-cp` does NOT generate the bluesim reader hexes. They come from the
#     separate `-x` stage (stage_hex), which needs the plan emitted by `-d`.
#     Syncing after `-cp` therefore copies whatever STALE hexes are on disk --
#     which is exactly how the fabric ended up reading per-chunk trip counts
#     of [3,4,7,1,...] when the graph wanted [6,7,14,2,...], halving every
#     scan loop and stalling the whole fabric.
#  2. The sync must be VERIFIED, not assumed. This aborts on any mismatch.
#
# Placer seed is pinned so runs are comparable.
set -u
C=${1:-2}; LABEL=${2:-v2}
ROOT=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
# Log directory. The original pointed at a per-session agent scratchpad that
# gets garbage-collected, which silently threw away every run's logs. Override
# with FD_LOGS; default is durable.
SP=${FD_LOGS:-$ROOT/example/out/fa_runs_logs}
mkdir -p "$SP"
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
OUT=$ROOT/example/out/dynamic_combined_elasticy_fa
SIM=$ROOT/elasticy/build/bin/mkModernHeteroSystemTest_b_sim
export HWSIM_PLACER_SEED=${HWSIM_PLACER_SEED:-42}
# Pinning the SEED ALONE IS NOT ENOUGH: annealing is WALL-CLOCK bounded
# (placer.rs "Annealing time budget, with HWSIM_ANNEAL_SECS as an
# override"), so the iteration count -- and thus the placement -- varies
# with machine load. Two runs with byte-identical graphs deadlocked at
# 11,800 and 82,988 cycles. Pin both or no two runs are comparable.
export HWSIM_ANNEAL_SECS=${HWSIM_ANNEAL_SECS:-30}
cd $ROOT || exit 1

# Symbolica is limited to ONE unlicensed instance per MACHINE, so a
# concurrent run_flow aborts PnR with SIGABRT ("Cannot start new unlicensed
# Symbolica instance"). run_flow then continues past it, leaving a STALE
# PackedConfigs.bsv that the replay happily uses.
if pgrep -f "run_flow.py" >/dev/null; then
  echo "[$LABEL] FATAL: another run_flow.py is running (Symbolica single-instance limit)"; exit 1
fi
MARKER=$SP/.layer_marker_$$; touch $MARKER

echo "[$LABEL] C=$C rank=${HWSIM_TAKELAST_RANK:-default} seed=$HWSIM_PLACER_SEED"
echo "[$LABEL] stage -c -d -x -p  (-d/-x are what actually emit step/*.hex)"
ELASTICY_FLASH_DECODE_CHUNKS=$C $PY scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p \
  > $SP/l2_${LABEL}_cdxp.log 2>&1
echo "[$LABEL] flow exit=$?  (note: run_flow continues past stage failures)"
grep -E "^\[flash-decode\]" $SP/l2_${LABEL}_cdxp.log | head -2
PACKED=$OUT/hwsim/graph/PackedConfigs.bsv
[ -f $PACKED ] || { echo "[$LABEL] FATAL: no PackedConfigs.bsv"; exit 1; }
# Existence is not freshness: a failed PnR leaves the PREVIOUS graph on disk.
if [ ! $PACKED -nt $MARKER ]; then
  echo "[$LABEL] FATAL: PackedConfigs.bsv is STALE (older than this run) -- PnR did not regenerate it"
  echo "[$LABEL]   $(stat -f '%Sm' -t '%H:%M:%S' $PACKED) vs marker $(stat -f '%Sm' -t '%H:%M:%S' $MARKER)"
  rm -f $MARKER; exit 1
fi
rm -f $MARKER

# Freshness is NOT success. PnR can PANIC partway (e.g.
# `port_assignment.rs: group N in-degree 5 exceeds usable_ports=4`) after earlier
# phases have already been emitted, leaving a PackedConfigs.bsv that is NEWER
# than the marker but PARTIAL. Replaying that yields a plausible-looking
# deadlock and a WRONG phase plan -- which is exactly how the c2_t1 arm produced
# a fake "phase regressed to color_8_color_12" result. Abort on any panic.
# NOTE: `panicked at port_assignment.rs ... exceeds usable_ports` lines are
# NORMAL here -- the packer wraps port assignment and CATCHES those panics,
# retrying with a different grouping (execution visibly continues afterwards,
# e.g. "Merged N meta-only group(s)"). An earlier version of this guard aborted
# on them and turned every healthy run into a FATAL. Do NOT do that.
#
# What DOES indicate a bad run: no phase plan emitted at all. Freshness of
# PackedConfigs.bsv is already checked above.
if ! grep -qE "^Phase 'color_" $SP/l2_${LABEL}_cdxp.log; then
  echo "[$LABEL] FATAL: no phase plan emitted -- PnR did not complete"
  exit 1
fi
echo "[$LABEL] port-assignment retries (caught, informational): $(grep -c 'exceeds usable_ports' $SP/l2_${LABEL}_cdxp.log)"

# Invariant: no breaker-less group-level cycle. A group activates only on a
# producer request, so such a cycle is a guaranteed deadlock -- catching it here
# costs milliseconds instead of a Bluesim replay. Every C=1 config has 0; C=2
# configs had 1-2 (see FLASH_DECODE_DEBUG_STATUS.md session 10).
# Snapshot the PackedConfigs NEXT TO the log. Sids and placements are
# reassigned every PnR run, so analysing a log against a later run's BSV
# mislabels every node -- this cost real time before it was caught. frontier.py
# and pc_groups.py must be pointed at this snapshot, not the live file.
cp $PACKED $SP/l2_${LABEL}_PackedConfigs.bsv
echo "[$LABEL] config snapshot: $SP/l2_${LABEL}_PackedConfigs.bsv"
echo "[$LABEL] group-cycle check (diagnostic only; NOT a proven deadlock cause):"
$PY $ROOT/scripts/flash_decode_drivers/group_cycles.py $PACKED | sed "s/^/    /"
grep -m1 "Post-pass merge" $SP/l2_${LABEL}_cdxp.log | sed "s/^/    /"

IDS=$($PY -c "import json;print(' '.join(str(e['file_path_id']) for e in json.load(open('$OUT/step/dfsim_reader_hex_plan.json'))))")
echo "[$LABEL] syncing reader hexes: $IDS"
FAIL=0
for id in $IDS; do
  if [ ! -f $OUT/step/$id.hex ]; then echo "[$LABEL] FATAL: step/$id.hex missing"; FAIL=1; continue; fi
  cp $OUT/step/$id.hex $ROOT/elasticy/$id.hex
  cmp -s $OUT/step/$id.hex $ROOT/elasticy/$id.hex || { echo "[$LABEL] FATAL: $id.hex mismatch after copy"; FAIL=1; }
done
[ $FAIL -eq 0 ] || { echo "[$LABEL] ABORTING on hex sync failure"; exit 1; }
echo "[$LABEL] VERIFY: trip counts the fabric will read (99.hex) ="
head -8 $ROOT/elasticy/99.hex | $PY -c "import sys;print('   ',[int(l.strip(),16) for l in sys.stdin])"

echo "[$LABEL] Phase A: encode instructions.hex"
cd $ROOT/elasticy || exit 1
LC_ALL=C LANG=C make lightning TOPFILE=$PACKED TOPMODULE=mkPackedConfigsSmoke > $SP/l2_${LABEL}_enc.log 2>&1
echo "[$LABEL] encode exit=$? ($(wc -l < instructions.hex) lines)"

echo "[$LABEL] Phase B: replay on prebuilt fabric binary"
DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. $SIM > $SP/l2_${LABEL}_bsim.log 2>&1
echo "[$LABEL] replay exit=$?"
L=$SP/l2_${LABEL}_bsim.log
echo "[$LABEL] ===== VERDICT ====="
grep -o "DEADLOCK DETECTED at cycle [0-9]*" $L | tail -1
grep -o "Test complete at cycle [0-9]*" $L | tail -1
# Neither marker => the sim died. A fabric $error (stop-token mismatch, etc.)
# terminates with no marker at all, which otherwise reads as a clean run.
if ! grep -qE "DEADLOCK DETECTED|Test complete" $L; then
  if grep -q "ERROR" $L; then
    echo "[$LABEL] *** FATAL: ended on a fabric ERROR, no terminator ***"
    grep -m2 "ERROR" $L | cut -c1-160
  else
    echo "[$LABEL] *** NO TERMINATOR: run truncated or killed ***"
  fi
fi
echo "[$LABEL] ERRORs=$(grep -c 'ERROR' $L)  configs written=$(grep -c write_config $L) activated=$(grep -c 'Next config' $L)"
echo "[$LABEL] mx values Select actually saw: $(grep -o 'mx=[0-9]*' $L | sort -u -t= -k2 -n | tr '\n' ' ')"
echo "[$LABEL] loop closes (RAW -- counts SPINNING, do not use as progress): $(grep -c 'is_last=1' $L)"
# Plan section 10: progress is the per-index step-fire DISTRIBUTION. A broad
# spread is real work; one index dominating is a single close refiring.
echo "[$LABEL] step-fire histogram (progress metric):"
grep -oE 'step i=[0-9]+ fired' $L | sort | uniq -c | sort -k3 -t= -n | awk '{printf "    %s %s\n", $2" "$3, $1}'
echo "[$LABEL] logs: $SP/l2_${LABEL}_{cdxp,enc,bsim}.log"
