# CGRA Kernel-over-Kernel Benchmark Configs (Overlap) — Small 2x2 Fabric

Bluespec configuration files for benchmarking **fused** (kernel-over-kernel) execution
versus **serial** (one-at-a-time) execution on a mini 6x5 heterogeneous CGRA mesh.

## Fabric (mini 6x5)

```
sw  IO  sw  IO  sw
IO  MMU PMU MMU PMU
sw  MU  CU  MU  CU
IO  MMU PMU MMU PMU
sw  MU  CU  MU  CU
sw  IO  PMU IO  PMU
```

## Directory Layout

```
templates/                        Shared Bluespec template definitions
lin_over_lin/                     y = Wx        over  y = Wx        (par=1, tile=128x128)
lin_lin_over_lin_lin/             y = Wb(Wa x)  over  y = Wb(Wa x)  (par=1, tile=64x64)
lin_square_over_lin_lin/          y = (Wx)^2    over  y = Wb(Wa x)  (par=1, tile=128x128)
  fused/PackedConfigs.bsv         Both contexts overlapped on the same tiles
  ctx1/PackedConfigs.bsv          Context 1 only (same placement positions)
  ctx2/PackedConfigs.bsv          Context 2 only (same placement positions)
```

## How to Benchmark

1. Copy templates/ into your Bluespec search path.
2. Serial: run ctx1/ -> T1, then ctx2/ -> T2. Serial total = T1 + T_reconfig + T2
3. Fused: run fused/ -> T_fused.
4. Speedup = (T1 + T_reconfig + T2) / T_fused
