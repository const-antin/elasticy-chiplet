#!/usr/bin/env bash
# Generate a real packed graph in Rust, compile its complete BSV package, then
# execute the generated Counter -> AccumRetile configs through MU/CU wrappers.
set -euo pipefail
elasticy_dir="$(cd "$(dirname "$0")/.." && pwd)"
hwsim_dir="${HWSIM_SOURCE_DIR:-$elasticy_dir/../hwsim}"
build_dir="$elasticy_dir/build/generated-meta-cu"
mkdir -p "$build_dir"
(cd "$hwsim_dir" && HWSIM_GENERATED_META_CU_DIR="$build_dir" cargo test emit_shared_meta_cu_integration_graph -- --ignored --nocapture) > "$build_dir/rust.log" 2>&1 || { tail -60 "$build_dir/rust.log"; exit 1; }
rg -q '1 passed; 0 failed' "$build_dir/rust.log"
cd "$elasticy_dir"
search_path="$build_dir:$(find src test -type d | tr '\n' ':')res:+"
make TOPFILE=test/SCU/GeneratedMetaCUIntegrationTest.bsv TOPMODULE=mkGeneratedMetaCUIntegrationTest \
    "BSC_PATHS=-p $search_path" b_compile_mono b_link b_sim > "$build_dir/bluesim.log" 2>&1 || { tail -60 "$build_dir/bluesim.log"; exit 1; }
if rg -i '\bFAIL(ED|URE)?\b|TEST FAILED|Error:' "$build_dir/bluesim.log" || ! rg -q 'PASS generated PackedConfigs' "$build_dir/bluesim.log"; then
    tail -60 "$build_dir/bluesim.log"
    exit 1
fi
rg 'PASS generated PackedConfigs' "$build_dir/bluesim.log"
