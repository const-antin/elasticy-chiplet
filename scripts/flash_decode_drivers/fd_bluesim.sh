#!/usr/bin/env bash
# Full fixture loop: regenerate pb -> compile to BSV -> encode -> replay on the
# prebuilt fabric -> analyze. ~2 min. Iterate HERE, not on the layer.
#
#   fd_bluesim.sh <batch> [label] [tc_total]
# Fixture knobs from the environment: FD_SCANS, FD_CHUNKS, FD_BUFFER_FASTPATH,
# FD_BUFFER_RANK, FD_MERGE_GROUP. hwsim knobs pass through too.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BATCH="${1:-2}"; LABEL="${2:-run}"; TC="${3:-}"
OUT="${FD_OUT:-/tmp/fd_bluesim}"; mkdir -p "$OUT"
PY="${FD_PY:-$HOME/opt/anaconda3/envs/step_tl/bin/python}"
BSV="$ROOT/hwsim/examples/flash_decode_chunked_cascade_c2/PackedConfigs.bsv"

echo "=== [$LABEL] batch=$BATCH tc=${TC:-default} SCANS=${FD_SCANS:-3} CHUNKS=${FD_CHUNKS:-2} FASTPATH=${FD_BUFFER_FASTPATH:-0} MERGE_GROUP=${FD_MERGE_GROUP:-1}"

# 1. graph pb (outside sandbox; a torch import segfaults inside)
( cd "$ROOT/step_tl" && PYTHONPATH=src:src/proto "$PY" \
    tests/test_flash_decode_chunked_cascade.py "$BATCH" ${TC:+$TC} ) \
  > "$OUT/$LABEL.gen.log" 2>&1
grep -E "building fixture|Wrote" "$OUT/$LABEL.gen.log" || { echo "PB GEN FAILED"; tail -5 "$OUT/$LABEL.gen.log"; exit 1; }

# 2. pb -> BSV. Guard: the emitted BSV must be NEWER than the pb (a failed
# PnR otherwise leaves the previous graph on disk and the replay uses it).
rm -f "$BSV"
( cd "$ROOT/hwsim" && cargo test --lib flash_decode_chunked_cascade_compiles_to_bsv \
    -- --nocapture --test-threads=1 ) > "$OUT/$LABEL.bsv.log" 2>&1
if [ ! -f "$BSV" ]; then echo "BSV CODEGEN FAILED"; tail -30 "$OUT/$LABEL.bsv.log"; exit 1; fi
grep -E "chunked-finals Bufferize|TakeLast \(op [0-9]+\): rank|AddressReader file_path_id|^Phase " "$OUT/$LABEL.bsv.log" || true
grep -cE "^\s+SelectConfig|num_contexts:" "$BSV" | head -1 >/dev/null

# 3. ENCODE: mkPackedConfigsSmoke walks the configs and writes
# elasticy/instructions.hex. It is NOT the fabric -- it only encodes.
( cd "$ROOT/elasticy" && make lightning TOPFILE="$BSV" TOPMODULE=mkPackedConfigsSmoke ) \
  > "$OUT/$LABEL.enc.log" 2>&1
RC=$?
if ! grep -q "touched all configs" "$OUT/$LABEL.enc.log"; then
  echo "ENCODE FAILED (rc=$RC)"; tail -20 "$OUT/$LABEL.enc.log"; exit 1
fi
grep -m1 "touched all configs" "$OUT/$LABEL.enc.log"
# Guard: instructions.hex must be NEWER than the BSV we just emitted.
if [ "$ROOT/elasticy/instructions.hex" -ot "$BSV" ]; then
  echo "STALE instructions.hex -- encode did not run"; exit 1
fi

# 4. REPLAY on the prebuilt fabric (fixture-independent; reads instructions.hex
# and elasticy/{id}.hex from its own cwd).
( cd "$ROOT/elasticy" && DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. \
    ./build/bin/mkModernHeteroSystemTest_b_sim ) > "$OUT/$LABEL.sim.log" 2>&1

# 5. verdict
echo "--- verdict ---"
if grep -q "Test complete" "$OUT/$LABEL.sim.log"; then
  grep -m1 "Test complete" "$OUT/$LABEL.sim.log"
  echo "RESULT: DRAINED"
elif grep -q "DEADLOCK DETECTED" "$OUT/$LABEL.sim.log"; then
  grep -m1 "DEADLOCK DETECTED" "$OUT/$LABEL.sim.log"
  echo "RESULT: DEADLOCK"
else
  echo "RESULT: NO TERMINATION MARKER (make rc=$RC) -- check the log"
  tail -20 "$OUT/$LABEL.sim.log"
fi
echo "ERRORs: $(grep -c 'ERROR' "$OUT/$LABEL.sim.log")"
grep -oE "write_config" "$OUT/$LABEL.sim.log" | wc -l | sed 's/^/write_config events: /'
python3 "$ROOT/scripts/flash_decode_drivers/analyze_deadlock.py" "$OUT/$LABEL.sim.log" 2>&1 | head -40 || true
echo "logs: $OUT/$LABEL.{gen,bsv,sim}.log"
