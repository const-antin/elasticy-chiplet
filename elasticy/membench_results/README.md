# Rank-1 memory benchmark results

Completed 2026-09-07: 22 points using the existing `b_sim`, with no system rebuild or relink.

Throughput is data flits / (last data cycle − first data cycle), independently for each port. All points have exactly 32 × N data flits on both ports. The x-axis is log2(N).

| Tiles per chunk | Limit 2 write | Limit 2 read | Limit 20 write | Limit 20 read |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.219178 | 0.206452 | 0.426667 | 0.207792 |
| 2 | 0.306220 | 0.290909 | 0.603774 | 0.292237 |
| 4 | 0.392638 | 0.367816 | 0.735632 | 0.367816 |
| 8 | 0.462094 | 0.423841 | 0.842105 | 0.424544 |
| 16 | 0.472761 | 0.422442 | 0.851913 | 0.422791 |
| 32 | 0.478058 | 0.421746 | 0.846981 | 0.421920 |
| 64 | 0.480075 | 0.421486 | 0.839344 | 0.418814 |
| 128 | 0.480864 | 0.421269 | 0.778855 | 0.394567 |
| 256 | 0.426045 | 0.375435 | 0.687191 | 0.372448 |
| 512 | 0.429047 | 0.374158 | 0.621336 | 0.341191 |
| 1024 | 0.394895 | 0.345752 | 0.562454 | 0.291603 |

## Plots

| Storage limit | Write | Read |
| --- | --- | --- |
| 2 | [PNG](storage_limit_2/save.png) · [SVG](storage_limit_2/save.svg) | [PNG](storage_limit_2/read.png) · [SVG](storage_limit_2/read.svg) |
| 20 | [PNG](storage_limit_20/save.png) · [SVG](storage_limit_20/save.svg) | [PNG](storage_limit_20/read.png) · [SVG](storage_limit_20/read.svg) |

## Timing windows at N = 1024

Each row counts 32,768 data flits. Endpoints are simulated cycle numbers; elapsed wall-clock run time is not used.

| Storage limit | Port | First data cycle | Last data cycle | Span (cycles) |
| --- | --- | ---: | ---: | ---: |
| 2 | save | 654 | 83633 | 82979 |
| 2 | read | 1833 | 96606 | 94773 |
| 20 | save | 654 | 58913 | 58259 |
| 20 | read | 1833 | 114205 | 112372 |

These are finite-stream, per-port measurements. The write stream finishes earlier than the read stream, so equal counts do not imply equal measured throughput. The endpoints above make that difference explicit.

## Validation and reproduction

All 22 points were re-parsed from retained raw logs and checked against JSON/CSV, expected counts, decoded rank/storage limit/tensor shape, and private instruction snapshots. All 12 harness tests passed. A separate N=1, limit=20 rerun reproduced the exact cycle endpoints and retained the other ten saved point records. Plot-only regeneration left raw logs unchanged.

See [membench.md](../membench.md) for commands and fresh-checkout baseline setup. Compressed raw logs (`*.log.gz`), encoded instructions, and generated programs are committed in each `tiles_NNNN/` directory. Uncompressed logs and runtime caches remain local. Superseded rank-2 results remain in [rank2_archive](rank2_archive/README.md).
