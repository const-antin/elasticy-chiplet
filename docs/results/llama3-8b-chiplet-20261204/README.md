# Llama 3-8B Chiplet Scaling Evaluation (`eval/llama3-8b-chiplet`)

Evidence checkpoint from **2026-12-04** for a single Llama 3-8B layer (`BS=1`, `ISL=8192`, `OSL=1`, `grid_n=5`, Scan-PMU R7 `pipeline15-v2`, 10-cycle package hops, 1-cycle local hops, 1 off-chip read credit/cycle).

## Measured MBU Results (`16–128` Chiplets)

All four accepted placed cases transferred `922,720` read tiles, completed `End` and global idle, and reported `0` PMU off-chip spill/reload tiles:

| Chiplets | Placed Cycles | Placed Read-MBU | OOC Cycles | OOC Read-MBU |
|---:|---:|---:|---:|---:|
| 16 | 59,132 | **97.53 %** | 58,247 | 99.01 % |
| 32 | 31,458 | **91.66 %** | 29,444 | 97.93 % |
| 64 | 22,236 | **64.84 %** | 15,050 | 95.80 % |
| 128 | 25,577 | **28.18 %** | 7,929 | 90.92 % |

See `results.json` and `diagnosis-20261203/findings.txt` for full details (including 256/512 packing repair to overflow 0).

## Contents

- `results.json` — structured MBU and cycle summary for 16–128 chiplets (Placed & OOC).
- `diagnosis-20261203/` — trace-derived diagnosis, plots (`mbu-gap-budget.*`, `phase-delay.*`, `prefetch-reuse-contention.*`, `qkv64-backpressure.*`), plotting scripts and inputs, `repaired-compiler-source.tar.gz`, `real-bluespec-regressions.tar.gz`, `validated-packing-snapshots.tar.gz`, `findings.txt`, and `reproduction-notes.txt`.
- `orchestration/` — `bundled_dispatch.py`, `implementation/pack_llama_bundled_qkv.py`, and `implementation/audit_partition_inversions.py` from `whole-tile-placed-20261202`.
- Spatial 2D input graphs (`16, 32, 64, 128, 256, 512`) and graph reproduction script are inherited from base commit `d04b5ac92` (`docs/llama-spatial-2d.md`, `docs/results/llama-spatial-2d-20261129/input-graphs.tar.gz`, `scripts/reproduce_llama_spatial_graphs.py`).

## Reproduction

1. **Spatial input graphs (`16..512`):**
   ```sh
   python scripts/reproduce_llama_spatial_graphs.py /tmp/llama-spatial-reproduction \
     --schema path/to/generated-schema/src
   ```
   (See `docs/llama-spatial-2d.md` for details.)
2. **Repaired compiler & Bluespec regressions:**
   Unpack `diagnosis-20261203/repaired-compiler-source.tar.gz` and follow `diagnosis-20261203/reproduction-notes.txt`.
3. **Diagnosis plots:**
   Run `plot_mbu_gap_budget.py`, `plot_phase_delay.py`, `plot_qkv64_backpressure.py`, and `plot_bottleneck.py` in `diagnosis-20261203/` as documented in `diagnosis-20261203/reproduction-notes.txt`.
