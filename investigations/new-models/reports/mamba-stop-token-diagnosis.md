# Mamba stop-token diagnosis

## Validation distinction

The selected candidates passed the native STEP numerical simulator and compiler placement. The full lowered dfsim runs previously timed out; they were not successful numerical/hardware validation. A release-build dfsim `BinaryMap` also used `debug_assert_eq!` for physical stop-token equality. That assertion disappears in release builds, while Bluespec checks the same condition unconditionally.

A focused release regression reproduced that validation gap: a two-input map receiving `st=0` and `st=2` reported success. The simulator check is now unconditional. Different logical `t_st` values remain allowed when physical `st` agrees, matching the existing BSV contract.

## Two distinct mappings and failures

### Latest 6,952-cycle mapping

- Candidate: `artifacts/hierarchical-models/compact-stages/mamba-output8`.
- Hardware run: `pnr-seed2/dam/run-scyteomk/chip_9.log`.
- Location `(x=3,y=5)`, stream 1, order index 1: causal convolution phase 2.
- Placement group 154, GEMM node 191; buffer 822 stores one tile and repeats 48 times.
- Hardware operands carry `(st,t_st)=(0,0)` and `(2,3)`.
- A strict lowered dfsim run of the exact same protobuf independently fails at GEMM 191 with `st=0` versus `st=2` (before the axis fix).

The row partition of a `[1536,16]` logical tile into `[768,16]` tiles lowers through the vector-retile path. That path flattens both physical axes, reshapes the remaining vector, then unconditionally uses `Promote(rank=1)`. This restores a singleton **row** axis, appropriate for column partitioning. Row partitioning needs its singleton **column** axis restored with `Promote(rank=0)`. Otherwise each one-tile row is incorrectly marked `st=0`; the GEMM's replay operand correctly marks its complete row `st=2` after promotion.

The targeted fix changes the final promote rank only for `split_row=true`. It does not remove stop-token checks or change synthesis boundaries.

### Earlier 9,055-cycle mapping

- Candidate: `artifacts/hierarchical-models/deferred-gate/mamba-sp4-gate2`.
- Hardware run: `pnr-seed2/dam/run-s045t4nf/chip_7.log`.
- Location `(x=7,y=3)`, stream 0, phase 1; placement group 110, GEMM 88.
- Mirrored input-projection GEMM 46 exhibits the same lowered simulator mismatch.

A fresh lowered dfsim trace reproduces `st 0 vs 2` at nodes 46 and 88 starting at cycle 12,835. The release executable continued past these mismatches and subsequently failed at stream-End synchronization.

A single TP4 projection (`1536×768` multiplied by transposed `16×768`) reproduces this without any recurrence. Its multi-row column partition takes the scalar `RetileStreamify(1)` plus `AccumRetileCol` path. Weight-side row boundaries are absent while the activation replay terminates every 12 tiles. This is a separate column-retile lowering defect in the earlier mapping; the latest mapping reaches phase 2 before failing.

## Reproducible checks

- `cargo test --release --test binary_map_stop_tokens`
- `cargo test --release --test retile_vector_stop_tokens`

The retile regression lowers a source reader and a real RetileStreamify node, then checks the resulting stream against an independently specified target-shape reader through a strict BinaryMap. Both row and column directions are covered.

Hardware completion and full-model lowered simulation remain required after the compiler fix. The native 6,952-cycle estimate is not a hardware result.

## Follow-on row merge correction

With row splitting corrected, strict dfsim progressed past GEMM 191 and reported phase-4 transpose GEMMs 312/268, initially `st=1` versus `st=0`. A minimal `AccumRetileRow` case reproduced missing inner row boundaries. The previous full-tile lowering used an inverse parallel retile, even though concatenated row tiles were already in row-major order. That inverse strips inner stop levels from an input that was never block-shuffled.

For rank-1 row concatenation of whole physical row tiles, the replacement is `Flatten(rank=2)`: consume the logical chunk axis, retaining physical column boundaries and higher outer groups. An intermediate reshape-based probe preserved the chunk axis and produced an extra final boundary; tracing that probe identified the need to consume the axis, consistent with STEP `Accum` semantics. The regression uses a legal `[outer, chunks]` input and independent `[outer, combined_rows, physical_cols]` output reader, including multiple outer groups and one/two physical columns.

This change removes an unnecessary PMU reorder from each matching row concatenation. Full-model completion is still being checked; these are compiler correctness improvements, not hardware timing measurements.

After consuming the row-concatenation axis correctly, phase-4 GEMMs 312/268 no longer report their previous mismatch. The next failure is delta-projection GEMM 293, whose `[1536,48]` weight rows are partitioned into `[384,48]` shards. This matrix has multiple physical columns, so the old compiler still scalarized it. A separate `[64,48] -> [32,48]` row-partition regression reproduces the wrong boundary (`st=1` versus expected `st=2`). The tile-aligned row partition now lowers directly to `Flatten(rank=2)` followed by a physical-row `Reshape(rank=1)`. Column order and row boundaries remain intact; no scalar extraction or PMU accumulation is required.

## Verified outcome

With both tile-aligned row partition and concatenation paths corrected, the exact selected `mamba-output8` protobuf (SHA-256 `f59a801c32ebe9f666e941a0afb29d1e8e5ec3d506b8d5c5d071d9f68faf23f1`) completes lowered dfsim with unconditional physical stop checks: **exit 0**, **1,007 DAM contexts**, **5,238 simulator cycles**, no stop-token or End synchronization failures. All six targeted release regressions pass.

Evidence is saved under `artifacts/hierarchical-models/hardware-debug/mamba-output8-rows-fixed/`: `strict-dfsim.log`, `regressions.log`, and `validation.json`. Reader payloads in this lowered run are placeholders; its cycle count is not a measured hardware runtime or a replacement for the separately validated native numerical result. Fresh placement and hardware completion are the next gates.

### Placement gate remains open

The corrected graph requires fresh placement. Seed 2 (1M proposals) and seeds 1/3/4 (300k) miss phase 1 by one standalone PMU: 37 versus 36. Seed 5 (300k) fits phase 1 but misses recurrence phase 5: 38 versus 36. These are packing outcomes, not a failure of strict dfsim completion. A mapping or packing adjustment is needed before an integrated hardware run. Original selected graph and placement artifacts have been preserved.
