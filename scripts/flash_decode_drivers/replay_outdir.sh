#!/usr/bin/env bash
# Replay an already-PnR'd out-dir on the prebuilt fabric binary.
#   $1 = out-dir   $2 = label
# Encodes instructions.hex from that out-dir's PackedConfigs (required: it is
# BSV source compiled into mkPackedConfigsSmoke, so `b_sim` alone would replay
# a stale stream), syncs that out-dir's reader hexes, VERIFIES them, replays.
set -u
OUT=$1; LABEL=$2
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
PACKED=$OUT/hwsim/graph/PackedConfigs.bsv
[ -f $PACKED ] || { echo "[$LABEL] FATAL: no PackedConfigs at $PACKED"; exit 1; }
IDS=$($PY -c "import json;print(' '.join(str(e['file_path_id']) for e in json.load(open('$OUT/step/dfsim_reader_hex_plan.json'))))")
echo "[$LABEL] reader ids: $IDS"
cd $R/elasticy || exit 1
for id in $IDS; do   # bash word-splits unquoted vars; ${=IDS} is a zsh-ism
  [ -f $OUT/step/$id.hex ] && cp $OUT/step/$id.hex $R/elasticy/$id.hex || echo "[$LABEL] WARN missing $id.hex"
done
echo "[$LABEL] trip counts fabric will read: $(head -8 $R/elasticy/99.hex | $PY -c 'import sys;print([int(l.strip(),16) for l in sys.stdin])')"
LC_ALL=C LANG=C make lightning TOPFILE=$PACKED TOPMODULE=mkPackedConfigsSmoke > $SP/r_${LABEL}_enc.log 2>&1
echo "[$LABEL] encode exit=$? ($(wc -l < instructions.hex) lines)"
DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. ./build/bin/mkModernHeteroSystemTest_b_sim > $SP/r_${LABEL}_bsim.log 2>&1
echo "[$LABEL] replay exit=$?"
L=$SP/r_${LABEL}_bsim.log
echo "[$LABEL] ===== VERDICT ====="
grep -oE "DEADLOCK DETECTED at cycle [0-9]*|Test complete at cycle [0-9]*" $L | tail -1
echo "[$LABEL] ERRORs=$(grep -c ERROR $L)"
echo "[$LABEL] mx seen: $(grep -o 'mx=[0-9]*' $L | sort -u -t= -k2 -n | tr '\n' ' ')"
echo "[$LABEL] step-index fires (broad = real work, one index dominating = spinning):"
grep -o "step i=[0-9]* fired" $L | sort | uniq -c | sort -rn | head -6 | sed 's/^/      /'
