# elasticy-chiplet

This worktree branches from `origin/main` at `78b2324a`. Chiplet builds use
`IO_3META_PMU`: **IO → Meta → Meta → Meta → PMU**, with an optional `pmu1`
configuration. Existing IO source configurations bypass the new PMU. Rebuild
compiled configuration images; the group-config union now includes a new tag.
Non-chiplet builds retain `IO_3META`.

The IO PMU joins the chiplet memory network and shares the IO group's existing
read/write credit budget fairly. It uses the same PMU storage, spill, cache,
and completion mechanisms as the other memory groups. No router dimensions,
physical ports, or 20-connection local interconnect limits are increased.
This provides the hardware and compiler foundation; cross-kernel prefetch
policy and production scheduling are future work. A runnable
[ten-kernel RTL overlap demonstration](examples/chiplet_overlap/HARDWARE.md)
now exercises the real IO group, regular linked-storage PMU, and token handshakes. Run
`python3 scripts/run_chiplet_overlap_hardware.py --bsc /path/to/bsc` for hardware
traces and a comparison with serialized and one-slot controls. The smaller
[native Rust experiment](examples/chiplet_overlap/README.md) is also available.
The [tensor-parallel RTL comparison](examples/chiplet_overlap/TENSOR_PARALLEL.md)
tests delayed activations with prefetch and extra compute capacity separately
and together.
[PMU token lookahead](examples/chiplet_overlap/TOKEN_LOOKAHEAD.md) now buffers
64 outgoing references/End messages per PMU so small token-path FIFOs do not
immediately stall input; data-storage limits remain enforced.
The [double-double buffering Bluesim proof](examples/chiplet_overlap/DOUBLE_BUFFER.md)
exercises two production PMUs with two live vectors each, retained A references
across B reconfiguration, and ten checked tensor-parallel kernels.

The regular PMU and free lists are ported from `isca/reproduce-all-models`
at `84d3f93d`, retaining this branch's accumulator completion network and compact
token queue. The speculative allocator now pauses during reconfiguration,
resolving the regular-PMU `G0041` scheduling cycle. All five prefetch-buffer
Bluesim cases pass: the fast overlapped case completes in **53,342 cycles**,
versus **76,761** serialized, with eight retained references and no missed
deadlines. All use regular `BSV_PMU`, with no cache backend or L2 stub. Giving A four
staging slots removes all extra memory-fill gaps across the ten-kernel burst;
B still has two slots. The regular-PMU IO-group demos also pass all controls:
52,040 cycles for the dependent overlap run and 53,638 cycles for late-input
tensor parallelism with fast compute and prefetch (zero missed deadlines).

The [persistent-PMU request comparison](examples/chiplet_overlap/DOUBLE_BUFFER.md#persistent-pmus-and-independent-request-streams)
keeps both PMUs configured. Rolling reuse with two streams reaches 66.7% of
the configured MAC issue capacity at the original memory rate. A rate-matched
four-stream control with 50% more memory bandwidth reaches 100% steady issue
and zero missed deadlines over 20 jobs; overloaded controls remain explicit.
Run `python3 scripts/run_pmu_rolling.py --bsc /path/to/bsc`.

Earlier foundation validation passed 101 Python tests, 16 focused Rust tests,
cache-backed IO group completion and both memory variants' system type checks.
The demonstrations remain directed hardware fixtures, not full application
qualification or a production cross-kernel scheduler.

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
Explicit regular-grid hints seed both searches before annealing. `Linear_Spatial`
uses its K-by-N grid; row-TP, GPT-OSS expert pipelines, and sequence-parallel KV
readers use compact row-major rank grids (64 ranks become 8×8). The coarse stage
and default joint search can transpose or mirror either axis of a complete
ownership domain, preserving local tile offsets and every owner/co-location/pin
constraint. Internal-only refinement never performs these domain moves.
`on_chiplet(domain=..., shard=..., grid_shape=(rows, columns))` supplies the same
hint to custom kernels; `shard = row * columns + column`. `group_id` remains an
execution context. Hints are optional and soft: shapes that do not fit, cannot
respect earlier phase bindings, or exhaust legal placement retries fall back to
ordinary placement; successfully seeded domains are retained. Multiple operation
families with the same ownership domain deliberately transform together.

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

## Instruction encoding

The `-e` and `-g` flow stages use `scripts/encode_packed_chunks.py` for generated
`PackedConfigs.bsv` programs. The original typed records and context emission
order are retained; BSV still type-checks and packs every instruction. The
constant-only writer compiles at most 128 records per module, with two concurrent
chunk builds after dependencies are ready. BSC folds each packed record into a
literal Verilog bit vector. A strict reader collects those literals directly:
there is no runtime selector, C++ encoder build, or simulator execution.
Expressions, unknown bits, inconsistent widths, and incorrect counts are rejected.
Unused tagged-union padding is zeroed; instruction fields and wire format are unchanged.

`ELASTICY_ENCODER_BACKEND=bluesim` selects an independent serialization path,
which writes the same packed records in 32-bit pieces and runs Bluesim. The helper
also exposes this as `--backend bluesim`. This is useful for verifying a new BSC
version if the literal reader rejects a changed Verilog output format.

Logs and timing/size reports live under `hwsim/encoder/run-*/`. Each invocation has
fresh build directories so changing coordinate widths or scalar/FPGA macros cannot
reuse incompatible objects. The final instruction stream is published only after
all chunks pass validation. The legacy generated smoke module remains available
as a separate reference for direct `make` users.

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

### GPT-OSS on 64 physical chiplets

The full BS=1, context=2048 fixture can place its TP64/EP1 expert pipelines on
an 8×8 chiplet fabric with `GRID_N=4` (9×10 routers per chiplet, 72×80 overall).
`GPT_OSS_PHASED=1` gives the final residual its own context, removing the
attention → expert → attention context cycle. The compiler currently packs
these into two execution phases: attention/router/KV update, then expert waves
and final residual. Four selected experts pass through the same 64 rank pipelines.

```bash
GPT_OSS_FULL=1 GPT_OSS_CONTEXT=2048 GPT_OSS_LAYER_INDEX=1 \
GPT_OSS_TP=64 GPT_OSS_EP=1 GPT_OSS_PHASED=1 \
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 DAM_PROGRESS=1 \
HWSIM_PLACER_SEED=42 HWSIM_ANNEAL_ITERS=5000 \
HWSIM_CHIPLET_ANNEAL_MODE=incremental HWSIM_DUMP_PACKING_DETAILS=1 \
python3.11 scripts/run_flow.py gpt_oss_layer -cpxe \
  --chiplets --separate-chiplets \
  --chiplet-grid-x 8 --chiplet-grid-y 8 --chiplet-grid-n 4 \
  --elasticy-backend dam --dam-scalar-bits 1 \
  --out-dir example/out/gpt_oss_tp64_grid8x8_n4_phased

python3.11 scripts/gpt_oss_chiplet_routes.py \
  --out-dir example/out/gpt_oss_tp64_grid8x8_n4_phased
```

The route extractor checks rank colocation, distinct chiplet ownership, and
every expert reduction edge against the final placed graph. Its
`hwsim/chiplet-routes.json` records exact source/destination router coordinates
and X-then-Y data routes, including accumulators moved by lowering. These are
programmed routes, not a timed packet trace. The instruction encoder and DAM
nodes use matching seven-bit coordinates. Connection tables remain at 20;
local setup waiting metadata has overflow fallback and delayed source retry.

The DAM run uses regular PMUs. Its narrow arithmetic checks hardware token-flow
completion, not BF16 numerical accuracy or a BF16 HBM bandwidth guarantee.
The synthetic full-size fixture specializes top-k to a checked host selection;
its separate STeP numerical tests validate the layer math.

For this control/transport run, synthetic tensor payloads bypass the fixture's
FP32 file encoding; metadata, address generators, regular PMUs, compute, and
interconnect still execute. Accepted output writes still emit `AW_TRACE` and
`AW_END` events. Run `scripts/check_gpt_oss_bluesim.py` with `--out` pointing to
the output directory, `--run` to the exact `hwsim/dam/run-*` directory, and
`--output` to the audit JSON path. It requires all 64 chiplets to finish and
all 18 native output streams (252 tiles) to drain. This is additional to the
DAM backend's completion and model-integrity checks.

Optional BSC source patches live in `scripts/compiler-patches/`. The SCC patch
preserves traversal order while avoiding repeated list concatenation. The
rule-relation patch builds its two diagnostic tables in one strict pass,
avoiding retention of the entire list of rule pairs. Neither changes the
instruction format or scheduling relationships. `check_rule_relations.py`
extracts the actual before/after function bodies for equivalence tests and a
memory benchmark; pass `--before`, `--after`, `--ghc`, and `--output`. The patch
has passed the banked setup-admission Bluesim test with identical elaborated
binaries. On the full `grid_n=4` chiplet module, serialization completed in
83.82 seconds with about 12.3 GiB observed resident memory; the previous
compiler exhausted a 28 GiB heap at that stage. These are compiler measurements,
not full-layer execution results.
