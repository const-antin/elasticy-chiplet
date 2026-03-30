#!/bin/bash
# Run all 2x2 fabric benchmarks and collect cycle counts.
# Usage: ./run_benchmarks.sh [--timeout SECONDS]
#
# Each benchmark is compiled, then simulated. The last "Printer received"
# line is captured and the cycle count extracted.
# Results are written to results.csv in the same directory as this script.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TIMEOUT="${1:-300}"
if [[ "$1" == "--timeout" ]]; then TIMEOUT="${2:-300}"; fi

RESULTS_CSV="$SCRIPT_DIR/results.csv"
echo "benchmark,ctx1,ctx2,fused,ctx1_plus_ctx2,speedup" > "$RESULTS_CSV"

BENCHMARKS=(
  "lin_over_lin"
  "lin_lin_over_lin_lin"
  "lin_square_over_lin_lin"
)

VARIANTS=("ctx1" "ctx2" "fused")

extract_cycles() {
  local sim_output="$1"
  grep "Printer received" "$sim_output" | tail -1 | sed -E 's/.*\[CC: *([0-9]+)\].*/\1/'
}

run_one() {
  local bench="$1"
  local variant="$2"
  local topfile="benchmark_par_small_2x2_fabric/${bench}/${variant}/PackedConfigs.bsv"
  local tmp_output
  tmp_output=$(mktemp)

  echo "  [$bench/$variant] Compiling..."
  if ! LC_ALL=C LANG=C make -C "$REPO_ROOT" lightning \
       TOPFILE="$topfile" TOPMODULE=mkPackedConfigsSmoke > /dev/null 2>&1; then
    echo "  [$bench/$variant] COMPILE FAILED"
    rm -f "$tmp_output"
    echo ""
    return
  fi

  echo "  [$bench/$variant] Simulating (timeout ${TIMEOUT}s)..."
  if ! timeout "$TIMEOUT" make -C "$REPO_ROOT" b_sim \
       TOPFILE=src/System/ModernHeteroSystem.bsv \
       TOPMODULE=mkModernHeteroSystemTest > "$tmp_output" 2>&1; then
    echo "  [$bench/$variant] SIM FAILED / TIMED OUT"
    rm -f "$tmp_output"
    echo ""
    return
  fi

  local cycles
  cycles=$(extract_cycles "$tmp_output")
  rm -f "$tmp_output"

  if [[ -z "$cycles" ]]; then
    echo "  [$bench/$variant] No Printer output found"
    echo ""
    return
  fi

  echo "  [$bench/$variant] $cycles cycles"
  echo "$cycles"
}

for bench in "${BENCHMARKS[@]}"; do
  echo "=== $bench ==="
  declare -A results
  all_ok=true

  for variant in "${VARIANTS[@]}"; do
    val=$(run_one "$bench" "$variant")
    if [[ -z "$val" ]]; then
      all_ok=false
      results[$variant]=""
    else
      results[$variant]="$val"
    fi
  done

  c1="${results[ctx1]}"
  c2="${results[ctx2]}"
  fu="${results[fused]}"

  if [[ -n "$c1" && -n "$c2" && -n "$fu" ]]; then
    sum=$((c1 + c2))
    speedup=$(awk "BEGIN { printf \"%.2f\", $sum / $fu }")
    echo "  => ctx1+ctx2=$sum  fused=$fu  speedup=${speedup}x"
    echo "$bench,$c1,$c2,$fu,$sum,$speedup" >> "$RESULTS_CSV"
  else
    echo "  => Incomplete results, skipping CSV row"
  fi

  unset results
  echo ""
done

echo "Results written to $RESULTS_CSV"
cat "$RESULTS_CSV"
