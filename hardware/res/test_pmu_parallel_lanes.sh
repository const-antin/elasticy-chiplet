#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/../.." && pwd)"
build_dir="$repo_dir/elasticy/build/pmu-parallel-lanes"
mkdir -p "$build_dir"
export ELASTICY_DESIGN="$repo_dir/designs/monolithic-n4-4x4.json"
export LC_ALL=C LANG=C
if ! make -C "$repo_dir/elasticy" lightning NPROC=1 \
    TOPFILE=test/PMUPassthroughParallelLanesTest.bsv \
    TOPMODULE=mkPMUPassthroughParallelLanesTest \
    'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 -D CHIPLET_GRID_Y=4 -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=4' \
    B_SIM_BUILD_DIR=build/pmu-parallel-lanes \
    BIN_DIR=build/pmu-parallel-lanes/bin > "$build_dir/run.log" 2>&1; then
    tail -60 "$build_dir/run.log"
    exit 1
fi
python3 - "$build_dir/run.log" <<'PY'
import re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
matches = re.findall(r'TWO_LANE_SUMMARY scenario=(\d+) lane0=(\d+) lane2=(\d+)', text)
if ('TWO_LANE_FAIL' in text or 'TEST FAILURE' in text or
        'TEST SUCCESS' not in text or 'TWO_LANE_PASS' not in text or
        [tuple(map(int, row)) for row in matches] != [(i, 1024, 1024) for i in range(3)]):
    raise SystemExit(f'FAIL: independent PMU lanes did not both sustain tx=1; see {sys.argv[1]}')
print('PASS: both lanes sustain tx=1 in all three configurations; ordered data and End retirement')
print(f'Log: {sys.argv[1]}')
PY
