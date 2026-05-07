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
| step_perf | `cd step_tl/step-perf && cargo build && maturin develop` |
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
| `-s` | **s**imulate: step_perf → `golden.json` |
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

### Output

```
example/out/<program>/
├── config.json
├── <stem>.pb
├── *.npy
├── golden.json
├── *.hex / *_metadata.hex
└── hwsim/
    └── PackedConfigs.bsv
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
