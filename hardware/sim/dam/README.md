# Distributed Bluesim simulation with DAM

This optional backend runs one persistent Bluesim process per node, controlled
by parallel DAM contexts. Data and credit channels have depth 20.

By default the mesh simulates **one chip**: the nodes compose into exactly the
monolithic fabric, so a 4x4 mesh of local `n=1` nodes is `designs/monolithic-n4-4x4.json`
tile for tile (12 IO, 16 MMU, 36 PMU, 16 CU). Interior nodes carry no IO units and
no blank routers; only nodes on a chip edge carry IO. The fabric and the cut come
from a design file -- see [designs/README.md](../../../designs/README.md).

`"chiplet": true` selects the historical layout instead, where every node is a
separate chip with its own IO ring, and a single compiled `GRID_N` model is reused
across runtime locations and rectangular meshes.

This directory is standalone within `hardware/`. It does not need
`compiler/`, its Python compiler dependencies, or `run_flow`.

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

From the repository root (or omit the `hardware/` prefix when running inside `hardware/`):

```sh
python3 hardware/sim/dam/cli.py build --grid-x 4 --grid-y 4 --grid-n 1
python3 hardware/sim/dam/cli.py run hardware/sim/dam/examples/tiny-linear/config.json
```

`build` resolves the design for that mesh and prints one model path per node
class, plus the driver. A one-chip mesh has several node classes -- six for a
4x4 cut -- because corner, edge and interior nodes are different shapes, so it
compiles that many models rather than one. `run` builds and caches them
automatically. The included example has pre-encoded instructions and data; no
instruction encoder or parent flow is needed.

A configuration supplies `grid_x`, `grid_y`, `grid_n`, `instructions`, `data_dir`,
and `run_dir`. `chiplet: true` asks for separate chiplets; `design` names a
specific design file. It may supply an explicit precompiled `model`, which only
makes sense for a uniform chiplet fabric. All path fields are resolved relative
to the configuration file. See
[the tiny-linear configuration](examples/tiny-linear/config.json), which pins
itself to the chiplet design because its instructions are placed for that fabric.
The backend writes the normalized configuration to `run_dir/runtime-config.json`
without changing the user's input configuration.

`credits`, `period`, and `bypass` select runtime boundary bandwidth between
chiplets. Defaults are 1, 1, and false. A one-chip fabric's node seams are cuts
through on-chip wiring and are never throttled, so `bypass` is forced there and
`"bypass": false` is rejected rather than quietly ignored.

Off-chip bandwidth is separate. A chiplet owns its own memory interface, so each
node keeps its in-hardware token bucket. A one-chip fabric has exactly one
interface no matter how many nodes it is cut into, so the driver arbitrates a
single chip-wide bucket instead (GH #49): nodes publish their clients' credit
wants in the per-cycle frame and consume grants from the next one, with no extra
round trip. `offchip_read_refill`, `offchip_write_refill` and
`offchip_refill_period` (defaults 2, 1, 1 -- the hardware rate) set that bucket,
and the environment variables `DAM_OFFCHIP_READ_REFILL`,
`DAM_OFFCHIP_WRITE_REFILL` and `DAM_OFFCHIP_REFILL_PERIOD` override them for a
run. A period above 1 expresses rates below one credit per cycle, which is what
it takes to make the cap bind: current graphs ask for roughly a tenth of the
hardware rate. `report.json` records `offchip_read_grants` and
`offchip_write_grants` so the achieved rate can be checked against the cap. `max_cycles`, `epoch_cycles`, and `quiet_cycles` default to
1000000, 256, and 20. `--timeout-secs` defaults to 600 and terminates the whole
driver/worker process group on timeout. `--log` chooses the merged log path.

Hardware/source/tool changes, local `GRID_N`, transport mode, topology and the
complete design fingerprint select a new cache entry under `artifacts/node-cache/`.
The hybrid pending-request bound depends on all source ports in the design, so
identical local node classes in different designs cannot share cached models.
Program inputs and runtime bandwidth do not select a new model.
Builds use dependency-aware parallel BSV compilation and parallel
native linking. Incomplete builds are not published; reused artifacts are hashed.
For direct uncached builds, use `build/build_node.py --grid-n N --build-dir DIR`.

The model launcher and companion `.so` need a compatible Bluespec runtime and host
architecture. Compile once on each target platform; Mac binaries do not run on Linux.

New models use protocol 7: an 18-word hello (the typed transport descriptor,
then the node's PMU spill slice width/height) and a seven-word location command
(node origin, scheduler corner, spill slice origin, neighbour mask). In a
one-chip design, six spill planes (the PMU NoC edge and the five BFS control
channels, `2*(Wn+Hn)` lanes each) follow the transport lanes of either
transport; they are paired by the design's link table, never throttled, and
their payloads are bounded only by the data envelope. A legacy envelope may
therefore exceed the transport payload widths; a hybrid one stays minimal.
Spill lanes keep legacy semantics under hybrid transport too: an offered flit
may be refused and stays queued until acknowledged, instead of being popped
ahead of the step like a credit-backed hybrid flit. The node reads its spill
placement through `node_spill_origin()` in the location frame. Protocols 5 and 6 (typed 16-word descriptor, four-word location) remain
accepted for models without spill lanes. The runtime also accepts original
protocol 3 and upstream's short-descriptor protocol 4 legacy models. The archived
hybrid baseline independently used version 4 for an incompatible typed format;
those models require their archived runtime or a rebuild, and are rejected by
the merged runtime before launch.

## Ownership

| Path | Responsibility |
| --- | --- |
| `node/` | Bluespec node wrapper and native protocol-v7 bridge |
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

From the repository root:

```sh
python3 hardware/sim/dam/setup_dam.py
cargo test --offline --manifest-path hardware/sim/dam/runtime/Cargo.toml
python3 -m pytest hardware/sim/dam/tests/test_backend.py
python3 -m unittest discover -s hardware/sim/dam/tests/fabric -p test_runtime.py -v
python3 -m unittest discover -s hardware/sim/dam/tests/node -p 'test_node*.py' -v
python3 hardware/sim/dam/tests/fabric/check_bandwidth.py
python3 hardware/sim/dam/tests/location/run_location_test.py
```

The tiny-linear example produces `examples/tiny-linear/data/23.hex` with SHA-256
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.
Remove that generated output before a fresh validation run.

To measure multiple fabrics without the parent compiler or a monolithic model:

```sh
python3 hardware/sim/dam/benchmarks/scaling.py --repeats 3 --grids 4 8 12 16
```

Each run gets fresh input/output files under `results/`. The runner verifies
numeric outputs and unchanged model hashes. On Linux, `--ten-core-check` adds an
8×8 comparison restricted to CPUs 0–9. This fixed small workload leaves most
chiplets idle; the results measure simulator throughput rather than useful
application scaling under full load.

Full compute workloads have been exercised at `GRID_N=1` on 2×2 through 16×16
meshes. `GRID_N=4` has a real 76-lane Bluespec ABI test crossing the 64-bit mask
boundary. Historical GRID_N=2 performance measurements are archived in the
parent repository; see the integration validation report for fresh coverage. Coordinates widen with the design (at least 6 bits, up to the supported 128×128 mesh).
Local connection tables remain at 20 entries. Setup waiters use a shared
80-record local queue (four ingress directions × 20); overflow preserves
end-to-end fallback and retries private setup from the source after 64 cycles.
Completion requires all hardware finished/idle plus a final quiet suffix with
no outstanding boundary flits; this does not prove arbitrary hidden internal
buffers are empty. Queue depth is buffering, not 20 cycles of lookahead.

## Optimized model configuration

The default cached model uses one-bit scalars, one physical lane in each mesh
direction, and C++ `-O2`. This scalar width is for simulation speed: numerical
results can differ from the original four-bit configuration. The hardware's
non-DAM default remains four bits; `SIM_SCALAR_BITS` controls the BSV type.

`cli.py build` accepts `--scalar-bits 1|4`, `--opt-level 0..3`, and
`--link-mode ordinary|symbolic`. Run JSON accepts the corresponding `scalar_bits`,
`opt_level`, and `link_mode` keys. These settings and the actual C++ compiler are
part of the model cache key. `CXX` selects the compiler (otherwise prefer
`clang++`, then `c++`); `DAM_BUILD_JOBS` bounds parallel schedule compilation.
The ordinary link mode removes BSC's Linux `-Bsymbolic` binding flag; symbolic
mode retains BSC's platform defaults. macOS has no Linux `-Bsymbolic` binding.

Protocol version 3 advertises one-lane geometry. The data BDPI envelope remains
1086 bits; the internal one-bit VC flit is narrower. Programming uses a separate
8192-bit envelope for either scalar width. The unified IO configuration includes
its ragged-extent table and exceeds the previous 4096-bit envelope. Compile-time
checks ensure the hardware payloads fit. Programming padding is truncated
before `write_config`; it does not become part of the mesh data flit. The DAM
library itself is unchanged and remains pinned by `setup_dam.py`.

The shipped tiny-linear instructions are encoded for the latest shared-meta
hardware with **one-bit** scalars. Regenerate them with:

```bash
python3 hardware/sim/dam/examples/tiny-linear/encode.py --scalar-bits 1
python3 hardware/sim/dam/cli.py run hardware/sim/dam/examples/tiny-linear/config.json
```

Changing only the mesh size or bandwidth in the JSON reuses the model. Changing
scalar width also requires re-encoding and setting `scalar_bits` in the JSON.
`run_flow` performs both steps consistently. All workers acknowledge their runtime
locations before global instruction loading and start. Set `DAM_PROGRESS=1` to
log each placement acknowledgment and globally completed epoch in `driver.log`;
these diagnostics do not change simulated cycles or completion checks.

DAM streams configurations directly into each node. Programs with 1,024 or more
instructions use a fresh `run_dir/node-data-*` view: tensor assets are linked from
`data_dir`, and the unused standalone decoder receives a zero-count ROM image.
The original encoded program stays intact and is still checked against
`data_dir/instructions.hex`. New output files from these larger programs live in
the data view; existing linked files retain their original locations. Smaller
programs keep the existing `data_dir` working-directory behavior. This does not
enlarge instruction ROMs or local interconnect tables.

DAM opens address-stream images by their full nonnegative signed 32-bit file ID
through the Bluesim file registry. Filenames remain `<id>.hex`; the native helper
returns ordinary Bluesim handles, so reads, writes, and close operations retain
the existing adapter behavior. Standalone builds keep the legacy static path
table. `test_address_image.py` checks real file round trips across ID 511 and at
the signed 32-bit maximum.


For shape/control validation with tensor-file output deferred, set `DAM_MOCK_TENSOR_WRITES=1`. Workers receive `+mock-tensor-writes`: the address engine still accepts every write and emits AW events with the original file ID, but the file adapter discards write payloads. Real metadata/selector reads and the default file-writing behavior are unchanged. This switch does not validate output tensor files.

Protocol v4 relocates a node with four words: node x/y and scheduler-corner
x/y. Non-chiplet plans pass the global chip origin; chiplet and legacy uniform
plans pass each chip's origin. Cached v3 models must be rebuilt. Router ingress
returns acceptance for the selected VC; rejected flits remain at their source.
