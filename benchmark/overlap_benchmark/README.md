# CGRA Kernel-over-Kernel Benchmark Configs (Overlap)

Bluespec configuration files for benchmarking **fused** (kernel-over-kernel) execution
versus **serial** (one-at-a-time) execution on a mini 6x5 heterogeneous CGRA mesh.

## Directory Layout

```
templates/                        Shared Bluespec template definitions
  Reconfigurable_Any.bsv          Union type over all templates
  Reconfigurable_IO_3META.bsv     IO tile (address reader/writer + 3 meta)
  Reconfigurable_PMU_3META_COMPUTE.bsv   PMU tile (bufferize + 3 meta)
  Reconfigurable_MATMUL_0PRE_0POST.bsv   MMU tile (matmul)
  Reconfigurable_COMPUTE_DIRECT.bsv      CU tile (compute/partition/reassemble)

lin_over_lin/                     y = Wx        over  y = Wx        (par=1, tile=128x128)
lin_lin_over_lin_lin/             y = Wb·(Wa·x) over  y = Wb·(Wa·x) (par=1, tile=64x64)
lin_square_over_lin_lin/          y = (Wx)²     over  y = Wb·(Wa·x) (par=1, tile=128x128)
  fused/PackedConfigs.bsv         Both contexts overlapped on the same tiles
  ctx1/PackedConfigs.bsv          Context 1 only (same placement positions)
  ctx2/PackedConfigs.bsv          Context 2 only (same placement positions)
```

## Fabric (mini 6x5)

```
sw  IO  sw  IO  sw
IO  MMU PMU MMU PMU
sw  MU  CU  MU  CU
IO  MMU PMU MMU PMU
sw  MU  CU  MU  CU
sw  IO  PMU IO  PMU
```

## How to Benchmark

### 1. Setup

Copy `templates/` into your Bluespec search path so the `Reconfigurable_*` packages
are found by `bsc`.

### 2. Serial baseline

Load and run `ctx1/PackedConfigs.bsv`, measure wall-clock time **T1**.
Then load and run `ctx2/PackedConfigs.bsv`, measure wall-clock time **T2**.

**Serial total = T1 + T_reconfig + T2**

### 3. Fused (kernel-over-kernel)

Load and run `fused/PackedConfigs.bsv`, measure wall-clock time **T_fused**.

### 4. Compare

- **Speedup** = (T1 + T_reconfig + T2) / T_fused
- **Overhead** = T_fused / max(T1, T2)
