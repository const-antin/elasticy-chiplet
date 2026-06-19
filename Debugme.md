# Debugme — PMU deadlock on `PackedConfigs` (tiny_linear)

## Symptom

Running the `tiny_linear` packed-config program on the current version of elasticy,
the simulation makes progress and then **the memory units (PMUs) lock up / deadlock**

## How to reproduce

Run both steps from the **elasticy repo root**. `LC_ALL=C LANG=C` is required to keep
`bsc`/bluesim locale-clean.

```sh
# 1) Build (lightning mode) the packed-config smoke encoder for the program.
#    This compiles + validates the generated config package PackedConfigs.bsv.
LC_ALL=C LANG=C make lightning \
    TOPFILE=debug/PackedConfigs.bsv \
    TOPMODULE=mkPackedConfigsSmoke \
&& \
# 2) Build + run the heterogeneous system bluesim that consumes the configs.
LC_ALL=C LANG=C make b_sim \
    TOPFILE=src/System/ModernHeteroSystem.bsv \
    TOPMODULE=mkModernHeteroSystemTest b_sim &> tmp_2.txt
```

All simulation output (including the hang) lands in `tmp_2.txt`.

## Expected behavior

The program is a tiny linear (parallelized GEMM) flow. When it runs correctly, each
**Printer** node prints its tensor with the shape:

```
[1, 4, 4, 4, 2, 2, 2, 1]
```

Instead, the PMUs deadlock in the middle.