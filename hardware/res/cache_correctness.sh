#!/usr/bin/env bash
# Compile each policy into a separate directory: BSC_DEFS are not part of the
# ordinary Makefile's build key. Fail on build errors, dead rules or test errors.
set -euo pipefail
cd "$(dirname "$0")/.."
run() {
    local name=$1 file=$2 module=$3 defs=$4
    local out="build/cache-correctness/$name"
    mkdir -p "$out"
    if ! make TOPFILE="$file" TOPMODULE="$module" BSC_DEFS="$defs -promote-warnings G0021" \
        B_SIM_BUILD_DIR="$out" BIN_DIR="$out/bin" b_compile_mono b_link b_sim > "$out/test.log" 2>&1; then
        tail -60 "$out/test.log"
        return 1
    fi
    grep -q 'TEST SUCCESS' "$out/test.log"
    if grep -q '^ERROR' "$out/test.log"; then cat "$out/test.log"; return 1; fi
    echo "PASS $name"
}
run l1-fetch test/Cache/L1CorrectnessTest.bsv mkL1CorrectnessTest ''
run l1-nofetch test/Cache/L1CorrectnessTest.bsv mkL1CorrectnessTest '-D CACHE_NO_FETCH_WA'
run l1-nofetch-no-dealloc test/Cache/L1CorrectnessTest.bsv mkL1CorrectnessTest '-D CACHE_NO_FETCH_WA -D CACHE_NO_DEALLOC'
run sector-fetch test/Cache/L1SectorMissTest.bsv mkL1SectorMissTest ''
run sector-nofetch test/Cache/L1SectorMissTest.bsv mkL1SectorMissTest '-D CACHE_NO_FETCH_WA'
run retain test/Cache/L1DeallocTest.bsv mkL1RetainWritesBackTest ''
run dealloc test/Cache/L1DeallocTest.bsv mkL1DeallocSkipsWritebackTest ''
run l2 test/Cache/L2CorrectnessTest.bsv mkL2CorrectnessTest ''
run l2-bypass test/Cache/L2CorrectnessTest.bsv mkL2CorrectnessTest '-D L2_BYPASS'
