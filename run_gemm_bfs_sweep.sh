#!/usr/bin/env bash
set -euo pipefail

RESULTS_DIR="results_gemm_bfs_sweep"
mkdir -p "$RESULTS_DIR"

PROGRAMS=("Fits" "Distributed" "Spills")
BFS_DEPTHS=(0 1 2)
TYPES_H="src/C_PMU/types.h"

ORIGINAL_BFS=$(grep -oP '(?<=#define BFS_DEPTH )\d+' "$TYPES_H")

for program in "${PROGRAMS[@]}"; do
    echo ""
    echo "========================================"
    echo "  Building program: CompiledGemm${program}"
    echo "========================================"
    make lightning TOPFILE="test/Programs/CompiledGemm${program}.bsv" TOPMODULE=mkPackedConfigsSmoke

    for depth in "${BFS_DEPTHS[@]}"; do
        echo ""
        echo "========================================"
        echo "  Running CompiledGemm${program} @ BFS_DEPTH=${depth}"
        echo "========================================"

        sed -i '' "s/^#define BFS_DEPTH [0-9]*/#define BFS_DEPTH ${depth}/" "$TYPES_H"

        outfile="${RESULTS_DIR}/CompiledGemm${program}_bfs${depth}.txt"
        make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest 2>&1 | tee "$outfile"

        echo ">>> Saved to ${outfile}"
    done
done

# Restore original BFS_DEPTH
sed -i '' "s/^#define BFS_DEPTH [0-9]*/#define BFS_DEPTH ${ORIGINAL_BFS}/" "$TYPES_H"

echo ""
echo "========================================"
echo "  All 9 runs complete!"
echo "  Results in ${RESULTS_DIR}/"
echo "  BFS_DEPTH restored to ${ORIGINAL_BFS}"
echo "========================================"
ls -la "$RESULTS_DIR"/
