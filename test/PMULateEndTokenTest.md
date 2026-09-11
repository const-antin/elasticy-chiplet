# PMU end-token timing regression

The combined attention/MoE run stalled downstream of PMU `(29,5)`: the accumulating buffer consumed 256 data tiles followed by End, emitted 32 data tiles, and consumed its feedback End, but never emitted data End. The last data acknowledgement preceded input End, so `isFinalDataBeat` could not detect closure and no later acknowledgement retried it.

This test uses the same nonparallel accumulating buffer shape. By default it waits until all 32 output tiles have drained before sending input End. Before the fix it reports `FAIL: late input End lost after all 32 data tiles drained`. The fixed implementation waits for both streams to close and outstanding reads to drain, then announces End once.

Build from the Elasticy directory:

```sh
make b_compile b_link TOPFILE=test/PMULateEndTokenTest.bsv TOPMODULE=mkPMULateEndTokenTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=1' \
  B_SIM_BUILD_DIR=build/pmu-late-end BIN_DIR=build/pmu-late-end/bin
```

Run each timing variant:

```sh
build/pmu-late-end/bin/mkPMULateEndTokenTest_b_sim
build/pmu-late-end/bin/mkPMULateEndTokenTest_b_sim +early_end
build/pmu-late-end/bin/mkPMULateEndTokenTest_b_sim +backpressure
build/pmu-late-end/bin/mkPMULateEndTokenTest_b_sim +early_end +backpressure
```

Each must print PASS and no FAIL. Bluesim can exit zero after `$finish(1)`, so exit status alone is insufficient. The checks enforce 32 outputs, their stop-token levels, no early End, and no duplicate End. Backpressure throttles feedback and output consumption independently. `+early_end` sends End immediately after the input data rather than waiting for output drain.
