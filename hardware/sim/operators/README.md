# Independent hardware dfsim

`run_flow.py ... -d` now executes real Elasticy Bluespec hardware in independent
Bluesim instances in one native process. A bounded worker pool advances the models;
DAM bounded channels connect graph edges. Packing, placement,
fabric scheduling and the NoC are absent. Each graph node owns its hardware state;
instances reuse compiled code while retaining separate hardware and file state.

From the repository root, with the normal reproduction dependencies installed:

```sh
python scripts/run_flow.py tiny_linear -cd
```

The first run compiles operator models and the Rust DAM runtime. Subsequent runs
reuse content-addressed models. `bsc`, a C++ compiler, Rust/Cargo and the Python
frontend dependencies must be available. Initialize the pinned DAM checkout with
`python hardware/sim/dam/setup_dam.py` if it is missing. The repository's
`bootstrap_reproduction.py` handles archived dependency commits; retain the base
branch's current `step_tl` gitlink after running that bootstrap (including the
GPT-OSS import).

The `-d` stage writes `example/out/<program>/compiler/operator-dfsim/graph.json` and
`OperatorConfigs.bsv`, followed by an isolated `runs/<run>/` directory containing:

- `result.json`: completion or failure, cycle counts, FIFO occupancy peaks,
  transfer counts and cycles blocked by full downstream ports. Wall-clock fields
  separate worker startup, configuration, simulation and total runtime.
- `trace.jsonl`: accepted transfers, node/port IDs, cycles and raw hardware bits.
- `node-*.log`: hardware diagnostics, IO events and PMU traffic statistics.
- `data/`: real input images and hardware-written output images.
- `runtime.json`: the exact model paths, configuration words and edge settings.
- `progress.json`: current startup/configuration/simulation phase, worker count
  during startup, and cycle/transfer counts during simulation; refreshed every
  five seconds while work advances.

`latest-run.txt` points to the latest run. Hardware traces have their own format;
the legacy software dfsim visualizer is not run on them.

## Configuration

| Environment variable | Default | Meaning |
| --- | --- | --- |
| `HWSIM_DF_CHANNEL_CAPACITY` | `20` | Bounded DAM FIFO depth per graph edge |
| `HWSIM_OPERATOR_BACKEND` | `native` | In-process models; `process` selects the socket reference backend |
| `HWSIM_OPERATOR_TENSOR_IO` | `real` | `mock` uses zero tensor reads and discards tensor writes; metadata I/O stays real |
| `HWSIM_OPERATOR_THREADS` | `8` | Native worker count, capped at the number of operators; try `1` for small graphs |
| `HWSIM_OPERATOR_TRACE` | `on` | Set `off` for throughput measurements |
| `HWSIM_OPERATOR_LATENCY` | `1` | Minimum edge delay in hardware cycles, positive |
| `HWSIM_OPERATOR_SCALAR_BITS` | `4` | Existing reduced-width hardware scalar format (`1` or `4`) |
| `HWSIM_OPERATOR_PMU_SETS` | `128` | Local PMU sets per independent memory operator |
| `HWSIM_OPERATOR_MAX_CYCLES` | `1000000` | Execution cycle limit |
| `HWSIM_DF_SIM_TIMEOUT_SECS` | `600` | Execution wall-clock limit; `0` disables it |
| `HWSIM_OPERATOR_BUILD_JOBS` | Up to `6` | Concurrent model builds and configuration-encoding batches; also `--build-jobs` |
| `HWSIM_OPERATOR_DIR` | Stage-dependent output directory | Export and run location |

Compilation is excluded from the execution timeout. Graph execution waits until
every instance is configured. The optional process backend uses up to 16 parallel
startups and 60-second startup/socket exchange deadlines.
Configuration expressions are deduplicated and only uncached expressions are
encoded in batches of up to 256 using the same BSV `pack` definitions. Packed
configuration words are cached across programs, independently of graph node IDs. `--dfsim-timeout-secs` still works.
These FIFO capacities are graph-edge bounds, separate from physical interconnect
connection tables. The physical tables' local limit of 20 is unchanged.

For a previously exported graph:

```sh
python hardware/sim/operators/run.py path/to/graph.json --data-dir path/to/step \
  --depth 20 --latency 1
```

`HWSIM_OPERATOR_EXPORT_ONLY=1` exports without building/running hardware.
`HWSIM_DFSIM_BACKEND=software` explicitly selects the pure-Rust software simulator (`rustsim/df/`). Hardware
execution never falls back to software when lowering, compilation or execution
fails.

## Hardware and timing contract

Every edge carries the complete packed `ChannelMessage`, including references,
stop tokens and End. At each common hardware clock, the coordinator snapshots
DAM queue heads and capacity, offers inputs and output readiness, clocks every
model once, then applies only acknowledged transfers. Input consumption is gated
by the real BSV `RecvCommit.accept`; output consumption calls `SendCommit.ack`.
A full FIFO blocks its producer. A slot freed this cycle becomes available to the
producer on the next cycle. Depth and transport delay therefore affect timing.

One DAM `FunctionContext` owns the bounded channels and commits transfers in a
deterministic order. Native worker threads advance disjoint batches of models
concurrently between the snapshot and commit phases. Instances stay on their
owning thread from construction through destruction. Every instance advances on
every clock, including clocks with no offered tokens.

The native backend relinks the existing independently compiled model objects;
there is no full-system synthesis. A private kernel executes the event queue
inline and yields only after the complete Bluesim timeslice. It creates no
per-instance threads or sockets. Temporary foreign-call buffers are thread-local,
file tables and bridge state are per-instance, and the system allocator replaces
the kernel's global freelists. Each shared library exports only the native ABI,
so identically named model symbols cannot collide. Libraries stay loaded until
all worker threads and their thread-local destructors have exited.

This prototype requires BSC build `63665af` (2026.07.1). It downloads and verifies
a pinned upstream source archive to build private kernel overrides, checks the
installed primitive headers, and preserves upstream COPYING with each artifact.
The installed BSC is untouched. VCD dumping and asynchronous kernel APIs are not
exposed by this backend. Model compilation remains separately cached.

Each AddressStream uses file slot zero in its private namespace. Production BSV
`pack` derives the file-ID mask; only that field is localized. The native file
adapter maps `0.hex` to the original input/output filename recorded in
`runtime.json`. In the default real-I/O mode, file operations, address traversal,
character-per-cycle parsing and hardware latency remain unchanged. This supports frontend IDs above the
hardware's 512-entry filename table without enlarging any local table.

Metadata nodes use the branch's production `mkUnifiedMeta`, one separately
configured core per node. Compute nodes use the actual ALU, map, accumulator,
retile and append modules. Address operators use `mkFileAddressStream`, including
its real file access latency. Bufferize uses `mkMemoryUnit` and `mkSynthBSV_PMU`;
it retains local allocation, eviction, accumulation, off-chip spilling/reloads and
hardware completion. All off-chip credits are granted every cycle; neighbor
borrowing is disabled and unexpected remote traffic is fatal.

Configuration finishes before graph traffic begins. Two append modules are
inlined into their standalone top so Bluesim can schedule one-time configuration;
configuration preempts their streaming rules. A simulation-only PMU scheduling
annotation similarly prevents prefetch during configuration. Operator algorithms
are unchanged.

Existing BSV arithmetic, including placeholder/stub results, runs as-is. Completion
and timing are the goal; output files are not a floating-point reference result.
Tensor `.npy` inputs are packed into physical tiles with padding within each
logical tile. Values are truncated to signed reduced-width integers. Explicit
positive/negative infinities in tensor inputs map to the signed maximum/minimum,
respectively; `data/input-conversion.json` records their counts. NaN inputs fail.
This permits attention masks in control/timing runs without claiming floating-point
numerical equivalence. Explicit
hardware `.hex` images can also be supplied. Metadata and selector images retain
their integer/bitmask encodings.

For control/timing runs, `run.py --tensor-io mock` (or
`HWSIM_OPERATOR_TENSOR_IO=mock` through `run_flow.py`) enables the existing BSV
`mock-tensor-reads` and `mock-tensor-writes` options. Tensor reads return zero;
tensor writes still consume the hardware stream but produce no output image.
Metadata operators receive neither option and keep real input/output images.
This removes character-per-cycle tensor file scanning, so its I/O timing differs
from real-file runs. Production address traversal, compute and metadata hardware,
PMU storage/spill, FIFO depth/latency and backpressure are unchanged. The exact
choice is recorded in `runtime.json` and `result.json`. Missing metadata inputs
remain errors. `tests/mock_io.py` checks real metadata read/write values, tensor
stream counts and bounded backpressure across native and process backends.

Supported lowering covers real file address readers/writers and selectors;
Bufferize; unary/binary maps, matmul, Accum/AccumRetile/AccumLogicalTile, retile-streamify,
row/column append; and the production metadata configurations for broadcast,
flatten/promote, partition/reassemble, eager merge, repeats, reshapes, reference
expansion, scan select/filter/counter, take-last, rotate, parallelization and
synchronization. Unsupported configurations fail explicitly. Ragged file-table IO,
dynamic physical tile sizes, multi-operation map functions and graph ports beyond
the four-port hardware ABI are currently rejected. Unconnected outputs are drained
and marked `discarded` in the trace.

## GPT-OSS and host capacity

The GPT-OSS workload and its STeP graph builders were imported from the
`codex/elasticy-chiplet` worktree, whose committed base was `78b2324a`. The six
GPT-OSS source files were uncommitted there; unrelated chiplet/PMU changes were
excluded. The imported STeP modules are recorded in the `step_tl` gitlink.

The full-dimension single-layer TP64/EP1, context-2048 graph exports to 9,404
operators (including 540 PMUs). The native backend runs these in one process with
a bounded worker pool. The former process backend could not fit under the host's
original 8,000-process limit; raising that limit still left a costly startup.
The stopped process attempt never reached graph execution. Those historical
measurements remain in `tests/gpt_oss_benchmark.json`; native trial measurements
are recorded separately in `tests/native_validation.json`.

To reproduce wall-clock measurements from an existing compiled GPT-OSS input
directory (release-build `compiler/target/release/pnr` first):

```sh
.venv/bin/python scripts/benchmark_gpt_oss_dfsim.py \
  --step-dir example/out/gpt_oss_layer/step \
  --out-dir example/out/gpt_oss_benchmark --validate
```

The output directory must be new. The script copies inputs, exports the identical
protobuf for hardware, then measures legacy software at depths 20 and 4096.
Timed software and hardware runs disable per-token tracing; `--validate` performs a separate
traced run and checks every channel's End plus sink tile counts. Compilation is
excluded from software timings. `simulation_wall_secs` excludes initialization
and graph/input preparation; `command_wall_secs` includes them. Hardware command
time includes any compilation and must not be presented as simulation time.
Measured results and limitations are recorded in `tests/gpt_oss_benchmark.json`.

## Checks

```sh
python hardware/sim/operators/tests/test_inputs.py
python hardware/sim/operators/tests/hardware_smoke.py --out /tmp/operators-smoke
python hardware/sim/operators/tests/hardware_smoke.py --out /tmp/operators-spill --pmu
python hardware/sim/operators/tests/hardware_smoke.py --out /tmp/operators-fanout --fanout
python hardware/sim/operators/tests/runtime_limits.py path/to/run/runtime.json
```

Use fresh output directories. Only the process reference backend needs local
Unix sockets. Hardware tests
check exact token counts, bounded occupancy, link latency, backpressure and End
completion at depths 20 and 1. The PMU case deliberately exceeds a four-set local
memory and checks off-chip traffic with zero neighbor stores. The fanout case checks
independent acknowledgments on fast and slow branches. The cycle-limit check
verifies failure reporting and worker/socket cleanup.

For an exact comparison against a completed process-backend run:

```sh
.venv/bin/python hardware/sim/operators/tests/native_equivalence.py path/to/process/runtime.json \
  --out /tmp/native-equivalence --threads 1 4 8
```

This checks every transfer cycle and payload, FIFO occupancy/backpressure counts,
completion cycles and hardware-written output images. `--backend native|process`,
`--threads N` and `--trace on|off` are also accepted by `run.py`.

The 2026-10-10 GPT-OSS native trial initialized all 9,404 instances in 0.757 s
with eight threads. In equal 60-second execution budgets, one thread advanced
1,341 hardware cycles and eight threads advanced 3,823 (2.85× throughput).
Neither completed the layer. These are partial-run throughput measurements, not
a completed hardware-versus-software speed ratio. The first 600 cycles had
identical transfer traces across one and eight threads. Small graphs can run
faster with one thread because synchronization dominates their work.

To stress concurrent off-chip spill using a completed four-node native PMU smoke
fixture, run `tests/native_replicas.py path/to/native/runtime.json --out /tmp/pmu-replicas`.
It duplicates the graph 16 times and compares full traces plus each PMU's spill
statistics across one and eight threads.

## Completed GPT-OSS comparison

The full-dimension, context-2048, TP64/EP1 layer now completes with depth-20
transport FIFOs in both backends. The graph retains reduction and residual
bypass streams in 132 explicit passthrough PMUs (9,536 operators total). This
avoids filling a short bypass FIFO while its reduction still needs upstream
data. Reader row strides count physical tiles rather than scalar columns.

For hardware timing, use mock tensor I/O and real metadata I/O. Real-file mode
rescans each tensor image from its beginning for every beat, one character per
hardware cycle; this simulation adapter dominates large-workload timing.

```sh
GPT_OSS_FULL=1 GPT_OSS_CONTEXT=2048 GPT_OSS_LAYER_INDEX=1 GPT_OSS_TP=64 GPT_OSS_EP=1 \
  .venv/bin/python scripts/run_flow.py gpt_oss_layer -c --out-dir example/out/gpt_oss_mock
.venv/bin/python scripts/benchmark_gpt_oss_dfsim.py \
  --step-dir example/out/gpt_oss_mock/step --out-dir example/out/gpt_oss_mock_benchmark \
  --tensor-io mock --capacities 20 --timeout-secs 14400 --validate
```

Validation checks all 18 sinks, all reader counts, hardware End events and every
PMU's final statistics. The software trace additionally checks exactly one End
on every transport, internal storage and inactive reference-loop channel.
These are control/termination measurements with the existing BSV arithmetic
stubs, not numerical inference results. Completed measurements are recorded in
`tests/gpt_oss_completed_benchmark.json`.


## Runtime profiling

Set `ELASTICY_PROFILE=1` when running the native runtime to emit optional
`profile-coordinator.json`, `profile-pool.json`, and `profile-worker-N.json`
files in its run directory. Timers cover simulation clocks only, excluding
configuration and finalization. Coordinator phases measure FIFO snapshots,
request construction, the backend call, and transfer commits. Pool phases
split the backend into frame packing, dispatch, receive waits, and reply
conversion; allocation/destruction outside those boundaries is residual time.
Worker batch durations are elapsed wall time, not CPU time. They overlap across
workers and with coordinator waits, so they must not be added to the coordinator
phases. Profiling leaves hardware clocks, tokens, and backpressure unchanged.

On macOS, `/usr/bin/sample PID 20 2 -file sample.txt` collects stack samples.
It includes sleeping threads: separate semaphore waits before interpreting
worker hot spots, and do not label non-waiting samples as exact CPU percentages.
The full GPT-OSS profile and worker-count comparison are recorded in
`tests/gpt_oss_profile.json`.


## Configuration encoding cache

The encoder compiles each distinct configuration once and remaps its packed
words to every graph node using it. The full GPT-OSS graph has 9,536 nodes but
876 distinct configuration expressions. A graph with only previously encoded
expressions needs no BSV or C++ encoder build. Reordering nodes or changing DAM
connections does not invalidate those entries.

The cache lives in `artifacts/encodings`. Its identity includes BSV sources,
compiler versions, scalar width, PMU size, encoder code and the generated BSV
helper definitions. Entries have content checksums and are written atomically;
concurrent requests for the same batch use a lock. Corrupt entries are rebuilt.
The cache stores the existing 16,384-bit BSV `pack` result, including the original
unspecified padding pattern; it does not implement configuration layouts in
Python. Each encoder emits one configuration per clock in a separate rule, keeping the
generated C++ functions small. Its C++ uses `-O0` because it prints constants once.
Operator-library and simulation compilation settings are unchanged.


For the full GPT-OSS graph, measured main-encoder wall times with six build jobs:

| Encoder | Fresh cache | Repeat |
| --- | ---: | ---: |
| Previous implementation | 191.1 s | 23.8 s |
| Deduplicated, sequential emission, packed-word cache | 38.9 s | 0.26 s |

The previous implementation was rerun after the unrelated 64-process Bluesim
workload had ended; its earlier contended measurements were 479.7 s / 48.2 s.
Each condition was measured once. A 64-entry batch took 43.1 s cold, so the
256-entry default remains. Every packed word matched the previous encoder
bit-for-bit for all 9,536 nodes. Renumbering the whole graph reused all 876
entries and preserved the expected ID-to-word mapping. These timings exclude
operator model builds, the file-ID mask helper, input preparation and simulation.
Details are in `tests/encoder_benchmark.json`.
