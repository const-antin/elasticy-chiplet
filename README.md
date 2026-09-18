# elasticy-integrated

Integration repository containing **hwsim** (elasticy-compiler) and **elasticy**, with **step_tl** (STeP) as a submodule, for end-to-end accelerator simulation. External build dependencies also remain submodules.

```mermaid
flowchart LR
  A["STeP program\n(Python)"] --> B["graph.pb"]
  B --> C["hwsim PnR\n(Rust)"]
  C --> D["PackedConfigs.bsv"]
  D --> E["elasticy\n(Bluesim)"]
```

## Setup

```bash
git clone git@github.com:<you>/elasticy-integrated.git
cd elasticy-integrated
./scripts/bootstrap.sh
```

> Use `./scripts/bootstrap.sh` to initialize `step_tl`, its nested dependencies, and the other build dependencies. Optional `hwsim/bluespec` and `elasticy_fpga` checkouts are not needed for the standard simulation flow.

### Prerequisites

| Component | What you need |
|-----------|---------------|
| Python | Conda env from `step_tl/environment.yml` |
| step_tl protos | `make step-tl-proto` (needs `protoc`) |
| step_perf | `cd step_tl/step-perf && maturin build -i python3.11 && pip install target/wheels/step_perf-*.whl --force-reinstall` |
| hwsim | `cargo build -p hwsim` (needs Rust + SSH to Hop) |
| elasticy | `bsc` on PATH + Ramulator2 built |

## Chiplet configuration

Select the chiplet fabric directly in `run_flow.py`; no shell environment
variables are needed. For example, compile and simulate the decode graph on
a 2x2 chiplet fabric with local GRID_N=3:

```bash
python3.11 scripts/run_flow.py decode_chiplet_b16_s2048_d128 -cd \
  --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 3 \
  --dfsim-real-hex --dfsim-timeout-secs 240
```

The same options apply to `-p` and `-e`. `--chiplets` defaults to 2x2 chiplets
with local GRID_N=1; specifying any chiplet option also enables chiplet mode.
Chiplet placement now prioritizes worst physical-link channel overlap, then
total overlap, then wirelength. No traffic-volume or shared-side budget term
is used by this objective. The default search, `physical_reheat`, combines
connectivity-guided chiplet moves, internal refinement, and three cooling epochs.
Set `HWSIM_CHIPLET_ANNEAL_MODE=physical` for the previous physical-overlap search.
The experimental `two_stage` mode spends half its search budget on whole-chiplet
placement using only shard-owned connections, then freezes shard assignments
and spends the remainder refining physical tile locations. Unowned groups may
move across chiplets in the second stage; all traffic enters the physical cost.
The spatial example leaves its shared output unowned via
`Linear_Spatial(..., chiplet_float_output=True)`. Packing keeps unowned groups
separate from shard-owned groups. Coarse exploration uses distance to cross
overlap barriers while retaining a congestion-first best-placement comparison.
Set
`HWSIM_CHIPLET_ANNEAL_MODE=baseline` to reproduce the original objective;
`--chiplet-traffic-cost` sets its traffic penalty (default 5), not the new objective.
`--chiplet-credits C --chiplet-period P` supplies C data grants every P cycles
to each chiplet side/direction (default 1/1); `--chiplet-bypass` disables
throttling. These runtime bandwidth settings do not alter the hardware build
configuration. The topology selects both the compiler fabric and Bluesim
parameters, with separate build directories for each topology.

Chiplet mode cannot be combined with `--fpga` or `--fabric`. The `-e` stage
builds the production ChipletSystem and installs fresh instructions and the
runtime bandwidth file alongside the program's hex inputs. The documented
decode SelectGen/Partition defects still apply: this option does not install
the experimental generated-code workaround.

Use `--elasticy-backend dam` with chiplet mode to compose cached Bluesim nodes
instead of compiling a monolithic model for each mesh:

```bash
python3.11 scripts/run_flow.py tiny_linear_chiplet_row -e \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --chiplet-credits 1 --chiplet-period 4 \
  --out-dir example/out/my_chiplet_program
```

Run the earlier compilation/placement/input stages for that output directory
first. The small instruction encoder still runs in `-e`. A hardware or local
`GRID_N` change builds a new cached node; mesh dimensions, locations, program data
and bandwidth settings reuse it. Cache artifacts live under
`elasticy/sim/dam/artifacts/node-cache/`; integrity hashes are checked on reuse.
The existing Bluesim backend remains the default.
DAM builds default to **one-bit scalars, one physical mesh lane and C++ `-O2`**.
One-bit scalars are a simulation-speed configuration and can change numerical
results; use `--dam-scalar-bits 4` for the original scalar width. `run_flow`
passes the selected width to both the small instruction encoder and the cached
model. The shared-meta programming envelope is 2048 bits for one-bit scalars
(4096 for four-bit); this does not widen the data interconnect.

The builder prefers `clang++` when installed; set `CXX` to choose another
compiler and `DAM_BUILD_JOBS` to limit parallel compilation. For example:

```bash
CXX=clang++ DAM_BUILD_JOBS=72 python3 scripts/run_flow.py tiny_linear_chiplet_row -e \
  --chiplets --chiplet-grid-x 8 --chiplet-grid-y 8 --chiplet-grid-n 2 \
  --elasticy-backend dam --out-dir example/out/my_chiplet_program
```

`--dam-opt-level 0..3` and `--dam-link-mode ordinary|symbolic` expose the build
controls used during profiling (defaults: `2`, `ordinary`). Scalar width, compiler,
link settings and schedule build parallelism are included in the cache identity.
Mesh dimensions and bandwidth remain runtime settings. Prepared instructions
must match the placement and hardware configuration; rerun placement when changing
the fabric used by a workload. The profilers, historical measurements and reports
that led to this implementation lived in `dam-bluesim-prototype/` and were removed
after `9f8cbcc4`; they are Lagos-era reproduction recipes that no longer apply to
the integrated source, and git history retains them.

The standalone backend, build/cache tooling and tests live in
[`elasticy/sim/dam`](elasticy/sim/dam/README.md). The parent flow only prepares
workload assets, invokes it, and analyzes its outputs.

DAM data and credit channels have depth 20. Data transfers use the same held
grants and round-robin bandwidth rules as the production chiplet arbiter;
credits are unthrottled. The queue depth differs from the production pipeline
FIFO, so end-to-end cycle counts need not match that backend. Logs remain at
`hwsim/elasticy_bluesim.log` for analysis, with per-node logs and reports under
`hwsim/dam/`. `--dam-max-cycles` (default 1000000) and `--dam-timeout-secs`
(default 600) fail incomplete runs; timeout cleanup terminates all workers.
Full compute-model validation currently covers `GRID_N=1` from 2×2 through 16×16;
larger local sizes use the generic builder and need workload validation. The full
mesh must fit 64×64 hardware coordinates. See the [standalone usage guide](elasticy/sim/dam/README.md)
and [relocation validation](elasticy/sim/dam/docs/relocation-validation.md).

After `-p`, open `hwsim/placement.html` in the run's output directory
in a browser. Dashed outlines identify chiplets; tiles show group IDs, actual
emitted hardware SIDs, active operator slots, and `dDOMAIN/sSHARD` ownership.
Hover for operator configuration details; use **Readable size** to inspect large
grids. Initial placement labels use the final assigned SIDs. Red connections cross chiplets. Previous/next
buttons (or arrow keys) select execution phases; the initial/final button
(or I/F keys) compares the annealer's starting and selected placement. Static
image previews show the first phase's final placement. The HTML viewer includes
a download link to the standalone `placement.svg`. Both work offline.
Per-phase placement JSON records the compiler data,
and `placement_phases.json` preserves execution order.

## Running the flow

```bash
python3 scripts/run_flow.py tiny_linear
```

### Stage flags

Pick which stages to run with single-character flags (combine freely):

| Flag | Stage |
|------|-------|
| `-c` | **c**ompile: STeP → `graph.pb` + `.npy` |
| `-s` | **s**imulate: step_perf → `golden.json` + `step_perf_viz.html` |
| `-p` | **p**lace-and-route: hwsim → `PackedConfigs.bsv` |
| `-d` | **d**fsim: DAM dataflow sim during PnR |
| `-x` | he**x**: `.npy` → `.hex` for elasticy IO |
| `-e` | **e**lasticy: Bluesim cycle-accurate sim |

No flags = all stages (except `-d`, which is opt-in).

```bash
python3 scripts/run_flow.py tiny_linear -cs     # compile + simulate
python3 scripts/run_flow.py tiny_linear -pe     # PnR + elasticy
python3 scripts/run_flow.py tiny_linear -cspxe  # everything
```

Options: `--seed 42`, `--out-dir <path>`.

### Writing a program

Add a file under `example/programs/` exposing `build_graph(seed=42) -> MultiDiGraph`. See `tiny_linear.py`.

### MoE integration tests (smaller Mixtral)

Static and dynamic tiling + config time-multiplexing live under `tests/` (see `tests/README.md`):

```bash
make test-mixtral-timeshare
# or: pytest tests/test_smaller_mixtral_timeshare.py -s --mixtral-hw-serialize

# Full integrated flow (compile + dfsim + analysis):
python3.11 scripts/run_flow.py test_elasticy_timeshare_mixtral -cda

# MoE dfsim with real SelectGen / tensor hex (not random placeholders):
python3.11 scripts/run_flow.py test_elasticy_timeshare_mixtral -cda --dfsim-real-hex
```

### Output

```
example/out/<program>/
├── run_flow.log
├── step/
│   ├── config.json
│   ├── <stem>.pb
│   ├── *.npy
│   ├── golden.json
│   ├── step_perf_aw_trace.jsonl   # when simulated (OffChipStore sinks)
│   ├── step_perf_trace.jsonl      # full channel trace (dfsim-compatible JSONL)
│   ├── step_perf_viz.html         # DAG + trace viz (after -s)
│   ├── graph/                     # timestamped .svg / .dot from compile
│   ├── dfsim_reader_hex_plan.json  # after dfsim / PnR with dfsim
│   └── *.hex                      # reader hex emitted next to the .pb
├── hex/
│   └── *.hex / *_metadata.hex     # tensor hex from npy_to_hex (-x)
├── analysis/
│   └── analysis_report.json       # analyze_cross_sim_io default
└── hwsim/
    ├── PackedConfigs.bsv
    └── …
```

## Makefile targets

```bash
make flow                    # full flow (PROGRAM=tiny_linear, SEED=42)
make flow-compile            # just -c
make flow-pnr               # just -p
make flow-elasticy           # just -e
make submodules              # bootstrap.sh
make step-tl-proto           # generate protobuf stubs
make doctor                  # check toolchain availability
```

## Submodules

`step_tl` is pinned to a commit in [stanford-ppl/step_tl](https://github.com/stanford-ppl/step_tl). Its `step_perf_ir` and `step-perf` dependencies are managed by its own `.gitmodules`.

`hwsim` and `elasticy` are ordinary directories in this repository.

After changing the parent revision, run `./scripts/bootstrap.sh` to select its pinned, compatible dependencies.

See [Shuffle integration](docs/migration/step-tl-submodule-restoration.md) for the merged ISCA dependency history, rank lowering, and the tiny MoE/static Mixtral examples.
