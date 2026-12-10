#!/usr/bin/env bash
# Run a prepack DF sim graph example with a wall-clock cap, then open the trace visualization.
# See src/prepack_df_sim_graph_examples.rs.
#
# Usage:
#   ./run_df_sim_examples.sh
#   ./run_df_sim_examples.sh [TIMEOUT_SECS] [FILTER]
#
# FILTER is passed to \`cargo test\` (e.g. \`prepack_df_sim_graph_examples::df_sim_ar_bufferize_r1_repeat8_printer\`).
# Optional \`hwsim::\` prefix is stripped. Default: PMU repeat-8 full run (needs \`--ignored\`).
# Artifacts: target/df_sim_examples/<slug>/{graph.json,trace.jsonl,viz.html}
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

TIMEOUT_SECS=${1:-10}
RAW_TEST=${2:-prepack_df_sim_graph_examples::df_sim_ar_bufferize_r1_repeat8_printer}
TEST="${RAW_TEST#hwsim::}"

SHORT="${TEST##*::}"
SLUG="${SHORT#df_sim_}"
OUT="target/df_sim_examples/${SLUG}"
TRACE="$OUT/trace.jsonl"
GRAPH="$OUT/graph.json"
VIZ="$OUT/viz.html"

mkdir -p "$OUT"
rm -f "$TRACE" "$VIZ" "$GRAPH"

# Harness args after `--`. Pre-filter is \`cargo test ... "$TEST"\` so only matching tests link/run.
HARNESS=(--nocapture --test-threads=1)
if [[ "$SHORT" == "df_sim_ar_bufferize_r1_repeat8_printer" ]]; then
  HARNESS+=(--ignored)
fi

run_with_timeout() {
  local sec=$1
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$sec" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$sec" "$@"
  else
    perl -e 'alarm int(shift); exec @ARGV' "$sec" "$@"
  fi
}

echo "=== hwsim-df graph examples ==="
echo "    test    = $TEST"
echo "    slug    = $SLUG  (artifacts: $OUT/)"
echo "    cap     = ${TIMEOUT_SECS}s wall-clock on \`cargo test\` after a separate \`cargo build\` (SIGTERM; partial trace is OK)"
echo

echo "=== cargo build -p compiler --tests (no timeout) ==="
cargo build -p compiler --tests
echo

set +e
run_with_timeout "$TIMEOUT_SECS" cargo test -p compiler --lib "$TEST" -- "${HARNESS[@]}"
cargo_status=$?
set -e

if [[ "$cargo_status" -eq 124 ]] || [[ "$cargo_status" -eq 137 ]]; then
  echo "(cargo stopped: exit $cargo_status — likely timeout; continuing to viz)"
elif [[ "$cargo_status" -ne 0 ]]; then
  echo "(cargo exited $cargo_status — if tests failed, viz may be missing or stale)"
fi

echo
if [[ -f "$GRAPH" && -f "$TRACE" ]]; then
  python3 "$(dirname "$0")/tools/visualize_df_sim.py" --graph "$GRAPH" --trace "$TRACE" -o "$VIZ" || exit 1
  echo "=== wrote $VIZ ==="
  open "$VIZ" 2>/dev/null || true
else
  echo "Missing graph or trace under $OUT (need a Full run that sets HWSIM_DF_TRACE in the test)."
  echo "  graph: $([[ -f $GRAPH ]] && echo ok || echo missing)"
  echo "  trace: $([[ -f $TRACE ]] && echo ok || echo missing)"
  exit 1
fi
