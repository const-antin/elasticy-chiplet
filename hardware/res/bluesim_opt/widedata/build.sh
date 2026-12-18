#!/usr/bin/env bash
# Build optimized WideData runtime object files (Opt A + Opt D) into <out_dir>.
# Usage: build.sh <out_dir> [bluesim_include_dir]
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: $0 <out_dir> [bluesim_include_dir]" >&2
  exit 1
fi

OUT_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ $# -ge 2 ] && [ -n "$2" ]; then
  BLUESIM_INC="$2"
elif [ -n "${BLUESIM_INC:-}" ]; then
  BLUESIM_INC="${BLUESIM_INC}"
else
  BSC_BIN="$(command -v bsc || echo /Users/hossfeld/.local/opt/bsc/bin/bsc)"
  BLUESIM_INC="$(cd "$(dirname "$BSC_BIN")/../lib/Bluesim" && pwd)"
fi

CXX_BIN="${CXX:-c++}"
CXXFLAGS=(-O3 -march=native -fPIC -Wno-unused -I"${SCRIPT_DIR}/include" -I"${BLUESIM_INC}")

mkdir -p "$OUT_DIR"

"$CXX_BIN" "${CXXFLAGS[@]}" -c "${SCRIPT_DIR}/mem_alloc_opt.cxx" -o "${OUT_DIR}/mem_alloc.o"
"$CXX_BIN" "${CXXFLAGS[@]}" -c "${SCRIPT_DIR}/wide_data_opt.cxx" -o "${OUT_DIR}/wide_data.o"
"$CXX_BIN" "${CXXFLAGS[@]}" -c "${SCRIPT_DIR}/prim_ops_opt.cxx" -o "${OUT_DIR}/prim_ops_opt.o"
