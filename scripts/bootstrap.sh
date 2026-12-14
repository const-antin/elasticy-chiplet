#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Initialize the STeP frontend and build dependencies at their recorded pins.
# Optional FPGA/legacy Bluespec checkouts remain opt-in.
git submodule update --init compiler/step_perf_ir hardware/bsc-contrib step_tl
git -C step_tl submodule update --init step_perf_ir
# step_tl/step-perf is only needed for `-s` (golden step_perf simulation) and
# may reference an upstream commit unavailable on the public remote.
if ! git -C step_tl submodule update --init step-perf; then
  echo "Warning: optional submodule step_tl/step-perf could not be checked out (only needed for -s)." >&2
fi
python3 hardware/sim/dam/setup_dam.py

echo "Dependencies initialized under: $ROOT"
