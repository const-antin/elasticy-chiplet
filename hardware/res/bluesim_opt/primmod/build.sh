#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <out_dir> [extra_include_dir]" >&2
  exit 1
fi

OUT_DIR="$1"
EXTRA_INC="${2:-}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CXX="${CXX:-c++}"

# Locate BSC Bluesim include directory
if [ -n "${BSC_BLUESIM_INC:-}" ] && [ -d "$BSC_BLUESIM_INC" ]; then
  BLUESIM_INC="$BSC_BLUESIM_INC"
elif [ -n "$EXTRA_INC" ] && [ -f "$EXTRA_INC/bluesim_kernel_api.h" ]; then
  BLUESIM_INC="$EXTRA_INC"
elif command -v bsc >/dev/null 2>&1; then
  BSC_BIN="$(command -v bsc)"
  BSC_ROOT="$(cd "$(dirname "$BSC_BIN")/.." && pwd)"
  BLUESIM_INC="$BSC_ROOT/lib/Bluesim"
elif [ -d "/Users/hossfeld/.local/opt/bsc/lib/Bluesim" ]; then
  BLUESIM_INC="/Users/hossfeld/.local/opt/bsc/lib/Bluesim"
else
  echo "Error: cannot locate BSC Bluesim include directory (set BSC_BLUESIM_INC)" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

INC_FLAGS=("-I$SCRIPT_DIR/include")
if [ -n "$EXTRA_INC" ] && [ "$EXTRA_INC" != "$BLUESIM_INC" ]; then
  INC_FLAGS+=("-I$EXTRA_INC")
fi
INC_FLAGS+=("-I$BLUESIM_INC")

"$CXX" -O3 -march=native -fPIC -D_FILE_OFFSET_BITS=64 \
  -Wno-unused -Wno-uninitialized \
  "${INC_FLAGS[@]}" \
  -c "$SCRIPT_DIR/primmod_inst.cxx" \
  -o "$OUT_DIR/primmod_inst.o"
