#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../elasticy"
export LC_ALL=C
probe_build=${ISSUE64_BUILD:-/tmp/issue64-probes}
mkdir -p "$probe_build"
probe_paths="$(find src test -type d | tr '\n' ':'):res:../investigations/issue64:+"
for probe in "$@"; do
    bsc -cpp -Xcpp -Wno-invalid-pp-token -u -sim -aggressive-conditions \
        -steps-warn-interval 1000000 -bdir "$probe_build" \
        -simdir "$probe_build" -info-dir "$probe_build" -p "$probe_paths" \
        "../investigations/issue64/$probe.bsv" >"$probe_build/$probe.compile.log" 2>&1 || {
        tail -60 "$probe_build/$probe.compile.log"; exit 1;
    }
    bsc -sim -Xc++ -O0 -e "mk$probe" -bdir "$probe_build" -simdir "$probe_build" \
        -o "$probe_build/$probe" >"$probe_build/$probe.link.log" 2>&1 || {
        tail -60 "$probe_build/$probe.link.log"; exit 1;
    }
    "$probe_build/$probe" | tee "$probe_build/$probe.log"
    rg -q PASS "$probe_build/$probe.log"
    ! rg -q FAIL "$probe_build/$probe.log"
done
