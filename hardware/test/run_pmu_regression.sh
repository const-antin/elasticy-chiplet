#!/usr/bin/env bash
# Build+run every PMU unit test and report a one-line verdict each.
# Usage: bash test/run_pmu_regression.sh [outdir]
set -u
OUT="${1:-/tmp/pmu_regress}"
mkdir -p "$OUT"

run_one() {
    local file="$1" mod="$2"
    local log="$OUT/$mod.log"
    arch -arm64 make TOPFILE="$file" TOPMODULE="$mod" b_all > "$log" 2>&1
    if grep -qE "^Error|error:" "$log"; then
        echo "BUILD_FAIL  $mod"
    elif grep -q "can never fire" "$log"; then
        echo "DEAD_RULE   $mod"
    elif grep -qE "FAILED|MISMATCH|TIMEOUT|PMU\[[0-9]+,[0-9]+\] BUG " "$log"; then
        echo "FAIL        $mod"
    elif grep -qE "PASSED|PASS:" "$log"; then
        echo "PASS        $mod"
    else
        echo "UNKNOWN     $mod"
    fi
}

for file in test/PMU*.bsv; do
    for mod in $(grep -oE "^module (mk[A-Za-z0-9_]+)\(Empty\)" "$file" | sed -E 's/^module //; s/\(Empty\)//'); do
        run_one "$file" "$mod"
    done
done
