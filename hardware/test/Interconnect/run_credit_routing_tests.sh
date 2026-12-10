#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export LC_ALL=C
credit_build=${CREDIT_ROUTING_BUILD:-$(mktemp -d "${TMPDIR:-/tmp}/credit-routing-tests.XXXXXX")}
credit_paths="$(find src test -type d | tr '\n' ':'):res:+"
credit_bsc=${BSC:-bsc}
echo "Build artifacts: $credit_build"
for credit_test in VCCreditRoutingTest VCDataXYRoutingTest SwitchBoxFullTest; do
    "$credit_bsc" -cpp -Xcpp -Wno-invalid-pp-token -u -sim -aggressive-conditions \
        -steps-warn-interval 1000000 -bdir "$credit_build" \
        -simdir "$credit_build" -info-dir "$credit_build" -p "$credit_paths" \
        "test/Interconnect/$credit_test.bsv" >"$credit_build/$credit_test.compile.log" 2>&1 || {
        cat "$credit_build/$credit_test.compile.log"; exit 1;
    }
    "$credit_bsc" -sim -Xc++ -O0 -e "mk$credit_test" \
        -bdir "$credit_build" -simdir "$credit_build" \
        -o "$credit_build/$credit_test" >"$credit_build/$credit_test.link.log" 2>&1 || {
        cat "$credit_build/$credit_test.link.log"; exit 1;
    }
    "$credit_build/$credit_test" >"$credit_build/$credit_test.log" 2>&1
    cat "$credit_build/$credit_test.log"
    if ! rg -q 'PASS' "$credit_build/$credit_test.log" || \
        rg -qi 'FAIL|timeout' "$credit_build/$credit_test.log"; then exit 1; fi
done
