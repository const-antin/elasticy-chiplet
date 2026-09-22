#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
BSC=${BSC:-$(command -v bsc || true)}
if [[ -z "$BSC" || ! -x "$BSC" ]]; then echo 'Set BSC to the Bluespec compiler executable (or put bsc on PATH).' >&2; exit 2; fi
export PATH="$(dirname "$BSC"):$PATH"
build=$(mktemp -d "${TMPDIR:-/tmp}/partition-terminal-token.XXXXXX")
trap 'rm -rf "$build"' EXIT
run_case() {
    local name=$1 defs=$2 expected=$3
    if ! make -C "$repo/elasticy" BSC="$BSC" \
        TOPFILE="$repo/investigations/partition-terminal-token/SharedWeightBoundaryProbe.bsv" \
        TOPMODULE=mkSharedWeightBoundaryProbe BUILD_ROOT="$build/$name" \
        BSC_DEFS="-D SIM_SCALAR_BITS=1 $defs" NPROC="${NPROC:-2}" \
        b_compile_mono b_link b_sim > "$build/$name.log" 2>&1; then
        cat "$build/$name.log"; exit 1
    fi
    # The make target does not propagate Bluesim's $finish status. Check markers.
    grep -E 'lane=|PASS|FAIL' "$build/$name.log"
    grep -q "^$expected per-lane outer boundary" "$build/$name.log"
    if [[ "$expected" == PASS ]] && grep -q '^FAIL' "$build/$name.log"; then exit 1; fi
}
run_case baseline '' FAIL
for count in 1 2 5; do
    for rows in 1 3; do
        run_case "normalized-$count-$rows" "-D NORMALIZE_BOUNDARIES -D LANE_TILES=$count -D PHYSICAL_ROWS=$rows" PASS
    done
done
echo 'PASS: baseline reproduced and all six normalized hardware cases passed'
