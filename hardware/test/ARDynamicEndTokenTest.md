# Dynamic reader End with pipeline FIFOs

The shared MoE run showed dynamic weight readers with input End present, no output End, and their IO done bit false. This version uses the current unified `mkReconfigurableIOUnit` and the pipeline FIFOs used by its production wrapper.

`file_path_id = -1` selects the current file adapter's deterministic synthetic read response. The burst cases therefore check two zero payloads as well as their physical and logical stop ranks. The empty cases exercise a delayed trailing End without issuing memory reads.

```sh
make b_compile b_link TOPFILE=test/ARDynamicEndTokenTest.bsv TOPMODULE=mkARDynamicEndTokenTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=1' \
  B_SIM_BUILD_DIR=build/ar-dynamic-end BIN_DIR=build/ar-dynamic-end/bin
build/ar-dynamic-end/bin/mkARDynamicEndTokenTest_b_sim
build/ar-dynamic-end/bin/mkARDynamicEndTokenTest_b_sim +burst
build/ar-dynamic-end/bin/mkARDynamicEndTokenTest_b_sim +backpressure
build/ar-dynamic-end/bin/mkARDynamicEndTokenTest_b_sim +burst +backpressure
```

The default stream is empty; `+burst` supplies one trigger generating two tiles. All use pipeline FIFOs and read-only credit grants. Each run checks data count and stop ranks, exactly one End after the data, and the IO completion bit. Require PASS and no FAIL, rather than relying on Bluesim exit status.
