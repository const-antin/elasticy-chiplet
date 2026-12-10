#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Initialize the STeP frontend and build dependencies at their recorded pins.
# Optional FPGA/legacy Bluespec checkouts remain opt-in.
git submodule update --init compiler/step_perf_ir
git submodule update --init --recursive hardware/bsc-contrib step_tl

echo "Dependencies initialized under: $ROOT"
