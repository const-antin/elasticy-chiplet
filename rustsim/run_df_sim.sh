#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

TIMEOUT=${1:-15}
TEST=${2:-pb_pnr::test::attention_layernorm_phased_3phase}
# Args from $3 onward go to the test harness (e.g. `--ignored` for tests marked #[ignore]).
EXTRA_TEST_ARGS=("${@:3}")
# Output artifact names follow the test (the script used to always write attention_layernorm paths).
TEST_SLUG=$(printf '%s' "$TEST" | tr ':' '_')
OUT_STEM="examples/df_prepack_${TEST_SLUG}"
OUT_DIR=$(mktemp -d)
TRACE="$OUT_DIR/trace.jsonl"
GRAPH="$OUT_DIR/graph.json"
VIZ="${OUT_STEM}_viz.html"
TRACE_OUT="${OUT_STEM}_trace.jsonl"
GRAPH_OUT="${OUT_STEM}_graph.json"

echo "=== hwsim-df sim: test=$TEST  timeout=${TIMEOUT}s ==="
echo "    trace  → $TRACE"
echo "    graph  → $GRAPH"
echo "    viz    → $VIZ"
echo "    trace (copy) → $TRACE_OUT"
echo

HWSIM_PREPACK_DF_SIM_RUN=1 \
HWSIM_DF_TRACE=jsonl \
HWSIM_DF_TRACE_FILE="$TRACE" \
HWSIM_DF_GRAPH_JSON="$GRAPH" \
HWSIM_DF_SIM_TIMEOUT_SECS="$TIMEOUT" \
cargo test -p compiler --lib -- --exact "$TEST" ${EXTRA_TEST_ARGS[@]+"${EXTRA_TEST_ARGS[@]}"} --nocapture

echo
echo "=== trace: $(wc -l < "$TRACE") events ==="

python3 "$(dirname "$0")/tools/visualize_df_sim.py" --graph "$GRAPH" --trace "$TRACE" -o "$VIZ"

cp -f "$TRACE" "$TRACE_OUT"
cp -f "$GRAPH" "$GRAPH_OUT"

echo "=== opening viz + trace ==="
open "$VIZ"
open "$TRACE_OUT"
