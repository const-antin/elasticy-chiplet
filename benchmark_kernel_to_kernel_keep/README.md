# `kernel_over_kernel_keep` benchmarks

This directory holds Bluespec `PackedConfigs.bsv` variants of the same fused graph, one subdirectory per **dynamic size** `dyn_size`. The suffix on each folder (`kernel_over_kernel_keep_oc_<N>`) is that `N` (e.g. 32, 64, …, 1024).

## Symbolic GEMM shape

These workloads are defined to correspond to a **batched GEMM** in the symbolic / compiler front-end with:

```rust
let batch_size = 16 * dyn_size / hardware_tile_size;
let ts = [SymTileDim::Static(i), SymTileDim::Static(i)];
```

- **`dyn_size`**: matches the `oc_<N>` label, i.e. `N` in `kernel_over_kernel_keep_oc_N`.
- **`hardware_tile_size`**: side length of a hardware tile in elements. In this tree it is **`TILE_SIZE_C`** from `src/C_PMU_v2/common_types.h` (currently **4**), reflected in BSV as `TILE_SIZE` in `src/Parameters.bsv`.
- **`i`**: static symbolic tile extent on both operand/result axes in `ts`. In the packed configs here, `i` scales with `dyn_size` as **`i = dyn_size / 16`** (the same factor that appears in the cubic `tensor_shape` / `out_shape` extents for the larger variants, e.g. 4×4×4 for `oc_64`, 8×8×8 for `oc_128`).

So, with `hardware_tile_size = 4`:

| Folder (`oc_N`) | `dyn_size` | `i` (`dyn_size / 16`) | `batch_size` (`16 * dyn_size / 4`) |
|-------------------|------------|------------------------|-------------------------------------|
| `kernel_over_kernel_keep_oc_32` | 32 | 2 | 128 |
| `kernel_over_kernel_keep_oc_64` | 64 | 4 | 256 |
| `kernel_over_kernel_keep_oc_128` | 128 | 8 | 512 |
| `kernel_over_kernel_keep_oc_256` | 256 | 16 | 1024 |
| `kernel_over_kernel_keep_oc_512` | 512 | 32 | 2048 |
| `kernel_over_kernel_keep_oc_1024` | 1024 | 64 | 4096 |

The smallest case (`oc_32`) uses degenerate 2×1×1-style linear read shapes in `PackedConfigs.bsv` while still following the same scaling intent for `batch_size` and `i` as above.

## Build / top module

Each `PackedConfigs.bsv` package is built as smoke / system tests with:

- `TOPFILE=benchmark_kernel_to_kernel_keep/kernel_over_kernel_keep_oc_<N>/PackedConfigs.bsv`
- `TOPMODULE=mkPackedConfigsSmoke` (config encoding smoke) or the full hetero system test target used in your `Makefile` flow.

## Implementation note

The `ReconfigurableMATMUL_0PRE_0POST` groups in these configs wire **`BinaryMap` + `Accumulate`** in hardware (see each `PackedConfigs.bsv`). The **symbolic** characterization above is the intended GEMM/batch/tile shape from the front end; the exact fused op on the MMU/CU path is defined in those config structs and the simulator’s `write_config` output.
