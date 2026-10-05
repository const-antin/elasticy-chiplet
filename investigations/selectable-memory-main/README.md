# Combined selectable-memory qualification

Integration branch: `integration/selectable-memory-main`; production source at `edd3d4dc` (the following runner/evidence commits do not change hardware). Local macOS arm64, BSC 2025.07. PR #112 is excluded.

The combined native runner is `scripts/run_memory_integration_regressions.py`. It compiles shared libraries once per selected backend and records source digests before and after execution. `native-shared-builds.json` records 39 passing cases: PMU/cache passthrough throughput, PMU/cache 256-head diagnostics, 16 End variants per backend, and three cache Shuffle-close modes. Both throughput probes produce 256 payloads in 256 cycles with zero gaps, ordering errors, or boundary errors. PMU first/last cycles match the earlier main baseline (1155/1410). This is a diagnostic throughput comparison, not a Qwen performance measurement.

`cache-wraparound.json` records four current-source cases: hints on/off, each with two leases and 65,793 checked payloads, quiet tail, metadata, and a held full window followed by resume. The selected production cache is nonblocking L1/banked L2. Zero backing reads in the small all-hit hints-on case are permitted only with the fixture's explicit hit/dead-drop accounting; hints-off cases require real backing traffic.

`dynamic-zero-statistics.json` records four real native module exits of zero: nonblocking L1, off-chip memory, legacy L2 statistics, and bypass L2 statistics. The legacy module is tested for the statistics repair; production selection uses banked L2.

`current-grant-bridge.json` records six masks passed through the actual C++ bridge and Bluesim decoder for the published eight-client ABI. Experimental 28-client v7 receipts and its narrowly scoped patch remain under `../cache-l2-grant-v7-review`; these are distinct protocols. This receipt does not qualify the experimental wide-mask ABI.

`log-receipts.json` records raw log digests and compact results: 155 focused Python checks, 33 Rust compiler checks, 27 Rust DAM/runtime checks, throughput and 256-head diagnostics. Full temporary logs are under `/tmp/elasticy-memory-validation`; their digests identify the execution receipts.

Local Qwen shared-run qualification is pending. It uses the real tiny-Qwen placement and instruction encoding, four-bit simulated scalars and mocked external tensor input/output. It tests control/termination and selected-memory integration, not numerical model accuracy or application speed.
