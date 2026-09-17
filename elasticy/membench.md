# Memory-system benchmark

**Current assessment workflow (issue #33):** use only 4×4-chiplet DAM with
`GRID_N=1`. From this directory, run
`python3 test/run_throughput_assessment.py --work /tmp/pmu-assessment-FRESH --tag FRESH`.
Use a Python environment with matplotlib. This runs the complete 104-case
existing-mode matrix plus all 40 shuffle fabric cases and refreshes the charts.
The source/sink mapping is IO `(4,11)` → PMU `(5,11)`, rather than the historical
coordinates below. See
[`throughput-assessment/README.md`](membench_results/gh18/throughput-assessment/README.md)
for provenance, topology, and correctness limits. The lower-level commands below
document the historical Bluesim harness and its measurement conventions.

Profile `test/Programs/Compiled/PMUMaxPerformance.bsv` for
`NUM_TILES_PER_GROUP = 1, 2, 4, …, 1024`, first with `storage_limit: 2`, then
with `storage_limit: 20`. Bufferize uses **rank 1**: the `[1,1,1,32,N]` tensor
contains 32 buffered chunks of N tiles each.

Run from the repository root on branch `bug/pmu_performance`. The simulator
must be rebuilt after hardware changes before running the benchmark.

## Measurement

For each port independently, use:

```text
throughput = data_flits / (last_data_cycle - first_data_cycle)
```

- **Save/write:** successful `VC Interconnect -> CU` deliveries to PMU `(4,9)`,
  port `0`.
- **Read:** `Printer received message` outputs.
- Count `Tag_Data` messages carrying `Tag_Tile` or `Tag_Scalar`. Exclude
  references, end tokens, and other control-only messages. Data flits carrying
  stream-boundary markers still count.
- Use the first and last data cycles across the entire simulation on that port.
  Include gaps between data flits and chunks. Time before its first data flit
  and after its last data flit is excluded. The two ports have separate windows.
- Each port must contain exactly `32 * NUM_TILES_PER_GROUP` data flits. Incomplete
  runs and mismatched counts are errors, not low-throughput measurements.

The metric is throughput in **data flits/cycle**, replacing the original
initiation-interval formulas. Keep the requested numerator unchanged; do not
subtract one from the count or clamp values slightly above 1.

Each storage limit gets a write plot and a read plot. The x-axis is
`NUM_TILES_PER_GROUP` in tiles on a **log2** scale. Points are green at ≥0.99,
yellow at ≥0.90 and <0.99, and red below 0.90. Titles identify the Bufferize rank,
storage limit, and number of completed sweep points.

## Reproduce

The branch commits the example, runner/tests, all measured JSON/CSV and plots,
per-point programs/instructions, and losslessly compressed logs (`*.log.gz`).
The existing simulator binary and runtime/build caches are not committed.

The reproduction-baseline changes were merged in `623dde1d`. The retained
`membench_results/reproduction-baseline.patch` documents the original setup;
do not reapply it to this branch. Existing results identify their exact source
and simulator with SHA256 fingerprints.

Build the current hardware before measuring it:

```sh
make b_compile b_link TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest
```

Use Python 3 and the normal Bluespec encoder toolchain. Matplotlib is needed
for plots; `--no-plots` saves JSON/CSV and traces without it.
`DEBUG_INTERCONNECT` must be `1` in `src/DebugFlags.bsv`. The full-system
simulator at `build/bin/mkModernHeteroSystemTest_b_sim` must already exist and
match the hardware configuration you intend to benchmark. The script **reuses
that simulator via `make b_sim` without rebuilding or relinking the system**.
Each parameterized program is encoded separately through `make lightning`.

From the benchmark worktree:

```sh
# Both 11-point sweeps and all four plots:
python3 membench.py

# Rerun one point for one storage limit, preserving its other saved points:
python3 membench.py --storage-limit 20 --point 64

# Recreate all plots from results.json; no encoding or simulation:
python3 membench.py --plot-only

# Only the storage_limit=2 sweep:
python3 membench.py --storage-limit 2

# Continue interrupted sweeps without repeating completed points:
python3 membench.py --resume

# One simulation at a time; the default is four:
python3 membench.py --jobs 1

# Separate results and a custom per-simulation wall-clock timeout:
python3 membench.py --output membench_results_alternative --timeout 10800

# Harness tests:
python3 -m unittest test_membench -v
```

`--storage-limit` also applies to `--point` and `--plot-only`; omitting it
processes both storage limits in order. Plot-only mode requires only Python,
matplotlib, and saved measurements. The default simulation timeout is 10800
seconds (three hours per point); `--build-timeout` controls encoding commands
separately and defaults to 1800 seconds. These timeouts use wall-clock time;
reported throughput always uses simulated cycle endpoints.

## Fast diagnostic fixture

Build the two-router fixture once, then encode and simulate points with the same
runner. It contains one IO group, one PMU group, and the production handshake
bridge, preserving the original (5,9) -> (4,9) path and token self-loop.

```sh
make b_compile b_link TOPFILE=test/PMUSmallFabric.bsv TOPMODULE=mkPMUSmallFabric
python3 membench.py --system small --point 4 --storage-limit 2 --no-plots --output build/membench_diagnostic
```

Small-system results live under `<output>/small/` and are labeled in JSON and
plots. They are diagnostic evidence only: the fixture has no neighbor PMUs.
Its IO and PMU share the production off-chip credit arbiter, so local spill and
two-client credit contention can be tested. Distributed spilling and contention
across the full grid still require the full system. Use small cases while iterating; rebuild and
run the full system for the final performance and integration gates.

## Additional modes and correctness

Select `--mode baseline`, `accum_chunk`, `accum_group`, `repeat`,
`retile_l2b`, or `retile_b2l`. The modes use the same first-to-last cycle metric.
Non-baseline results go under `<output>/<mode>/storage_limit_<limit>/`.

| Mode | Input/output transformation | Output flits | Required ports |
| --- | --- | --- | --- |
| baseline | 32 chunks of N tiles, unchanged | 32N | store, read |
| accum_chunk | Sum N tiles within each chunk | 32 | store |
| accum_group | Sum four chunks element-wise, eight groups | 8N | store |
| repeat | Replay each chunk four times | 128N | read |
| retile_l2b | Row-major [32,N] to blocked [2,n,16,N/n] | 32N | store, read |
| retile_b2l | Blocked [2,n,16,N/n] to row-major [32,N] | 32N | store, read |

Retile currently sweeps N=2..1024 at storage limit 20. It uses n=2 column
blocks through N=256, n=4 at N=512, and n=8 at N=1024, so the 8-bit
`cols_per_chunk` field never overflows. Results record the per-point geometry.
N=1 is excluded. Storage limit 2 retile is not yet covered.
The other modes sweep N=1..1024 at both storage limits. Each applicable port
must exceed 0.9 individually; these definitions do not establish a passing run.

Each new run checks mode-specific counts and compares output payloads with
captured PMU input: identity, chunk replay, blocked permutation, or lane-wise
modular integer addition. The accumulation oracle checks that the source uses
matching integer Scalar/SCALAR_W widths. Results record `payload_correctness`.
These are PMU data checks, not independent checks of IO-generated input or
output stop-token levels. Older results lacking that field have not necessarily
been payload-checked; do not infer correctness from counts alone.

```sh
python3 membench.py --mode repeat --point 4 --storage-limit 2 --no-plots --output build/membench_modes
python3 membench.py --mode retile_b2l --point 4 --no-plots --output build/membench_modes
```

## Outputs and execution

Outputs are under `membench_results/storage_limit_2/` and
`membench_results/storage_limit_20/`. Each contains:

- `save.png`, `read.png`, and vector SVG versions.
- `results.json` with counts, cycle endpoints, throughput, rank, storage limit,
  and source/simulator SHA256 fingerprints; `results.csv` provides the port rows.
- `tiles_NNNN/` with the parameterized BSV program, encoded `instructions.hex`,
  `encode.log`, `simulation.log`, and its private `runtime/` directory.

Encoding is serialized. Each simulation runs from its own `runtime/` directory
with **copied instruction and input files**; only existing build assets and
source directories are linked to the worktree. Concurrent simulations therefore
never read the encoder's shared `instructions.hex`. Parallelism changes
wall-clock duration, not the simulated-cycle metric.

The script stops each simulation's process group when
`Printer received end token` appears, saves completed measurements, and restores
the worktree's prior `instructions.hex` on completion, failure, or Ctrl-C. It
leaves the original benchmark source unchanged while sweeping; generated source
lives under `build/membench/`. Do not run multiple benchmark script instances or
another encoder concurrently: encoders share build outputs and the worktree's
`instructions.hex`.

A full invocation replaces saved measurements. `--point` and `--resume` merge
only when source, simulator, and harness fingerprints match; use a new output directory
for different configurations. Failed reruns remove obsolete plots; use
`--plot-only --storage-limit 2` (or `20`) to visualize the available completed
subset, explicitly labeled as partial.
Uncompressed logs and runtime caches are retained locally and excluded from Git.
The committed `*.log.gz` files preserve the original logs; read them with Python's
`gzip.open(path, "rt")` or decompress with `gzip -dk path/to/simulation.log.gz`.
Use a new output directory when making new measurements so the committed
baseline plots, JSON/CSV, and compressed logs stay together as one snapshot:

```sh
python3 membench.py --output build/membench_new_results
```

## Original rank-2 runs

The original rank-2 program buffered the entire 32×N tensor before reading.
Those superseded measurements and logs are preserved in
`membench_results/rank2_archive/`. Seven points completed at storage limit 2;
the larger interrupted traces are retained but are not reported as completed
measurements. The active sweeps both use rank 1.

Retile results also include `retile_group_timing`, using fixed output groups of
`rows_per_mgroup * matrix_columns` tiles. Each group reports its first-to-last
output throughput, idle cycles within the group, and idle cycles between the
previous group's last output and its first output. These supplement the unchanged
full-window metric; group boundaries come from geometry, not detected gaps.
Initial buffering is excluded from both read windows, but the full-window metric
includes waits while subsequent groups are stored. Group timing alone does not
prove all data was ready at the first output or identify the cause of an idle cycle.

## Accepted issue #18 evidence

See [publication summary](membench_results/gh18/publication/README.md) for the accepted hardware, representative throughput improvements, remaining limits, and the full-fabric before/after PDF. The publication manifest records the retained inputs and traces. The original source reconstruction and every plotted point retain provenance; rejected short-stream experiments are excluded from the accepted hardware.
