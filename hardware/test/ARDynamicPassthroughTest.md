# Dynamic reader must not duplicate unrelated passthrough lanes

This current unified IO-wrapper test supplies one flit to an unclaimed physical lane while leaving the reader trigger lane empty for 24 cycles. Exactly one copy must emerge. It then supplies a below-threshold trigger (which must be consumed without output), optionally one qualifying trigger, and End. Pipeline FIFOs reproduce the shared simulator's wrapper behavior, and `file_path_id = -1` makes qualifying reads return deterministic zero payloads.

The old reader could duplicate passthrough while its trigger lane was empty because its acceptance query inherited a trigger-present guard. The unified engine avoids that coupling with independent per-lane classify, passthrough, and dequeue rules; this regression protects that behavior without restoring the retired reader.

```sh
make b_compile b_link TOPFILE=test/ARDynamicPassthroughTest.bsv TOPMODULE=mkARDynamicPassthroughTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=1' \
  B_SIM_BUILD_DIR=build/ar-dynamic-passthrough BIN_DIR=build/ar-dynamic-passthrough/bin
build/ar-dynamic-passthrough/bin/mkARDynamicPassthroughTest_b_sim
build/ar-dynamic-passthrough/bin/mkARDynamicPassthroughTest_b_sim +burst
build/ar-dynamic-passthrough/bin/mkARDynamicPassthroughTest_b_sim +backpressure
build/ar-dynamic-passthrough/bin/mkARDynamicPassthroughTest_b_sim +burst +backpressure
```

Require PASS and no FAIL in every run. Each verifies exactly one passthrough copy, the expected reader data count and stop ranks, exactly one End, and the reader completion bit. Bluesim can exit zero on `$finish(1)`, so exit status alone is insufficient.
