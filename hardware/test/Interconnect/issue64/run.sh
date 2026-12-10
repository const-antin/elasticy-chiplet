#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
export LC_ALL=C
probe_build=${ISSUE64_BUILD:-/tmp/issue64-probes}
mkdir -p "$probe_build"
cc -fPIC -c dpi/test_exit.c -o "$probe_build/test_exit.o"
probe_paths="$(find src test -type d | tr '\n' ':'):res:test/Interconnect/issue64:+"
for probe in "$@"; do
    probe_source="test/Interconnect/issue64/$probe.bsv"
    if [[ ! -f "$probe_source" ]]; then probe_source="test/Interconnect/$probe.bsv"; fi
    bsc +RTS -K3G -RTS -cpp -Xcpp -Wno-invalid-pp-token -u -sim -aggressive-conditions \
        -D CHIPLET_SYSTEM -D SIM_SCALAR_BITS=4 -steps-warn-interval 1000000 -bdir "$probe_build" \
        -simdir "$probe_build" -info-dir "$probe_build" -p "$probe_paths" \
        "$probe_source" >"$probe_build/$probe.compile.log" 2>&1 || {
        tail -60 "$probe_build/$probe.compile.log"; exit 1;
    }
    bsc -sim -Xc++ -O0 -e "mk$probe" -bdir "$probe_build" -simdir "$probe_build" \
        -o "$probe_build/$probe" "$probe_build/test_exit.o" >"$probe_build/$probe.link.log" 2>&1 || {
        tail -60 "$probe_build/$probe.link.log"; exit 1;
    }
    "$probe_build/$probe" | tee "$probe_build/$probe.log"
    rg -q PASS "$probe_build/$probe.log"
    ! rg -q FAIL "$probe_build/$probe.log"
done
