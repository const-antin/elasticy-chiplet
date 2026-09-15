#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
export LC_ALL=C

indexed_build=${ADDRESS_STREAM_BUILD:-$(mktemp -d "${TMPDIR:-/tmp}/indexed-pulse-tests.XXXXXX")}
mkdir -p "$indexed_build"
indexed_paths="$(find src test -type d | tr '\n' ':'):res:+"
echo "Build artifacts: $indexed_build"

bsc -cpp -Xcpp -Wno-invalid-pp-token -u -sim -steps-warn-interval 1000000 \
  -bdir "$indexed_build" -simdir "$indexed_build" -info-dir "$indexed_build" \
  -p "$indexed_paths" test/SCU/elements/AddressStreamIndexedPulseTest.bsv \
  >"$indexed_build/compile.log" 2>&1 || { cat "$indexed_build/compile.log"; exit 1; }

for indexed_top in \
  mkAddressStreamIndexedPulseTest \
  mkAddressStreamIndexedPulseTriggerTest \
  mkAddressStreamAddressIsolationTest \
  mkAddressStreamIndexedPulseConfigTest
do
  bsc -sim -Xc++ -O0 -e "$indexed_top" \
    -bdir "$indexed_build" -simdir "$indexed_build" \
    -o "$indexed_build/$indexed_top" >"$indexed_build/$indexed_top.link.log" 2>&1 || {
      cat "$indexed_build/$indexed_top.link.log"
      exit 1
    }
  "$indexed_build/$indexed_top" >"$indexed_build/$indexed_top.log" 2>&1 || true
  cat "$indexed_build/$indexed_top.log"
  if ! rg -q '^PASS AddressStream IndexedPulse' "$indexed_build/$indexed_top.log" || \
     rg -q 'FAIL|timeout' "$indexed_build/$indexed_top.log"
  then
    exit 1
  fi
done
