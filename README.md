# elasticy-integrated

Meta-repository pinning **step_tl** (STeP), **hwsim**, and **elasticy** for end-to-end accelerator simulation.

```mermaid
flowchart LR
  A["STeP program\n(Python)"] --> B["graph.pb"]
  B --> C["hwsim PnR\n(Rust)"]
  C --> D["PackedConfigs.bsv"]
  D --> E["elasticy\n(Bluesim)"]
```

## Setup

```bash
git clone --recurse-submodules git@github.com:<you>/elasticy-integrated.git
cd elasticy-integrated
./scripts/bootstrap.sh
```

> **Note:** Don't use bare `git submodule update --init --recursive` — `hwsim` has a dangling gitlink that breaks recursive init. Use `./scripts/bootstrap.sh` instead.

### Prerequisites

| Component | What you need |
|-----------|---------------|
| Python | Conda env from `step_tl/environment.yml` |
| step_tl protos | `make step-tl-proto` (needs `protoc`) |
| step_perf | `cd step_tl/step-perf && maturin build -i python3.11 && pip install target/wheels/step_perf-*.whl --force-reinstall` |
| hwsim | `cargo build -p hwsim` (needs Rust + SSH to Hop) |
| elasticy | `bsc` on PATH + Ramulator2 built |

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

| Submodule | Branch |
|-----------|--------|
| `step_tl` | `hwsim` |
| `hwsim` | `feature/parallel-downtiler-with-placer` |
| `elasticy` | `feature/throughput_focused` |

Update to latest: `git submodule update --remote hwsim elasticy && ./scripts/bootstrap.sh`
