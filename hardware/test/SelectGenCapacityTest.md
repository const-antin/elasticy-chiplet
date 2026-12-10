# SelectGen long-stream regression

This test uses the production unified `mkReconfigurableIOUnit` wrapper,
pipeline FIFOs, and the current `AddressStreamFile` adapter. It verifies every
128-bit selector and stop rank for 128- and 256-entry streams, including expert
bits 56 through 59, then requires exactly one End and the IO completion bit.

The current adapter reads each requested word directly from the file and has no
256-entry preload-table contract. There is therefore no 260-entry rejection
case. A separate truncated 64-line fixture must fail when a 128-entry shape
tries to read beyond EOF.

`AddressStreamFile` reopens the file and seeks from its beginning for every
word. At 128 bits, 256 entries require about
`33 * sum(0..255) = 1,077,120` seek cycles plus digit transfer and handshake
cycles. The focused watchdog is 1,500,000 cycles; the old 4,000-cycle preload
budget is invalid for this adapter.

```sh
make b_compile b_link TOPFILE=test/SelectGenCapacityTest.bsv TOPMODULE=mkSelectGenCapacityTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=1' \
  B_SIM_BUILD_DIR=build/selectgen-stream BIN_DIR=build/selectgen-stream/bin
mkdir -p build/selectgen-stream/fixture
python3 - <<'PY'
from pathlib import Path
values = [(1 << (56 + i % 4)) | (i + 1) for i in range(256)]
Path('build/selectgen-stream/fixture/4.hex').write_text(
    ''.join(f'{value:032x}\n' for value in values)
)
Path('build/selectgen-stream/fixture/5.hex').write_text(
    ''.join(f'{value:032x}\n' for value in values[:64])
)
PY
cd build/selectgen-stream/fixture
../bin/mkSelectGenCapacityTest_b_sim
../bin/mkSelectGenCapacityTest_b_sim +backpressure
../bin/mkSelectGenCapacityTest_b_sim +full
../bin/mkSelectGenCapacityTest_b_sim +full +backpressure
../bin/mkSelectGenCapacityTest_b_sim +truncated
```

The four complete-file cases must print PASS and no FAIL. The truncated case
must report `AddressStreamFile: short or malformed hex word` and must not print
PASS. Bluesim can exit zero on a deliberate failure, so inspect output text.
