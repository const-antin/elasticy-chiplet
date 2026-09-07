# Memory-system benchmark

Profile `test/Programs/Compiled/PMUMaxPerformance.bsv` for
`NUM_TILES_PER_GROUP = 1, 2, 4, …, 1024`, first with `storage_limit: 2`, then
with `storage_limit: 20`. Bufferize uses **rank 1**: the `[1,1,1,32,N]` tensor
contains 32 buffered chunks of N tiles each.

Implementation and execution live in `.worktrees/membench`, on branch
`bug/pmu_performance`. This worktree contains the current source edits,
the local dependency sources, and a copy of the existing system simulator.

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

The measured run also used pre-existing hardware source and input edits. These
are captured in `membench_results/reproduction-baseline.patch`, with the base
commit and affected paths recorded in `reproduction-baseline.json`. They are
kept as a reproduction artifact rather than silently included as hardware fixes.
On a **fresh checkout** of this branch, apply them before encoding:

```sh
git apply --check membench_results/reproduction-baseline.patch
git apply membench_results/reproduction-baseline.patch
```

The original `.worktrees/membench` already has this baseline applied. Do not
apply it there again. Plot-only mode and the harness tests do not need the patch.
The patched source fingerprint matches the rank-1 results' `source_sha256`.

For an exact replay, reuse the same existing simulator launcher and `.so` from
the original benchmark worktree in `build/bin/`; its `.so` SHA256 is recorded in
each `results.json`. Ensure the usual Bluespec toolchain and local dependency
sources are installed. If that simulator is unavailable, building a new one
from the patched source is a separate prerequisite; compare its results as a new
run, since the archived measurements used the identified prebuilt simulator.

Use Python 3, matplotlib, and the normal Bluespec encoder toolchain.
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
only when source and simulator fingerprints match; use a new output directory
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
