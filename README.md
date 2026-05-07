# elasticy-integrated

Meta-repository that pins **[step_tl](step_tl/)** (STeP in Python, branch `hwsim`), **[hwsim](hwsim/)** (branch `feature/parallel-downtiler-with-placer`), and **[elasticy](elasticy/)** (branch `feature/throughput_focused` — latest remote branch whose tip was authored by Nathan Sobotka, `nsobotka`, at the time this was updated) in one workspace.

## Clone and update

```bash
git clone --recurse-submodules git@github.com:<you>/elasticy-integrated.git
cd elasticy-integrated
```

If you already cloned without submodules, use the bootstrap script (recommended) or `make submodules`:

```bash
./scripts/bootstrap.sh
```

Do **not** rely on a bare `git submodule update --init --recursive` from this repo root: **`hwsim` records a submodule gitlink `bluespec` that has no entry in `hwsim/.gitmodules`**, so Git aborts when recursing into `hwsim`. The bootstrap script initializes **`hwsim/step_perf_ir`** (required for builds) and **`elasticy`** nested submodules without hitting that path.

To move **hwsim** and **elasticy** to the latest commit on their tracked branches (see [`.gitmodules`](.gitmodules)):

```bash
git submodule update --remote hwsim elasticy
./scripts/bootstrap.sh
```

## Pinned revisions (update when you have a known-good triple)

Record new SHAs here whenever you bump submodules so results stay reproducible.

| Submodule | Branch | Commit (at integration time) |
|-----------|--------|------------------------------|
| `step_tl` | `hwsim` | `c31ae27985ecb5c5e8f394b47239435ba9ebb719` |
| `hwsim` | `feature/parallel-downtiler-with-placer` | `e50675eba8251c2cd714f1aa2de904dec77d2bbe` |
| `elasticy` | `feature/throughput_focused` | `951f1c0d85d3b1bcb526529cba6d11083eada981` |

## Artifact flow

STeP builds a program graph and runs simulation; it can emit a protobuf graph (often named `graph.pb` in tests) in the **current working directory**. The repo’s own scripts sometimes copy that file next to `hwsim` for downstream use (see `step_tl/gen_test_suit.sh`).

```mermaid
flowchart LR
  step_tl[step_tl_STeP]
  graph_pb[graph_pb_and_hex]
  hwsim[hwsim_Rust]
  elasticy[elasticy_BSV]
  step_tl --> graph_pb
  graph_pb --> hwsim
  hwsim --> elasticy
```

**`hwsim` and `step_perf_ir`:** `hwsim` vendors the Git submodule [`step_perf_ir`](https://github.com/stanford-ppl/step_perf_ir) at [`hwsim/step_perf_ir`](hwsim/step_perf_ir) (see [`hwsim/.gitmodules`](hwsim/.gitmodules)). [`hwsim/build.rs`](hwsim/build.rs) compiles `step_perf_ir/proto/{datatype,func,ops,graph}.proto` with `prost`; Rust code (e.g. [`hwsim/src/simple_step_perf_parser.rs`](hwsim/src/simple_step_perf_parser.rs)) imports the generated `step_perf_ir_proto` types. **Without initializing this submodule, `cargo build` in `hwsim` will fail** when `build.rs` cannot find those `.proto` files.

**Note:** On this branch `hwsim` loads compiled graphs through the **step_perf IR** protobuf path above; STeP’s `graph.pb` must match that schema for parsers in `hwsim` to consume it. There is no obvious standalone `main` binary in `hwsim`—expect to drive flows via `cargo test` or your own harness.

## Entry points (from STeP `hwsim` branch)

- [`step_tl/tests/test_elasticy.py`](step_tl/tests/test_elasticy.py) — attention / layer norm style graph; calls `simulate(..., "graph.pb")` (writes `graph.pb` under the process CWD when that path is used).
- [`step_tl/simple_test_hwsim/gen_kernels.py`](step_tl/simple_test_hwsim/gen_kernels.py) — smaller kernels; uses `sim.hwsim_ser.serialize` / `HWSimConfig` to emit `.pb` files (paths in the script are hard-coded to a developer machine; adjust for your layout).

## Prerequisites (by submodule)

### step_tl

- Use Conda from [`step_tl/environment.yml`](step_tl/environment.yml) (Python 3.12 and pinned pip deps).
- Put `step_py` on `PYTHONPATH`. Upstream [`step_tl/setup.sh`](step_tl/setup.sh) is a starting point; a reliable pattern is:

  ```bash
  cd step_tl
  export PYTHONPATH="$(pwd)/src:$(pwd)/src/step_py:$(pwd)/src/sim:$(pwd)/src/proto:${PYTHONPATH:-}"
  ```

- Run tests with `pytest` from that environment, for example:

  ```bash
  pytest tests/test_elasticy.py::test_attention -q
  ```

### hwsim

- Rust toolchain (`cargo`) and **`protoc`** on `PATH` (used by `prost-build` in `build.rs`).
- After cloning, initialize **`step_perf_ir`** (done automatically by [`scripts/bootstrap.sh`](scripts/bootstrap.sh)):

  ```bash
  (cd hwsim && git submodule update --init step_perf_ir)
  ```

- Optional: `external/ramulator2_wrapper` is another `hwsim` submodule; the commit pinned by some `hwsim` revisions may not exist on the remote—in that case skip it unless you need it.
- If Cargo’s built-in Git fetch fails for a dependency but `git clone` works, enable Git CLI fetch in Cargo ([`net.git-fetch-with-cli`](https://doc.rust-lang.org/cargo/reference/config.html#netgit-fetch-with-cli)), for example in `~/.cargo/config.toml`:

  ```toml
  [net]
  git-fetch-with-cli = true
  ```

- Build / test:

  ```bash
  cd hwsim
  cargo build
  cargo test
  ```

### elasticy

- Bluespec (`bsc` in `PATH`), plus build Ramulator2 as in [`elasticy/README.md`](elasticy/README.md).
- Run tests: `make auto_tests` from the `elasticy` root (see upstream README for details).

## Scripts

- [`scripts/bootstrap.sh`](scripts/bootstrap.sh) — Initializes top-level submodules, then `hwsim/step_perf_ir`, then nested `elasticy` submodules (avoids broken `git submodule --recursive` through `hwsim`).

## End-to-end flow

The orchestrator `scripts/run_flow.py` drives the full pipeline from a STeP program to cycle-accurate Bluesim.

### Quick start

```bash
# Full flow (all stages):
python3 scripts/run_flow.py tiny_linear

# Or use make:
make flow PROGRAM=tiny_linear SEED=42
```

### Stage flags

Select individual stages with single-character flags (combine freely):

| Flag | Stage | What it does |
|------|-------|--------------|
| `-c` | compile | STeP program → `graph.pb` + `.npy` tensors |
| `-s` | simulate | Run `step_perf.run_graph` → `golden.json` |
| `-p` | pnr | hwsim: downtile → pack → place → `PackedConfigs.bsv` |
| `-d` | dfsim | Enable DAM dataflow sim during PnR |
| `-x` | hex | `.npy` → retiled `.hex` for elasticy IO |
| `-e` | elasticy | Phase A (instructions.hex) + Phase B (Bluesim) |

No flags = run all stages (`-cspxe`, with `-d` off by default).

```bash
python3 scripts/run_flow.py tiny_linear -cs      # compile + simulate only
python3 scripts/run_flow.py tiny_linear -pe      # PnR + elasticy (assumes .pb exists)
python3 scripts/run_flow.py tiny_linear -cspxe   # everything explicit
```

### Writing a new program

Add a Python file under `example/programs/` that exposes:

```python
def build_graph(seed: int = 42) -> MultiDiGraph:
    ...
```

See `example/programs/tiny_linear.py` for the template.

### hwsim PnR binary

```bash
cargo run --bin pnr -p hwsim -- --pb input.pb --out-dir ./output [--par-factor 1] [--dfsim]
```

### Prerequisites for the full flow

| Component | Requirement |
|-----------|-------------|
| step_tl protos | `make step-tl-proto` (needs `protoc`, `step_perf_ir` submodule) |
| step_perf | `cd step_tl/step-perf && cargo build && maturin develop` |
| hwsim | `cargo build -p hwsim` (needs SSH to Hop dependency) |
| elasticy | `bsc` on PATH, Ramulator2 built |
| Python | Conda env from `step_tl/environment.yml` (torch, numpy, sympy, networkx) |

### Output layout

```
example/out/<program>/
├── config.json          # seed, program name
├── <stem>.pb            # protobuf graph
├── *.npy                # tensor data (from serialize)
├── golden.json          # step_perf simulation results
├── *.hex                # retiled tensors for elasticy
├── *_metadata.hex       # shape metadata for elasticy
└── hwsim/
    ├── PackedConfigs.bsv
    ├── *_placement_map.html
    └── *.dot
```
