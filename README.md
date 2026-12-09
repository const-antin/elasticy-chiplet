# elasticy-chiplet

End-to-end compiler, hardware, and cycle-accurate simulator repository for multi-chiplet **Elasticy** fabrics. It combines **hwsim** (placement, routing, and dataflow simulation), **elasticy** (Bluespec RTL + DAM multi-context simulator), **designs** (fabric & chiplet topology definitions), and **step_tl** (STeP frontend as a submodule).

```mermaid
flowchart LR
  A["STeP program\n(Python)"] --> B["graph.pb"]
  B --> C["hwsim PnR\n(Rust)"]
  C --> D["PackedConfigs.bsv"]
  D --> E["elasticy / DAM\n(Bluesim)"]
```

## Repository Layout

| Path | Contents |
|------|----------|
| `designs/` | Single-source-of-truth fabric JSONs (`monolithic-*`, `chiplet-*`), generator, BSV layout emitter, and neighbor-topology checks ([designs/README.md](designs/README.md)) |
| `example/programs/` | STeP Python workload programs |
| `hwsim/` | Rust compiler, chiplet-aware placer, and dataflow simulator (`dfsim`) |
| `elasticy/` | Bluespec hardware (`src/`), HBM3/DRAM Ramulator2 bridge (`sim/ramulator_io/`), and DAM multi-context Bluesim runner ([elasticy/sim/dam/README.md](elasticy/sim/dam/README.md)) |
| `scripts/` | End-to-end flow runner (`run_flow.py`), DAM backend glue, instruction encoder, and bootstrap script |
| `tests/` | Integration and regression test suites |
| `step_tl/` | STeP frontend submodule |

## Setup

```bash
git clone git@github.com:const-antin/elasticy-chiplet.git
cd elasticy-chiplet
./scripts/bootstrap.sh
```

> `./scripts/bootstrap.sh` initializes `step_tl`, its nested dependencies, and the other build submodules.

### Prerequisites

| Component | Requirement |
|-----------|-------------|
| Python | Conda env from `step_tl/environment.yml` |
| `step_tl` protos | `make step-tl-proto` (requires `protoc`) |
| `step_perf` | `cd step_tl/step-perf && maturin build -i python3.11 && pip install target/wheels/step_perf-*.whl --force-reinstall` |
| `hwsim` | Rust toolchain (`cargo build -p hwsim`) |
| `elasticy` | `bsc` (Bluespec compiler) on `PATH` (optional Ramulator2 via `elasticy/sim/ramulator_io/build_ramulator.py`) |

## Fabric Designs & Chiplet Architecture

Fabric geometry, chiplet boundaries, and DAM simulation partitioning are defined in `designs/*.json` (see [designs/README.md](designs/README.md)):

- **`grid`**: The full simulated tile map (`IO`, `MMU`, `PMU`, `CU`, `MU`, `COMM`, `Rsv`).
- **`partition`**: Rectangular cuts (`col_widths`, `row_heights`) assigning tiles to DAM Bluesim contexts.
- **`chiplets`** *(optional, `mode: "chiplet"`)*: Physical chiplet boundaries aligned with `partition` cuts. This enables **partitioned chiplets** — e.g., a 2×2 system of `GRID_N=4` chiplets where each chiplet is itself simulated by 2×2 DAM contexts (`designs/chiplet-2x2-n4-dam2x2.json`, 18×20 tiles, 16 fabric contexts + 4 `DamUpperNode`s, only 4 compiled fabric node classes).
- **Hierarchical hybrid interconnect with `COMM` (default for chiplet designs)**:
  - Each chiplet uses the 5-plane hybrid VC interconnect with a dedicated `COMM` / upper-router node placed directly at its top-left corner `(0, 0)` (reusing the corner `Rsv` site with no extra address column).
  - Intra-chiplet seams act as unthrottled on-chip wires (1-cycle latency) with intra-chiplet PMU neighbor spill and one shared off-chip credit pool per chiplet.
  - Inter-chiplet package seams connect adjacent `DamUpperNode`s and enforce package bandwidth and latency.
- **`inter_chiplet`** *(optional, `mode: "chiplet"`)*: Per-design package link parameters directly in the design JSON:

```json
"inter_chiplet": {
  "credits": 1,
  "period": 4,
  "latency_cycles": 10,
  "bypass": false
}
```

When `latency_cycles > 1`, the DAM builder automatically passes `--boundary-pipeline-latency` so hybrid boundary skid buffers are sized for the configured inter-chiplet latency.
- **`clock_ghz`** *(optional, default `1.0`)*: Fabric clock frequency in GHz; automatically converted to `RAMULATOR_FABRIC_PERIOD_FS` so DRAM speed stays fixed in real time when scaling fabric clock.
- **`offchip_memory`** *(optional)*: Selects either **credit-limited off-chip bandwidth** (default when omitted or `"backend": "credits"`, with `read_refill`, `write_refill`, `refill_period`) or **Ramulator2 DRAM timing** (`"backend": "ramulator"`, with `preset`, `channels` per chiplet — e.g. `16` = 1 HBM3 stack, `32` = 2 stacks — `org`, `rate`, `refresh`, `address_order`).

### Generating a design

```bash
# 2x2 GRID_N=4 chiplets, each simulated by 2x2 DAM contexts (hierarchical COMM at (0,0) by default)
python3 designs/generate.py --mode chiplet --grid-n 4 --chips 2x2 --dam-grid 2x2 \
  --inter-chiplet-credits 1 --inter-chiplet-period 4 --inter-chiplet-latency 10 \
  -o designs/chiplet-2x2-n4-dam2x2.json
```

Pass `--no-hierarchical` to omit the `COMM` upper router.

## Running the Flow

```bash
# Run on a checked-in design (uses DAM multi-context backend)
python3 scripts/run_flow.py tiny_linear_chiplet_row -cpxe \
  --design chiplet-2x2-n4-dam2x2 --elasticy-backend dam

# Or specify chiplet & DAM split directly via CLI
python3 scripts/run_flow.py tiny_linear_chiplet_row -cpxe \
  --chiplets --separate-chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 \
  --chiplet-grid-n 4 --chiplet-dam-grid 2x2 \
  --chiplet-credits 1 --chiplet-period 4 --chiplet-latency-cycles 10 \
  --elasticy-backend dam
```

### Stage Flags

Combine single-character flags freely (no flags = all stages except `-d`):

| Flag | Stage |
|------|-------|
| `-c` | **c**ompile: STeP Python → `graph.pb` + `.npy` |
| `-s` | **s**imulate: `step_perf` → `golden.json` + `step_perf_viz.html` |
| `-p` | **p**lace-and-route: `hwsim` → `PackedConfigs.bsv` + `placement.html` |
| `-d` | **d**fsim: DAM dataflow simulation during PnR |
| `-x` | he**x**: `.npy` → `.hex` for elasticy IO |
| `-e` | **e**lasticy: cycle-accurate Bluesim / DAM simulation |

Common options: `--seed 42`, `--out-dir <path>`, `--design <name|path>`, `--chiplet-credits C`, `--chiplet-period P`, `--chiplet-latency-cycles L`, `--chiplet-bypass`, `--no-hierarchical`, `--elasticy-backend dam`.

### Writing a Program

Add a Python file under `example/programs/` exposing `build_graph(seed=42) -> MultiDiGraph` (see `example/programs/tiny_linear.py`).

### Output Layout

```text
example/out/<program>/
├── run_flow.log
├── step/        # graph.pb, *.npy, golden.json, *.hex
├── hex/         # tensor hex from npy_to_hex (-x)
├── analysis/    # analysis_report.json
└── hwsim/       # PackedConfigs.bsv, placement.html, dam/run-*/
```

After `-p`, open `hwsim/placement.html` in a browser to inspect chiplet boundaries, group IDs, emitted hardware SIDs, and cross-chiplet connections.

## DAM Multi-Context Backend

Use `--elasticy-backend dam` to compose cached per-class Bluesim node models instead of compiling one monolithic binary per system size. Models are cached under `elasticy/sim/dam/artifacts/node-cache/` with SHA-256 integrity checks.

- Defaults to **hybrid VC transport**, **1-bit scalars** (`--dam-scalar-bits 4` for 4-bit), and C++ `-O2` (`--dam-opt-level 0..3`).
- Control compilation with `CXX=clang++`, `DAM_BUILD_JOBS=<N>`, `--dam-max-cycles`, and `--dam-timeout-secs`.
- Logs merge into `hwsim/elasticy_bluesim.log`, with per-node logs and `report.json` under `hwsim/dam/run-*/`.
- See [elasticy/sim/dam/README.md](elasticy/sim/dam/README.md) for standalone usage.

## Instruction Encoding

The `-e` stage encodes `PackedConfigs.bsv` via `scripts/encode_packed_chunks.py` (up to 128 records per module, constant-folded by BSC with strict width/padding validation). Set `ELASTICY_ENCODER_BACKEND=bluesim` (or `--backend bluesim`) to cross-check via the independent Bluesim serialization path.

## Makefile Targets

```bash
make submodules         # run ./scripts/bootstrap.sh
make doctor             # check toolchain availability
make step-tl-proto      # generate protobuf stubs
make step-perf-install  # build and install step_perf wheel
make example-protos     # compile example/programs to protobufs
```

## Submodules

- `step_tl` is pinned to a commit in [stanford-ppl/step_tl](https://github.com/stanford-ppl/step_tl) (managing its own `step_perf_ir` and `step-perf` dependencies).
- `hwsim` and `elasticy` are ordinary directories in this repository.
- Run `./scripts/bootstrap.sh` after changing revisions to sync pinned dependencies.
