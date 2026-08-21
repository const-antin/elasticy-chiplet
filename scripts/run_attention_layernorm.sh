#!/usr/bin/env bash
# Run the full elasticy_attention_layernorm flow: compile → PnR → dfsim → hex →
# Bluesim → cross-sim correlation → visualization.
#
# Usage:
#   scripts/run_attention_layernorm.sh [--skip-compile] [--skip-elasticy]
#
#   --skip-compile   skip -c (STeP compile) and -p (PnR) — reuse existing
#                    PackedConfigs.bsv and dfsim artifacts (still re-runs
#                    dfsim and elasticy)
#   --skip-elasticy  skip the Bluesim run (-e); re-run correlation only
#
# Bluesim is built with DEBUG_INTERCONNECT so the per-flit interconnect log
# is emitted (required for cross-sim correlation).

set -euo pipefail
cd "$(dirname "$0")/.."

PROG=elasticy_attention_layernorm
OUT=example/out/$PROG/hwsim
VENV=.venv/bin/python

SKIP_COMPILE=0
SKIP_ELASTICY=0
for arg in "$@"; do
  case $arg in
    --skip-compile)   SKIP_COMPILE=1 ;;
    --skip-elasticy)  SKIP_ELASTICY=1 ;;
  esac
done

export BSC_DEFS="-D DEBUG_INTERCONNECT"

# ── 1. Compile + PnR + dfsim + hex → elasticy ──────────────────────────────
if [ $SKIP_COMPILE -eq 0 ] && [ $SKIP_ELASTICY -eq 0 ]; then
  STAGES="-cpdxe"
elif [ $SKIP_COMPILE -eq 1 ] && [ $SKIP_ELASTICY -eq 0 ]; then
  STAGES="-dxe"
elif [ $SKIP_COMPILE -eq 0 ] && [ $SKIP_ELASTICY -eq 1 ]; then
  STAGES="-cpd"
else
  STAGES="-d"
fi

$VENV scripts/run_flow.py $PROG $STAGES \
  --dfsim-timeout-secs 0 \
  --skip-fabric-capacity-check

# ── 2. Cross-sim correlation ─────────────────────────────────────────────────
echo ""
echo "[correlation]"
$VENV scripts/correlate_traces.py \
  --dfsim-graph  $OUT/dfsim_graph.json \
  --dfsim-trace  $OUT/dfsim_trace.jsonl \
  --bluesim-log  $OUT/elasticy_bluesim.log \
  --channel-map  $OUT/graph/bluesim_channel_map.json \
  --out          $OUT/analysis/trace_correlation.json

# ── 3. Visualizations ────────────────────────────────────────────────────────
echo ""
echo "[visualize: trace correlation]"
$VENV scripts/visualize_trace_correlation.py \
  --result      $OUT/analysis/trace_correlation.json \
  --dfsim-graph $OUT/dfsim_graph.json \
  --out         $OUT/analysis/trace_correlation.html

echo ""
echo "[visualize: interconnect]"
$VENV elasticy/visualize_interconnect.py \
  $OUT/elasticy_bluesim.log \
  --config $OUT/graph/PackedConfigs.bsv \
  -o $OUT/analysis/interconnect_viz.html

echo ""
echo "Done. Open:"
echo "  $OUT/analysis/interconnect_viz.html"
echo "  $OUT/analysis/trace_correlation.html"
