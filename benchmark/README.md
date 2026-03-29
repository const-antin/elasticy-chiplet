# CGRA Kernel-over-Kernel Benchmark Configs

Bluespec configuration files for benchmarking **fused** (kernel-over-kernel) execution
versus **serial** (one-at-a-time) execution on a 9x10 heterogeneous CGRA mesh.

## Directory Layout

```
templates/                        Shared Bluespec template definitions
  Reconfigurable_Any.bsv          Union type over all templates
  Reconfigurable_IO_3META.bsv     IO tile (address reader/writer + 3 meta)
  Reconfigurable_PMU_3META_COMPUTE.bsv   PMU tile (bufferize + 3 meta)
  Reconfigurable_MATMUL_0PRE_0POST.bsv   MMU tile (matmul)
  Reconfigurable_COMPUTE_DIRECT.bsv      CU tile (compute/partition/reassemble)

lin_over_lin/                     y = Wx        over  y = Wx        (par=4, tile=128x128)
lin_lin_over_lin_lin/             y = Wb·(Wa·x) over  y = Wb·(Wa·x) (par=2, tile=64x64)
lin_square_over_lin_lin/          y = (Wx)^2    over  y = Wb·(Wa·x) (par=2, tile=128x128)
  fused/PackedConfigs.bsv         Both contexts overlapped on the same tiles
  ctx1/PackedConfigs.bsv          Context 1 only (same placement positions)
  ctx2/PackedConfigs.bsv          Context 2 only (same placement positions)

kernel_over_kernel_keep_oc_N/     Chained: k1 → bufferize → k2  (par=4, tile=64x4)
  fused/PackedConfigs.bsv         Both contexts, k2 triggered by k1
  (N = 64, 128, 256, ..., 32768 — same topology, varying problem size)
  No per-context BSV: contexts share data channels (k2 depends on k1).
```

## Instruction Counts

### Independent contexts (fused vs serial)

| Test                      | Fused | Ctx 1 | Ctx 2 |
|---------------------------|------:|------:|------:|
| `lin_over_lin`            |    96 |    48 |    48 |
| `lin_lin_over_lin_lin`    |    72 |    36 |    36 |
| `lin_square_over_lin_lin` |    70 |    34 |    36 |

### Chained contexts (fused only)

| Test (`kernel_over_kernel_keep_oc_N`) | Instructions |
|---------------------------------------|-------------:|
| All sizes (N = 64 .. 32768)           |           92 |

## How to Benchmark

### 1. Setup

Copy `templates/` into your Bluespec search path so the `Reconfigurable_*` packages
are found by `bsc`.  Each `PackedConfigs.bsv` file imports `Reconfigurable_Any`, which
in turn imports the four concrete template types.

### 2. Serial baseline

Load and run `ctx1/PackedConfigs.bsv`, measure wall-clock time **T1**.
Then load and run `ctx2/PackedConfigs.bsv`, measure wall-clock time **T2**.

**Serial total = T1 + T2**

Also measure reconfiguration time for the context switch:
- Time to drain the pipeline after ctx1 finishes
- Time to load ctx2 instructions

**Serial total (with reconfig) = T1 + T_reconfig + T2**

### 3. Fused (kernel-over-kernel)

Load and run `fused/PackedConfigs.bsv`, measure wall-clock time **T_fused**.

The fused config programs **both contexts onto the same physical tiles** in a single
instruction stream (context 2 first, context 1 second). The hardware executes them
as back-to-back configurations on shared resources with no reconfiguration gap.

### 4. Compare

- **Speedup** = (T1 + T_reconfig + T2) / T_fused
- **Overhead** = T_fused / max(T1, T2)  -- ideally close to 1.0

The fused version eliminates the reconfiguration penalty and allows the hardware to
pipeline both contexts through the same tiles. The placement positions are identical
across all three variants, so any performance difference is purely from the
fused-vs-serial execution model.

### 5. Chained kernel-over-kernel (kernel_over_kernel_keep_oc)

These configs have **connected contexts**: k1 computes and bufferizes its output,
then triggers k2 which reads k1's buffered result. Both run on the same tiles.
There is no serial baseline since k2 depends on k1's data -- they must be fused.

Sweep across problem sizes (N = 64, 128, ..., 32768) to measure how throughput
scales with the output-channel dimension while the fused pipeline topology stays fixed.

### 6. What to report

For independent-context tests, report:
- T1, T2, T_fused, T_reconfig
- Total cycles for serial vs fused
- Speedup and overhead ratios

For chained-context tests, report:
- T_fused at each problem size N
- Throughput (elements / cycle) vs N
- Any pipeline stalls or utilization differences observed
