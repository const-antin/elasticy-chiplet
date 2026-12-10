# elasticy-chiplet

End-to-end compiler, hardware, and cycle-accurate simulator repository for multi-chiplet **Elasticy** fabrics. It combines **compiler/** (STeP lowering, placement, routing, and BSV config codegen), **rustsim/** (pure-Rust / DAM software operator and fabric simulators), **hardware/** (Bluespec RTL, placed DAM multi-context simulator, unplaced OOC Bluesim DAM simulator, and Ramulator2 bridge), **designs/** (fabric & chiplet topology definitions), and **step_tl/** (STeP frontend as a submodule).

```mermaid
flowchart LR
  A["STeP program\n(Python)"] --> B["graph.pb"]
  B --> C["compiler/ (PnR)\n(Rust)"]
  C --> D["PackedConfigs.bsv"]
  D --> E["hardware/ (DAM)\n(Bluesim)"]
```

## Repository Layout

| Path | Contents |
|------|----------|
| `designs/` | Single-source-of-truth fabric JSONs (`monolithic-*`, `chiplet-*`), generator, BSV layout emitter, and neighbor-topology checks ([designs/README.md](designs/README.md)) |
| `example/programs/` | STeP Python workload programs |
| `compiler/` | Rust STeP compiler, downtiler, chiplet-aware placer/router, and BSV config codegen (`bin/pnr`) |
| `rustsim/` | Pure-Rust / DAM software operator simulator (`df/`, `prepack_df_sim.rs`), Rust fabric simulator (`fabric/`, `bsv_runtime/`), and visualizers (`tools/`) |
| `hardware/` | Bluespec hardware (`src/`), placed DAM multi-context simulator (`sim/dam/`), unplaced OOC Bluesim DAM simulator (`sim/operators/`), and Ramulator2 memory bridge (`sim/ramulator_io/`) |
| `docs/` | Architecture, compiler (`docs/compiler/`), and hardware (`docs/hardware/`) documentation |
| `scripts/` | End-to-end flow runner (`run_flow.py`), DAM backend glue, instruction encoder, analysis/plotting scripts, and bootstrap script |
| `tests/` | Integration, unit, and regression test suites |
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
| `compiler` / `rustsim` | Rust toolchain (`cargo build --manifest-path compiler/Cargo.toml --bin pnr`) |
| `hardware` | `bsc` (Bluespec compiler) on `PATH` (optional Ramulator2 via `hardware/sim/ramulator_io/build_ramulator.py`) |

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

### Example: Qwen MoE on a `GRID_N=4` Elasticy Fabric

The `dynamic_combined_elasticy_qwen_real` program (`example/programs/dynamic_combined_elasticy_qwen_real.py`) models a full Qwen1.5-MoE-A2.7B layer (hidden 2048, 16 heads, 60 routed experts top-4 + shared expert) on a monolithic `GRID_N=4` fabric (`designs/monolithic-n4-2x2.json`, partitioned into 2×2 = 4 DAM contexts).

1. **Rust software dataflow simulator (`rustsim/df`)** — unplaced functional/dataflow simulation:

```bash
python3 scripts/run_flow.py dynamic_combined_elasticy_qwen_real -cd \
  --dfsim-backend software \
  --dfsim-real-hex \
  --dfsim-timeout-secs 0
```

2. **Unplaced Bluesim (`hardware/sim/operators/`)** — independent cycle-accurate Bluesim operators wrapped in DAM contexts:

```bash
# Quick end-to-end run with default operator settings
python3 scripts/run_flow.py dynamic_combined_elasticy_qwen_real -cd \
  --dfsim-backend bluesim

# Fast timing run (1-bit scalars, mocked tensor IO, trace disabled, 16 threads)
HWSIM_OPERATOR_EXPORT_ONLY=1 python3 scripts/run_flow.py dynamic_combined_elasticy_qwen_real -cd \
  --dfsim-backend bluesim
python3 hardware/sim/operators/run.py \
  example/out/dynamic_combined_elasticy_qwen_real/compiler/operator-dfsim/graph.json \
  --data-dir example/out/dynamic_combined_elasticy_qwen_real/step \
  --scalar-bits 1 --tensor-io mock --trace off --threads 16 --max-cycles 5000000
```

3. **Placed Bluesim using 4 DAM contexts (`hardware/sim/dam/`)** — full place-and-route and cycle-accurate fabric simulation on `GRID_N=4` split into 2×2 DAM contexts:

```bash
python3 scripts/run_flow.py dynamic_combined_elasticy_qwen_real -cpe \
  --design monolithic-n4-2x2 \
  --elasticy-backend dam \
  --dam-scalar-bits 1 \
  --dam-max-cycles 5000000
```

> All three modes can also be invoked via the CI wrapper `scripts/ci_qwen_lagos.py --mode {rust-dfsim,bluesim-ooc,placed-dam-n4} --out-dir <dir>`.

### Stage Flags

Combine single-character flags freely (no flags = all stages except `-d`):

| Flag | Stage |
|------|-------|
| `-c` | **c**ompile: STeP Python → `graph.pb` + `.npy` |
| `-s` | **s**imulate: `step_perf` → `golden.json` + `step_perf_viz.html` |
| `-p` | **p**lace-and-route: `compiler/` (`bin/pnr`) → `PackedConfigs.bsv` + `placement.html` |
| `-d` | **d**fsim: unplaced OOC Bluesim DAM (`hardware/sim/operators/`) or software `rustsim/df/` (`HWSIM_DFSIM_BACKEND=software`) |
| `-x` | he**x**: `.npy` → `.hex` for hardware IO |
| `-e` | **e**lasticy: placed cycle-accurate Bluesim / DAM simulation (`hardware/sim/dam/`) |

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
└── compiler/       # PackedConfigs.bsv, placement.html, dam/run-*/
```

After `-p`, open `compiler/placement.html` in a browser to inspect chiplet boundaries, group IDs, emitted hardware SIDs, and cross-chiplet connections.

## DAM Multi-Context Backend

Use `--elasticy-backend dam` to compose cached per-class Bluesim node models instead of compiling one monolithic binary per system size. Models are cached under `hardware/sim/dam/artifacts/node-cache/` with SHA-256 integrity checks.

- Defaults to **hybrid VC transport**, **1-bit scalars** (`--dam-scalar-bits 4` for 4-bit), and C++ `-O2` (`--dam-opt-level 0..3`).
- Control compilation with `CXX=clang++`, `DAM_BUILD_JOBS=<N>`, `--dam-max-cycles`, and `--dam-timeout-secs`.
- Logs merge into `compiler/elasticy_bluesim.log`, with per-node logs and `report.json` under `compiler/dam/run-*/`.
- See [hardware/sim/dam/README.md](hardware/sim/dam/README.md) for standalone usage.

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
- `compiler/step_perf_ir` and `hardware/bsc-contrib` are git submodules initialized by `./scripts/bootstrap.sh`.
- `compiler/`, `rustsim/`, and `hardware/` are ordinary directories in this repository.
- Run `./scripts/bootstrap.sh` after changing revisions to sync pinned dependencies.
