# DAM-only large-fabric validation

All requested sizes passed on 2026-09-09 using `GRID_N=1`, depth-20 channels,
credits/period 1/1, and the same cached Bluesim model. No monolithic models were
built or run. The workload is `tiny_linear_chiplet_row`, K=64, N=16.

| Mesh | Workers | Simulated cycles | DAM wall time | Chiplet-cycles/s per host core |
| --- | ---: | ---: | ---: | ---: |
| 4×4 | 16 | 1,024 | 7.56 s | 216.8 |
| 8×8 | 64 | 1,024 | 29.05 s | 225.6 |
| 12×12 | 144 | 1,536 | 99.87 s | 221.5 |
| 16×16 | 256 | 2,560 | 267.25 s | 245.2 |

The last column is `workers × simulated_cycles / wall_seconds / 10` for this
10-core Apple M1 Pro. It measures aggregate simulator throughput normalized by
host core count, not speedup or parallel efficiency. These are single samples;
the 4×4 sample comes from the earlier flow-validation session. Wall time is the
DAM report interval including initialization and worker completion, excluding
placement, compilation and output analysis.

The runtime global start is delayed until at least `8 × workers + 1` cycles
to reproduce bandwidth initialization. Consequently, 12×12 and 16×16 simulate
more initialization cycles; completion rounds up to a 256-cycle epoch. Comparing
only wall times would conflate fabric size and cycle count. Most nodes are idle
with this fixed small workload, so these results demonstrate fabric capacity and
simulation throughput, not useful application scaling under full load.

All three new runs passed 6 output-analysis checks, with 0 failures and 1 skipped
check requiring the optional step-perf trace. The optional Gantt refresh also
lacks step-perf input. Each run had the expected number of distinct worker PIDs,
acknowledged every runtime location, broadcast all 23 instructions, and satisfied
the final quiet-suffix completion check. Their output `23.hex` files match the
earlier 4×4 result byte for byte:
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.

Cache key `d03b368ddf8ccfd1f82b43184c87d712b30d7d2bf2e6b9ec2980b9be0bb4d370`
was reused throughout and passed the final artifact integrity check. Only each
program's small instruction encoder compiled. Aggregate Bluesim worker CPU
occupancy over their active span was 8.20, 7.84 and 7.88 cores for 8×8, 12×12
and 16×16 respectively. These CPU measurements do not separate computation from
user-space synchronization.

See [machine-readable evidence](large-fabric-validation.json) for run paths,
cycle counts, output hashes, worker CPU timing and normalized throughput.

## Reproduce 16×16

From the repository root, using a Python environment with the project's compiler
dependencies and BSC/Cargo on PATH:

```sh
CHIPLET_LINEAR_K=64 CHIPLET_LINEAR_N=16 python scripts/run_flow.py \
  tiny_linear_chiplet_row -cspdx --dfsim-real-hex \
  --chiplets --chiplet-grid-x 16 --chiplet-grid-y 16 --chiplet-grid-n 1 \
  --elasticy-backend dam --out-dir example/out/dam_flow_n1_16x16

python scripts/run_flow.py tiny_linear_chiplet_row -ea --ignore-performance \
  --chiplets --chiplet-grid-x 16 --chiplet-grid-y 16 --chiplet-grid-n 1 \
  --elasticy-backend dam --out-dir example/out/dam_flow_n1_16x16
```

For 8×8 or 12×12, change both grid dimensions and use a matching output directory.
