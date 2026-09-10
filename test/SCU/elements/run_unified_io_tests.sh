#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
unified_logs=$(mktemp -d "${TMPDIR:-/tmp}/unified-io-tests.XXXXXX")
echo "Logs: $unified_logs"
for unified_top in UnifiedIOWrapperTest UnifiedIOCreditTest UnifiedIOLiteralTest AddressStreamFileTest; do
    unified_source=$unified_top
    if [[ $unified_top == UnifiedIOCreditTest ]]; then unified_source=UnifiedIOWrapperTest; fi
    make "TOPFILE=test/SCU/elements/$unified_source.bsv" "TOPMODULE=mk$unified_top" \
        b_compile_mono b_link b_sim >"$unified_logs/$unified_top.log" 2>&1 || {
        tail -60 "$unified_logs/$unified_top.log"; exit 1;
    }
    rg "^PASS " "$unified_logs/$unified_top.log"
    if rg -i 'timeout|^Error:|^FAIL' "$unified_logs/$unified_top.log"; then exit 1; fi
done
