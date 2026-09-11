# Current validation result: PASS

The full 2x2 GRID_N=2 layer completed at cycle 63,631 (63,516 execution cycles) with scalar_bits=4 and O0. Both KV writers accepted 512 writes and emitted End; final writer159 emitted 16 tiles and End. All final output stop tokens and shape `[1,1,2,8]` match DFSIM. Tensor reads use file_path_id=-1; control metadata90/91/92 stays real. Set `DAM_MOCK_TENSOR_WRITES=1` while tensor output files are deferred. This preserves write requests, file IDs and AW events; it does not validate tensor file contents.

The stall was caused by `write_end` firing without action for ordinary active data and taking priority over the file adapter. Its guard now excludes those no-op cases. The 16 address-stream cases and focused real/mocked file probe pass. Evidence: `docs/validation/pr11-full-layer-fixed-2026-09-10/`.

Reproduce:
```sh
DAM_MOCK_TENSOR_WRITES=1 DAM_BUILD_JOBS=8 CARGO_NET_OFFLINE=true python scripts/run_flow.py dynamic_combined_elasticy -e --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 --elasticy-backend dam --dam-scalar-bits 4 --dam-opt-level 0 --dam-max-cycles 100000 --dam-timeout-secs 1800 --out-dir example/out/pr11-full-layer
```

Earlier investigation follows; pending/failure descriptions below are historical.

# Local PR11 integration validation

The full layer is being validated before integrating into codex/dam-backend-integration. Tensor payloads may be mocked; selectors and integer control metadata remain real.

`HWSIM_BSV_MOCK_TENSOR_READERS=1` during placement/code generation sets only Linear, Dynamic, Random and KV tensor reader file_path_id values to -1. The unified reader produces zero tiles through its ordinary address/control/shape engine. Writer IDs and every selector/metadata reader remain unchanged. This does not claim numerical tensor equivalence.

Reproduction after model build:

```sh
HWSIM_BSV_MOCK_TENSOR_READERS=1 HWSIM_PLACER_SEED=42 python scripts/run_flow.py dynamic_combined_elasticy -p --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 --out-dir example/out/pr11-full-layer
DAM_BUILD_JOBS=8 python scripts/run_flow.py dynamic_combined_elasticy -e --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 --elasticy-backend dam --dam-scalar-bits 4 --dam-opt-level 0 --dam-max-cycles 100000 --dam-timeout-secs 1800 --out-dir example/out/pr11-full-layer
```

Metadata emission is 32-bit; legacy SelectGen regression uses an explicit 128-bit override. AW_TRACE/AW_END are restored at accepted writes and completed input streams. The preceding focused regressions passed. The new mock-reader test compares all configuration fields and permits only the intended reader file IDs to change.

## IO compilation regression

The PR's legacy ragged-file resolver accumulated an `eof` predicate across 64 unrolled entries. The full IO group remained in elaboration after more than 30 minutes of compiler CPU. A diagnostic removing only the file loader compiled in 69 seconds; retaining all 64 entries with independent per-entry EOF checks compiled in 75 seconds. The production fix reads the first character of each entry unconditionally and parses only non-EOF entries, preserving untouched default extents. The addressed read/write, 128-bit selector and short ragged-file regression passed, including all 62 default extents after EOF. Logs are in the validation workspace under validation-compile-diagnostic and validation-file-eof-test.

A competing MoE simulation caused substantial system contention during the investigation and has since exited. Neither its runtime nor the older unified-meta spike is part of this integration.

## DAM programming width

The unified configuration is 4237 bits, exceeding the previous 4096-bit bridge envelope. The build now uses an 8192-bit programming envelope (256 words) for either scalar width, with its width recorded in build_inputs.json. Native and Rust transports already negotiate the word count; no data-flit width or protocol change was needed. The fixed GRID_N=2, scalar4, O0 model built successfully with cache key 922fe8b94e99086eeae2c94fdb5b4fc519ff035fcf428aebd29648b078e9b76b. Full-layer hardware execution failed its 100000-cycle limit. No writer data or End events were produced; last logged interconnect data traffic was at cycle 5215. The runtime stall remains unresolved, so local integration has not been performed.

## Writer starvation diagnosed from HTML trace

Read `validation-visualizer/pr11-stall.html` directly and decoded its embedded `const nodes` / `const edges` arrays. Both KV writers had received controls and data, but the run emitted zero AW events. The compiled schedule gives `io1_unit_engine_write_end` priority over `io1_memory_start`. The former fired without action for every ordinary active write beat, preventing the memory rule from accepting it.

Narrowed the `write_end` guard to End tokens or excess data after control completion. `tests/run_address_write_file_probe.py` connects the real address engine to the production file adapter: the original rule hits its starvation watchdog; the fix writes exactly `00000011` and `00000022`, emits two AW_TRACE and one AW_END, and completes. Evidence: `validation-writer-starvation-red.log` and `validation-writer-starvation-green.log`. Review found no lost premature/excess EOF checks. Existing address-stream suite and full-layer rerun are pending; this is not yet evidence of a full-layer pass.
