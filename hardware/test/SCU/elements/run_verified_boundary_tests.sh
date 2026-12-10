#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
export LC_ALL=C
boundary_logs=$(mktemp -d "${TMPDIR:-/tmp}/verified-boundary-tests.XXXXXX")
echo "Logs: $boundary_logs"
for boundary_case in \
    SCU/Operators/BinaryMapLogicalBoundaryTest \
    SCU/Operators/FlatMapCounterTest \
    SCU/elements/UnifiedIOLiteralTest \
    SCU/elements/StreamEndIsolationTest \
    SCU/elements/AddressStreamVerifiedBoundaryTest; do
    boundary_top="mk${boundary_case##*/}"
    boundary_log="$boundary_logs/$boundary_top.log"
    make "TOPFILE=test/$boundary_case.bsv" "TOPMODULE=$boundary_top" \
        b_compile_mono b_link b_sim >"$boundary_log" 2>&1 || {
        tail -60 "$boundary_log"; exit 1;
    }
    rg '^PASS[: ]|^TEST SUCCESS:' "$boundary_log"
    # Bluesim $fatal may exit zero. Success requires a marker and no failure.
    if rg 'FAIL|ERROR:|timed out|timeout|^Error:' "$boundary_log"; then exit 1; fi
done
