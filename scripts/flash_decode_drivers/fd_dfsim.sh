#!/usr/bin/env bash
# Fast fixture loop: regenerate the fixture pb, run it through prepack dfsim,
# print per-operator tile counts. ~10 s vs ~90 s for a Bluesim replay.
#
#   fd_dfsim.sh <batch> [label]
# Fixture knobs come from the environment (FD_SCANS, FD_CHUNKS,
# FD_BUFFER_FASTPATH, FD_BUFFER_RANK, FD_MERGE_GROUP); hwsim knobs too.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BATCH="${1:-2}"
LABEL="${2:-run}"
OUT="${FD_OUT:-/tmp/fd_dfsim}"; mkdir -p "$OUT"
PY="${FD_PY:-$HOME/opt/anaconda3/envs/step_tl/bin/python}"

echo "=== [$LABEL] batch=$BATCH SCANS=${FD_SCANS:-3} CHUNKS=${FD_CHUNKS:-2} FASTPATH=${FD_BUFFER_FASTPATH:-0} BUFRANK=${FD_BUFFER_RANK:-1} MERGE_GROUP=${FD_MERGE_GROUP:-1}"
( cd "$ROOT/step_tl" && PYTHONPATH=src:src/proto "$PY" tests/test_flash_decode_chunked_cascade.py "$BATCH" ) \
  | grep -E "building fixture|Wrote"

( cd "$ROOT/hwsim" && cargo test --lib flash_decode_fixture_df_sim_channel_counts \
    -- --nocapture --test-threads=1 ) > "$OUT/$LABEL.log" 2>&1 || true

D="$ROOT/hwsim/target/df_sim_examples/flash_decode_chunked_cascade_c2"
grep -E "chunked-finals Bufferize|TakeLast \(op [0-9]+\): rank" "$OUT/$LABEL.log" || true
if grep -q "simulation deadline" "$OUT/$LABEL.log"; then
  echo "dfsim: DEADLINE (did not terminate)  <-- wedged"
else
  echo "dfsim: terminated"
fi
grep -E "pending|terminated == active|Terminated|active=" "$OUT/$LABEL.log" | tail -3 || true
DF_GRAPH="$D/graph.json" DF_TRACE="$D/trace.jsonl" \
  python3 "$ROOT/scripts/flash_decode_drivers/df_counts2.py" \
  TakeLast Bufferize RepeatStatic Accum Map Flatten AddressWriter Broadcast 2>&1 | tail -60
echo "full log: $OUT/$LABEL.log"
