#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# First-party components are ordinary monorepo directories. Initialize only
# build dependencies; optional FPGA/legacy Bluespec checkouts remain opt-in.
git submodule update --init hwsim/step_perf_ir step_tl/step_perf_ir
git submodule update --init --recursive elasticy/bsc-contrib step_tl/step-perf

echo "Dependencies initialized under: $ROOT"
