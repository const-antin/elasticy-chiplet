#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
export LC_ALL=C
address_build=$(mktemp -d "${TMPDIR:-/tmp}/addressstream-tests.XXXXXX")
address_paths="$(find src test -type d | tr '\n' ':'):res:+"
echo "Build artifacts: $address_build"
bsc -cpp -Xcpp -Wno-invalid-pp-token -u -sim -steps-warn-interval 1000000 \
  -bdir "$address_build" -simdir "$address_build" -info-dir "$address_build" \
  -p "$address_paths" test/SCU/elements/AddressStreamTest.bsv >"$address_build/compile.log" 2>&1 || { cat "$address_build/compile.log"; exit 1; }
address_failed=0
for address_top in mkAddressStreamTest mkAddressStreamModesTest mkAddressStreamConfigTest mkAddressStreamInvalidBitsTest mkAddressStreamControlEOFTest mkAddressStreamStopUnderflowTest mkAddressStreamPrematureEOFTest mkAddressStreamAddressOverflowTest mkAddressStreamExcessWriteTest mkAddressStreamRaggedLogicalTest mkAddressStreamRaggedPulseTest mkAddressStreamRaggedKVTest mkAddressStreamNestedRaggedTest mkAddressStreamNarrowTransposeTest mkAddressStreamEmptyRaggedReadTest mkAddressStreamEmptyRaggedWriteTest; do
  bsc -sim -Xc++ -O0 -e "$address_top" -bdir "$address_build" -simdir "$address_build" \
    -o "$address_build/$address_top" >"$address_build/$address_top.link.log" 2>&1 || { cat "$address_build/$address_top.link.log"; exit 1; }
  "$address_build/$address_top" >"$address_build/$address_top.log" 2>&1 || true
  cat "$address_build/$address_top.log"
  case "$address_top" in
    mkAddressStreamInvalidBitsTest) address_expected='AddressStream invalid bits_per_beat';;
    mkAddressStreamControlEOFTest) address_expected='AddressStream mismatched control EOF';;
    mkAddressStreamStopUnderflowTest) address_expected='AddressStream stop rank underflow/overflow';;
    mkAddressStreamPrematureEOFTest) address_expected='AddressStream premature write EOF';;
    mkAddressStreamAddressOverflowTest) address_expected='AddressStream address overflow';;
    mkAddressStreamExcessWriteTest) address_expected='AddressStream excess write data';;
    mkAddressStreamNarrowTransposeTest) address_expected='AddressStream transpose requires full Tile';;
    *) address_expected='PASS AddressStream';;
  esac
  if ! rg -q "$address_expected" "$address_build/$address_top.log"; then address_failed=1; fi
  if rg -q 'FAIL|timeout' "$address_build/$address_top.log"; then address_failed=1; fi
done
exit "$address_failed"
