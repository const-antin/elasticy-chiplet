#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

TIMEOUT=${1:-15}
TEST=${2:-pb_pnr::test::attention_layernorm_phased_3phase}
OUT_DIR=$(mktemp -d)
TRACE="$OUT_DIR/trace.jsonl"
GRAPH="$OUT_DIR/graph.json"
VIZ="examples/df_prepack_attention_layernorm_p1_viz.html"
TRACE_OUT="examples/df_prepack_attention_layernorm_p1_trace.jsonl"
GRAPH_OUT="examples/df_prepack_attention_layernorm_p1_graph.json"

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
cargo test -p hwsim --lib -- --exact "$TEST" --nocapture

echo
echo "=== trace: $(wc -l < "$TRACE") events ==="

python3 tools/visualize_df_sim.py --graph "$GRAPH" --trace "$TRACE" -o "$VIZ"

cp -f "$TRACE" "$TRACE_OUT"
cp -f "$GRAPH" "$GRAPH_OUT"

echo "=== opening viz + trace ==="
open "$VIZ"
open "$TRACE_OUT"
