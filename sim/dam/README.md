# Distributed Bluesim simulation with DAM

This optional backend runs one persistent Bluesim process per chiplet, controlled
by parallel DAM contexts. A single compiled local `GRID_N` model is reused across
runtime locations and rectangular meshes. Data and credit channels have depth 20.

This directory is standalone within the Elasticy repository. It does not need
`elasticy-integrated`, its Python compiler dependencies, or `run_flow`.

## Requirements

- Bluespec compiler and runtime (`bsc` and `bluetcl` on PATH, or `BSC` for builds).
- A C/C++ compiler, Make, Python 3.10+, and Rust 1.88+ with Cargo.
- The repository's `bsc-contrib` libraries: initialize that submodule after cloning.
- Git/network access for the first dependency setup; Cargo's normal offline mode
  (`CARGO_NET_OFFLINE=true`) works once dependencies are cached.

Bluespec and Rust remain optional for users who do not select this backend.
The DAM fork is cloned under ignored `deps/dam`, pinned to
`73e2b10793e45921829f959a700e73cc8118b03e` in `const-antin/DAM-RS`.
No patch application or additional project repository is required.

## Build once, compose at runtime

From the Elasticy repository root:

```sh
python3 sim/dam/cli.py build --grid-n 1
python3 sim/dam/cli.py run sim/dam/examples/tiny-linear/config.json
```

`build` prints the model and driver paths. `run` also builds/caches the model
automatically when the configuration omits `model`. The included example has
pre-encoded instructions and data; no instruction encoder or parent flow is needed.

A configuration supplies `grid_x`, `grid_y`, `grid_n`, `instructions`, `data_dir`,
and `run_dir`. It may supply an explicit precompiled `model`. All path fields are
resolved relative to the configuration file. See
[the tiny-linear configuration](examples/tiny-linear/config.json).
The backend writes the normalized configuration to `run_dir/runtime-config.json`
without changing the user's input configuration.

`credits`, `period`, and `bypass` select runtime boundary bandwidth. Defaults are
1, 1, and false. `max_cycles`, `epoch_cycles`, and `quiet_cycles` default to
1000000, 256, and 20. `--timeout-secs` defaults to 600 and terminates the whole
driver/worker process group on timeout. `--log` chooses the merged log path.

Hardware/source/tool changes and local `GRID_N` changes select a new cache entry
under `artifacts/node-cache/`. Mesh dimensions, program inputs, locations and
bandwidth do not. Builds use dependency-aware parallel BSV compilation and parallel
native linking. Incomplete builds are not published; reused artifacts are hashed.
For direct uncached builds, use `build/build_node.py --grid-n N --build-dir DIR`.

The model launcher and companion `.so` need a compatible Bluespec runtime and host
architecture. Compile once on each target platform; Mac binaries do not run on Linux.

## Ownership

| Path | Responsibility |
| --- | --- |
| `node/` | Bluespec node wrapper and native protocol-v2 bridge |
| `runtime/` | Rust worker lifecycle, mesh, bandwidth and collective completion |
| `build/`, `backend.py`, `cli.py` | Build/cache management and standalone execution |
| `tests/` | Cache, transport, hardware location, bandwidth and runtime checks |
| `examples/` | Small prepared workloads requiring no parent compiler |
| `benchmarks/` | Standalone fabric scaling runner with fresh-output verification |
| `deps/`, `artifacts/`, `runtime/target/`, `results/` | Ignored dependencies and generated files |

The parent project retains workload generation, placement, the small instruction
encoder, and cross-simulator analysis. Its `scripts/dam_backend.py` only prepares
assets and invokes `backend.run_config(...)`. The standalone backend returns
success plus a merged log; numerical output validation remains the caller's job.

## Verification

From the Elasticy repository root:

```sh
python3 sim/dam/setup_dam.py
cargo test --offline --manifest-path sim/dam/runtime/Cargo.toml
python3 -m pytest sim/dam/tests/test_backend.py
python3 -m unittest discover -s sim/dam/tests/fabric -p test_runtime.py -v
python3 -m unittest discover -s sim/dam/tests/node -p 'test_node*.py' -v
python3 sim/dam/tests/fabric/check_bandwidth.py
python3 sim/dam/tests/location/run_location_test.py
```

The tiny-linear example produces `examples/tiny-linear/data/23.hex` with SHA-256
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.
Remove that generated output before a fresh validation run.

To measure multiple fabrics without the parent compiler or a monolithic model:

```sh
python3 sim/dam/benchmarks/scaling.py --repeats 3 --grids 4 8 12 16
```

Each run gets fresh input/output files under `results/`. The runner verifies
numeric outputs and unchanged model hashes. On Linux, `--ten-core-check` adds an
8×8 comparison restricted to CPUs 0–9. This fixed small workload leaves most
chiplets idle; the results measure simulator throughput rather than useful
application scaling under full load.

Full compute workloads have been exercised at `GRID_N=1` on 2×2 through 16×16
meshes. `GRID_N=2` has a real 88-lane Bluespec ABI test but still needs a full
compute workload. The full mesh must fit the 64×64 hardware coordinate space.
Completion requires all hardware finished/idle plus a final quiet suffix with
no outstanding boundary flits; this does not prove arbitrary hidden internal
buffers are empty. Queue depth is buffering, not 20 cycles of lookahead.
