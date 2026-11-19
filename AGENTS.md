# Interconnect sizing

- The user has repeatedly specified **20 connections per physical link** for local connection tables. Preserve this local bound when enlarging the fabric.
- Do not size every local interconnect table from the total number of fabric source ports or DAM instances. A larger fabric does not imply more connections on each physical link.
- Distinguish connection bookkeeping from waiting setup requests. Queue bounds must follow local contention; preserve fallback/retry and cancellation behavior, and check overflow and hardware completion when changing capacity.

# GPT-OSS sweep interpretation

- The BS=1, ISL=131072 neighbor sweep measures one complete **full-attention** GPT-OSS layer (`layer_index=1`, zero-based), not an average layer or the whole model.
- GPT-OSS-120B alternates 128-token sliding-window and full attention (18 of each across 36 layers). Sliding-window layers have not been measured in this sweep.
- Preserve this scope in reported cycles/utilization and whole-model estimates. Do not multiply the full-attention layer timing by 36 and present it as measured whole-model latency; measure or separately model both layer types.

# Bluesim build performance memory

- Before changing or restarting a large Bluesim build, read [FAST_BUILD_NOTES.txt](investigations/hierarchical-interconnect/FAST_BUILD_NOTES.txt). It records the compact traces, tile boundaries, parallel BSV compilation, two BSC algorithm fixes, and targeted `-O0`/CSE workaround that produced the full model. Preserve completed artifacts and record per-source optimization overrides.

# IO PMU default

- Eligible FIFO/passthrough IO configurations double-buffer inside the existing PMU SRAM by default. Keep total data capacity approximately unchanged; do not add large pre-PMU prefetch FIFOs.
- Retain separate input/output contexts, frame ownership and backpressure. A ready successor may start after input End and input transport close; old output ownership lasts through output End and transport retirement.
- Preserve explicit bounded FIFO limits and the serial fallback for replay, accumulation, shuffle, mixed programs and the cache backend. Do not claim the shared FIFO path supports those configurations.
- See `docs/io-pmu-shared-storage.md` and the `run_io_pmu_shared_*` runners for capacity, timing and folded-GEMV checks.
