#!/usr/bin/env bash
set -uo pipefail

TYPES_H="src/C_PMU/types.h"
ORIGINAL_BFS=$(grep '#define BFS_DEPTH' "$TYPES_H" | awk '{print $3}')

PROGRAMS=("Fits" "Distributed" "Spills")
EXPECTED=(6 24 32)
BFS_DEPTHS=(0 1 2)

OUTDIR="sweep_results"
mkdir -p "$OUTDIR"

PASS=0
FAIL=0

for depth in "${BFS_DEPTHS[@]}"; do
    sed -i '' "s/^#define BFS_DEPTH [0-9]*/#define BFS_DEPTH ${depth}/" "$TYPES_H"

    echo ""
    echo "=== Building HeteroSystem (BFS ${depth}) ==="
    make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest 2>&1 | tail -2

    for pi in 0 1 2; do
        program="${PROGRAMS[$pi]}"
        expected="${EXPECTED[$pi]}"

        echo ""
        echo "=== Building CompiledGemm${program} (BFS ${depth}) ==="
        make lightning TOPFILE="test/Programs/CompiledGemm${program}.bsv" TOPMODULE=mkPackedConfigsSmoke 2>&1 | tail -2

        outfile="${OUTDIR}/${program}_bfs${depth}.txt"
        make b_sim TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest 2>&1 > "$outfile"

        printer_count=$(grep -c "Printer received" "$outfile" || true)
        has_error=$(grep -c "ERROR:" "$outfile" || true)
        has_fatal=$(grep -c "fatal" "$outfile" || true)

        status="PASS"
        reason=""
        if [ "$has_error" -gt 0 ] || [ "$has_fatal" -gt 0 ]; then
            status="FAIL"
            reason="(ERROR/fatal found)"
            FAIL=$((FAIL+1))
        elif [ "$printer_count" -ne "$expected" ]; then
            status="FAIL"
            reason="(got ${printer_count} printer msgs, expected ${expected})"
            FAIL=$((FAIL+1))
        else
            PASS=$((PASS+1))
        fi

        echo "  ${program} BFS${depth}: ${status} - ${printer_count} printer msgs ${reason} -> ${outfile}"

        if [ "$status" = "FAIL" ]; then
            grep -E "ERROR:|fatal" "$outfile" | head -3
        fi
    done
done

sed -i '' "s/^#define BFS_DEPTH [0-9]*/#define BFS_DEPTH ${ORIGINAL_BFS}/" "$TYPES_H"

echo ""
echo "Results: ${PASS}/9 passed, ${FAIL}/9 failed"
echo "Outputs saved in ${OUTDIR}/"
ls -lh "$OUTDIR"/
