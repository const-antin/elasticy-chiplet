# CGRA Kernel-over-Kernel Benchmark Configs (Overlap)

Bluespec configuration files for benchmarking **fused** (kernel-over-kernel) execution
versus **serial** (one-at-a-time) execution on a 10x9 heterogeneous CGRA mesh.

## Directory Layout

```
templates/                        Shared Bluespec template definitions
  Reconfigurable_Any.bsv          Union type over all templates
  Reconfigurable_IO_3META.bsv     IO tile (address reader/writer + 3 meta)
  Reconfigurable_PMU_3META_COMPUTE.bsv   PMU tile (bufferize + 3 meta)
  Reconfigurable_MATMUL_0PRE_0POST.bsv   MMU tile (matmul)
  Reconfigurable_COMPUTE_DIRECT.bsv      CU tile (compute/partition/reassemble)

lin_over_lin/                     y = Wx        over  y = Wx        (par=1, tile=128x128)
lin_lin_over_lin_lin/             y = Wb(Wa x)  over  y = Wb(Wa x)  (par=1, tile=64x64)
lin_square_over_lin_lin/          y = (Wx)^2    over  y = Wb(Wa x)  (par=1, tile=128x128)
  fused/PackedConfigs.bsv         Both contexts overlapped on the same tiles
  ctx1/PackedConfigs.bsv          Context 1 only (same placement positions)
  ctx2/PackedConfigs.bsv          Context 2 only (same placement positions)
```

## How to Benchmark

### 1. Setup
Copy templates/ into your Bluespec search path.

### 2. Serial baseline
Run ctx1/PackedConfigs.bsv -> T1, then ctx2/PackedConfigs.bsv -> T2.
Serial total = T1 + T_reconfig + T2

### 3. Fused
Run fused/PackedConfigs.bsv -> T_fused.

### 4. Compare
Speedup = (T1 + T_reconfig + T2) / T_fused
