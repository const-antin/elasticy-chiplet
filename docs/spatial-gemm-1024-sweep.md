# Square spatial GEMM sweep

Workload: X=[1024,1024], W=[1024,1024], Y=X@W.T=[1024,1024].
There is one matrix multiplication (no additional batch axis). The spatial
grid partitions K and N two ways each. The hardware remains 2x2 chiplets,
local GRID_N=1. Logical tiles remain (M,K,N)=(16,16,512).

The output must contain 4096 physical 16x16 tiles: 64*2*1*32. Counts of
128 or 1024 stated during the initial investigation were incorrect.
The saved DFSIM trace on output channel 101 has 4096 Tile messages and one End.

## Instruction handoff correction

The earlier 64-tile Bluesim runs loaded stale instructions in the step run
directory. `make lightning` encoded the new program into
`elasticy/instructions.hex`, but the simulator read `instructions.hex` relative
to its working directory. Rebuilding the simulator could not fix that mismatch.
The old run's decoded writer shape was [1,64,1,1]; the corrected run decodes
[64,2,1,32]. No hardware or logical-tile change was needed to correct this.

`scripts/sweep_chiplet_bandwidth.py --instruction-source` now checks that the
installed instructions match the encoder output before running. Its regression
test rejects a stale installed program and accepts the matching one.

## Current measurement artifacts

`example/out/spatial_gemm_m1024_k1024_n1024/` contains the corrected run inputs
and generated PackedConfigs. `sweep/` preserves a 240-second timeout: it advanced
to roughly cycle 18635 and wrote 448 tiles, so that attempt is not a complete
baseline or a bandwidth measurement.

`sweep_long/` runs bypass followed by 8/1, 4/1, 2/1, 1/1, 1/2, 1/4, 1/8,
and 1/16 tiles per cycle per side/direction, with a 7200-second limit per point.
It requires 4096 fresh output tiles, completion markers, unchanged frozen
artifacts, and output bytes matching the bypass baseline. The CSV is updated
after every point; PNG and SVG plots are generated after the sweep finishes.
The final outcomes are recorded below; the earlier serial directory contains
only the completed bypass and an interrupted duplicate point.

The run was subsequently switched to concurrent execution at the user's request.
The in-flight bypass remains in `sweep_long/00`; eight throttled simulations run
in isolated `sweep_parallel/01_c8_p1` through `08_c1_p16` directories. Each uses
the same frozen executable and copies of the same input/instruction files.
`sweep_parallel/manifest.json` records their hashes. Per-point `result.json`
files initially say `awaiting_baseline_comparison` until the collector checks
their output hashes against the validated bypass result. The final combined
CSV and PNG/SVG plots belong in `sweep_parallel/`.

Operational handoff (2026-09-08): parallel worker session 82341; collector
session 96646. Original controller PID 99312 was paused, not its simulator
child 99321. The collector resumes the controller once bypass completes to
record its validated result, then stops any duplicate sequential simulation
and terminates that controller. Do not independently resume it while the
collector is active. These IDs are transient: recheck process identity before
any manual intervention. All measurements still require completion; running
simulations or partial output counts do not constitute passing results.

## Final results

All nine requested configurations were run. Eight completed with exactly 4096
output tiles each and identical SHA-256:
`3d00127c8dc926d995c309e1822dcfde63c2acd5c95a2807b094fd64f7004f0b`.
The parallel runner and collector have finished. No hardware rebuild or
placement change was made between bandwidth points.

| Tiles/cycle | Execution cycles | Relative to bypass |
| --- | ---: | ---: |
| Bypass | 156545 | 1.000000 |
| 8/1 | 156545 | 1.000000 |
| 4/1 | 156545 | 1.000000 |
| 2/1 | 156545 | 1.000000 |
| 1/1 | 156545 | 1.000000 |
| 1/2 | 156558 | 1.000083 |
| 1/4 | Excluded: stalled | — |
| 1/8 | 156819 | 1.001750 |
| 1/16 | 157187 | 1.004101 |

Even 1/16 increased measured execution cycles by only 0.4101% for this mapping;
the sampled valid rates did not approach the 20% degradation threshold. This
does not establish a threshold below the sampled rates or generalize to other
workloads. Wall-clock runtime is not the performance metric: points shared the
host concurrently.

The 1/4 run produced no output, stopped logging fabric transfers at cycle
66502, and repeatedly printed incomplete-state diagnostics. It was terminated
with SIGTERM (recorded exit status -15), not allowed to reach its wall timeout.
Its raw log/result and `06_c1_p4/exclusion.md` are preserved. It resembles the
earlier PMU-related anomaly, but this run alone does not prove that root cause.
Per the user's earlier instruction to defer that individual failure, it is
excluded, with no inferred timing and a gap in the plot.

Final deliverables under
`example/out/spatial_gemm_m1024_k1024_n1024/sweep_parallel/`:

- `sweep.csv`: all nine outcomes, including the explicit failed result.
- `normalized_cycles.svg` and `.png`: fractional tiles/cycle axis, fabric and
  matrix-shape title, and explicit stalled-point exclusion.
- `manifest.json`: frozen executable and input/instruction hashes.
- Per-point directories: bandwidth files, logs, output tiles, and raw results.

Bypass artifacts remain in the sibling `sweep_long/00/` directory and are
referenced by the parallel manifest.

As with the earlier sweeps, Bluesim uses reduced-width/stub arithmetic. These
checks validate completion and output consistency, not floating-point accuracy.
