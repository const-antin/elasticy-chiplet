#!/usr/bin/env bash
# Isolated build keys prevent stale geometry/policy binaries from passing.
set -euo pipefail
cd "$(dirname "$0")/.."
run() {
    local name=$1 file=$2 module=$3 defs=$4
    local out="build/cache-banked/$name"
    mkdir -p "$out"
    if ! make TOPFILE="$file" TOPMODULE="$module" \
        BSC_DEFS="$defs -promote-warnings G0021" \
        B_SIM_BUILD_DIR="$out" BIN_DIR="$out/bin" \
        b_compile_mono b_link b_sim > "$out/test.log" 2>&1; then
        tail -60 "$out/test.log"; return 1
    fi
    grep -q 'TEST SUCCESS' "$out/test.log"
    if grep -q '^ERROR' "$out/test.log"; then tail -60 "$out/test.log"; return 1; fi
    echo "PASS $name"
}
run axi test/Cache/L2CorrectnessTest.bsv mkL2CorrectnessTest '-D L2_BANKED'
run axi-no-dealloc test/Cache/L2CorrectnessTest.bsv mkL2CorrectnessTest '-D L2_BANKED -D CACHE_NO_DEALLOC'
run concurrency test/Cache/L2BankConcurrencyTest.bsv mkL2BankConcurrencyTest ''
run stress-four-bank test/Cache/L2BankedStressTest.bsv mkL2BankedStressTest ''
run stress-two-bank test/Cache/L2BankedStressTest.bsv mkL2BankedStressTest '-D TEST_L2_SETS=12 -D TEST_L2_BANKS=2 -D TEST_L2_MSHRS=4 -D CACHE_NO_DEALLOC'
run subsystem-half test/Cache/L2SubsystemTest.bsv mkL2SubsystemTest '-D CACHE_CHIP_NUM_PMU=8 -D CACHE_L1_TILES=512 -D CACHE_L2_TILES=18432'
run subsystem-quarter test/Cache/L2SubsystemTest.bsv mkL2SubsystemTest '-D CACHE_CHIP_NUM_PMU=36 -D CACHE_L1_TILES=256 -D CACHE_L2_TILES=27648'
run hierarchy-quarter test/Cache/CacheHierarchyTest.bsv mkCacheHierarchyTest '-D CACHE_NO_FETCH_WA'
run hierarchy-half test/Cache/CacheHierarchyTest.bsv mkCacheHierarchyTest '-D CACHE_NO_FETCH_WA -D TEST_MORE_L1'
