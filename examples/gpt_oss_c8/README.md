# Reproduce the GPT-OSS C=8 chiplet experiment

This directory preserves the exact placed full layer used for the measured
40,202-cycle regular-PMU Bluesim run. It uses BS=1, context=2048, global
attention, HP8/SP8, eight local FlashDecode chunks, feedback PMUs, TP64/EP1,
runtime expert-index triggers, balanced output reduction, IO-PMU prefetch,
8x8 chiplets with grid_n=4, and hybrid transport. Keep 20 connections per
physical link. `expected.json` records the original hardware source identity.

The fixture is a compressed generated program, not model weights or a binary
simulator. `files.sha256.json` verifies every extracted file. It contains the
exact instruction image, BSV configurations, placement, routing, protobuf,
manifest and real scalar metadata. Large weight tensors and raw logs are
excluded. Replay uses synthetic tensor reads and discarded tensor writes.
Expert indices are real metadata, but weight addressing is trigger-only.
This proves control/transport completion, not numerical BF16 correctness.

## Environment

Use Python 3.11 with the repository's Python dependencies, numpy, torch,
protobuf, pytest and matplotlib; Rust/Cargo, protoc, a C++ compiler and Bluespec
BSC must be installed. See the repository bootstrap and `elasticy/sim/dam/README.md`
for the hardware toolchain. Set `BSC` to the compiler and, if needed, `CXX`.
The compiler patches in `scripts/compiler-patches` address large-program build
performance; they are not changes to hardware semantics. Compilation from a
cold cache can be expensive. The measured simulation itself took about 68
minutes wall time on the original machine; replay allows four hours by default.

Initialize nested dependencies with `git submodule update --init --recursive`.
Rebuild the Python Rust extension after changing the IR; do not reuse an older
installed `step_perf`. In an activated Python environment:

```sh
python -m pip install maturin
make step-tl-proto
python -m maturin develop --release --manifest-path step_tl/step-perf/Cargo.toml
cargo build --release --manifest-path hwsim/Cargo.toml --bin pnr
```

Use `--pnr /path/to/pnr` if Cargo's target directory is overridden. Set `PROTOC`
and `PYO3_PYTHON` if necessary. The driver sets the local STeP import paths.

## Exact program replay

From the repository root, using a fresh output directory:

```sh
python scripts/reproduce_gpt_oss_c8.py prepare
python scripts/reproduce_gpt_oss_c8.py hardware
```

`prepare` extracts and verifies the fixture. `hardware` builds/reuses the
regular-PMU hardware model, executes it, and requires the full spatial-attention
and output-completion audits. It prints the run directory. Expected: 9,083
instructions, start cycle 9,092, global done cycle 49,294, 40,202 execution cycles,
18 writers, 252 output tiles. Timing changes must be investigated rather than
hidden by updating these numbers.

To regenerate the plots and token-tail analysis, substitute the printed run:

```sh
python scripts/reproduce_gpt_oss_c8.py analyze --run example/out/gpt_oss_c8_replay/hwsim/dam/run-XXXX
```

Plots measure unit-input arrivals and allocated off-chip credits, not arithmetic
occupancy or consumed HBM bytes. The plotting recipe is specialized to this
recorded fixture; the reference labels are not a general profiling dashboard.

## Rebuild from STeP source

```sh
python scripts/reproduce_gpt_oss_c8.py regenerate --out example/out/gpt_oss_c8_fresh
python scripts/reproduce_gpt_oss_c8.py encode --out example/out/gpt_oss_c8_fresh
python scripts/reproduce_gpt_oss_c8.py hardware --out example/out/gpt_oss_c8_fresh
```

This sets all fixture and placement knobs explicitly, including seed 42,
40000 packing iterations, 5000 placement iterations, boundary-PMU slot reuse,
and native attention headroom of two PMUs and one MMU per owner. Source generation
serializes the full expert-weight tensors (roughly 13 GB); allow substantial
free space. Fresh placement is not promised bit-for-bit identical across
platforms/toolchains. Use the frozen program for reproducing the reported timing.

## Dfsim and numerical checks

Use a separate prepared output directory to avoid changing hardware assets:

```sh
python scripts/reproduce_gpt_oss_c8.py prepare --out example/out/gpt_oss_c8_df
python scripts/reproduce_gpt_oss_c8.py dfsim --out example/out/gpt_oss_c8_df
python -m pytest tests/test_gpt_oss_flashdecode.py tests/test_gpt_oss_layer.py
```

Reference dfsim: 10,822 cycles, approximately five minutes. This is prepack
simulation with default 4096-deep channels; it does not model postpack IO-prefetch,
physical PMU sharing or the placed network. The strict dfsim channel checker
currently reports a known trace-export mismatch: 448 inactive passthrough token
loops lack traced GeneratorContext End events, while 448 internal storage
channels are traced but absent from the graph export. All 18 output streams had
correct tile counts and Ends; this is not an unconditional strict audit pass.
Numerical tests are separate serialized STeP-versus-eager checks.

## Local-only commits

The main commit pins newly committed nested submodules. Nothing is pushed.
For transfer to another machine before publishing, use the accompanying local
Git bundles created for each repository (or transfer all Git object databases).
A normal remote clone cannot fetch unpublished submodule commits.

## Row-first neighbor collectives

The full-scope variant uses `--reduction-topology linear --neighbor-collectives`.
Attention reduces only within each head partition. Output projections and expert
TP sums use streaming row-then-column chains. Layout adapters, normalization,
stores and residual paths receive explicit ownership; compiler transit anchors
forward other streams over neighboring chiplets without copying them off chip.

```sh
python scripts/reproduce_gpt_oss_c8.py regenerate \
  --out example/out/gpt_oss_neighbor_collectives_v2_128k_c8_full \
  --context 131072 --bounded-streaming --pack-iters 160000 \
  --reduction-topology linear --neighbor-collectives \
  --owner-reservations '{"1":{"PMU":3,"IO":2,"MMU":2}}'
```

For ISL 2048, use `--context 2048`, output
`example/out/gpt_oss_neighbor_collectives_2k_c8_full`, and
`--owner-reservations '{"1":{"PMU":3,"IO":2,"MMU":4}}'`.
The extra two reserved MMU sites account for buffers retained across phases;
they do not change hardware capacity. This placement also passes the complete
adjacent-link audit. Run hardware measurements sequentially; do not suspend a
live DAM process, whose worker sockets have wall-clock read timeouts.

Generation must pass `native-link-audit.json` before this variant is ready for
encoding. The audit covers every native target, not only declared collectives.
It reports same-chiplet, adjacent-chiplet and longer connections by the source
configuration's phase, with cross-phase handoffs counted separately. Counts are
configured directed targets, not simultaneous reservations or physical wires.
The 20-connections-per-physical-link bound is unchanged.

Use the same flags and output directory for the `encode` and `hardware` stages.
Numerical STeP tests and the regular-PMU control/address/timing run are separate
checks. No performance result is implied by successful source generation or
placement; use the completed hardware audit for measured cycles and KV traffic.

## One read tile per cycle per chiplet

Set `DAM_LOCAL_MEMORY_READ_TILES=1` for the `hardware` stage to compile a
regular-PMU node with read-credit refill and bucket capacity both equal to one.
The default remains two. This is a local memory admission limit, separate from
chiplet-link bandwidth: 64 chiplets provide a 64-tile/cycle aggregate read ceiling.
The arbiter cannot bank more than one cycle of credit, but each IO endpoint
retains prepaid credits (low watermark four plus in-flight grants). Accepted
requests can therefore burst above the refill rate; report this separately from
sustained attainment. Write credits and the 20-connections-per-physical-link
bound are unchanged.
The setting participates in the model cache key and is recorded in `model.json`.

The 2K capped measurement uses
`example/out/gpt_oss_neighbor_collectives_2k_c8_read1`, cloned from the completed
2K placement and encoded instructions. Its reproduction config records the cap;
its output audit and bandwidth plot are independent of the default-rate run.

## Saved 128K one-credit delay analysis

See [saved_read1_delay_analysis/README.md](saved_read1_delay_analysis/README.md)
for measured results, raw-trace replay, source provenance and hardware rerun
commands. The local trace archive preserves inputs with SHA-256 checksums.

## Neighbor decode bandwidth sweep

The sweep has 13 unique measurements: grids 2×2, 4×4, and 8×8 at
1, 0.5, 0.25, and **0.128** tiles/cycle per NSEW direction, with DAM FIFO
visibility latency 1; plus 8×8 at bandwidth 1 and FIFO latency 2.
The 0.128 point uses 16 credits per 125 cycles, not 1/8.

All points use BS=1, context=131072, the complete GPT-OSS layer, regular PMUs,
C=8 with feedback, bounded KV streaming, neighbor-only communication, expert
EP=1 and TP equal to chiplet count. Each chiplet retains grid_n=4 and one local
memory read credit per cycle. Local connection tables remain at 20 entries per
physical link. The selected hybrid router has five data VCs per direction,
two tile slots per VC (ten directional slots), and control depth two.

The smaller-grid schedule streams multiple owned heads through shared Q/K/V
and output-projection engines. Current source candidates use HP4/SP1 on 2×2
and HP8/SP2 on 4×4; the frozen 8×8 workload uses HP8/SP8. These are the same
full-layer mathematical workload, but different schedules. Consult each point's
workload and reproduction manifests for its actual schedule and encoded SHA.
Placement success and hardware completion remain separate gates.

Use `scripts/reproduce_gpt_oss_c8.py` to compile, place, and encode one workload
per grid before launching its four bandwidth points. For example, the current
2×2 placement candidate is reproduced by:

```sh
python scripts/reproduce_gpt_oss_c8.py regenerate \
  --out example/out/new_neighbor_g2 --context 131072 \
  --grid 2 --grid-n 4 --head-parallel 4 --batch-local-projections \
  --bounded-streaming --neighbor-collectives --reduction-topology linear \
  --pack-iters 160000 --pnr /path/to/pnr \
  --owner-reservations '{"1":{"PMU":3,"IO":2,"MMU":2}}' \
  --phase-owner-reservations '{"2":{"1":{"IO":2}},"3":{"1":{"IO":1}}}'
```

Phase-owner reservations add two IO sites during context 2 (local attention)
and one during context 3 (normalization), on top of the two globally reserved
sites. Physical capacities and link bounds are unchanged. The 2×2 placement
and route audit pass with these settings; hardware completion is still pending.
Use matching options for `encode`, then launch a point from that encoded output:

```sh
python scripts/run_neighbor_decode_sweep.py \
  --point g2_bw1-1_lat1 --source example/out/new_neighbor_g2
python scripts/collect_neighbor_decode_sweep.py \
  --root example/out/neighbor_sweep_128k \
  --output example/out/neighbor_sweep_128k/summary --require-complete
```

The runner creates an isolated directory and refuses to overwrite an existing
point. Check its actual process and report before retrying. Remote results can
be collected through an additional `--root`; duplicate completed point IDs are
rejected. The collector requires all 13 audited hardware results before success;
missing measurements remain missing in plots and CSV.

Bandwidth uses the existing per-direction credit allocator. Granted endpoint
credits persist until consumed, so short bursts may exceed the nominal rate;
the configured rates are sustained budgets. DAM boundary FIFO visibility applies
to both data and control lanes. Its data/control transport depth stays at one; raising
visibility latency to two cycles therefore also lowers those FIFOs' possible
throughput. Feedback pulses cannot be backpressured, so their return pipeline
holds one slot per latency cycle; otherwise consecutive pulses overflow it. This comparison is not a pure latency change at constant throughput.
These DAM transport FIFOs are distinct from the hybrid router buffers.
Earlier notes called the hardware links depth 20; that conflated connection
bookkeeping with payload buffering. The compiled descriptors report data depth
two per VC and control depth two. The 20-entry local connection bound is unchanged.

The hardware runs use synthetic payloads and validate control, addresses,
completion, and timing. Real-data numerical tests are separate. Each hardware
point must retain the KV address audit and zero attention-temporary spill/reload
checks. Do not infer numerical accuracy from successful BSV completion.

The result root may contain `external-assignments.json`, mapping a point ID to
its assigned host/result path. A queued invocation skips an externally assigned
point without creating a result or claiming completion. The collector still
requires the actual completed report and audits from that host. The current
Lagos queue assigns `g8_bw1-1_lat2` to the local Mac to use its cached model.

### Frozen sweep workloads

`saved_neighbor_sweep/neighbor-sweep-repro.tar.gz` preserves all three audited
placements, encoded instructions, reader hex files, manifests, source commits,
tracked patches, and relevant untracked source. All 359 archived files were
verified against the accompanying SHA-256 manifest when created. This is a
hardware-workload replay archive; it does not include numerical tensor values,
raw simulation logs, or a standalone BSV toolchain.

To replay one frozen point from an existing configured chiplet checkout:

```sh
mkdir -p /tmp/neighbor-sweep-replay
tar -xzf examples/gpt_oss_c8/saved_neighbor_sweep/neighbor-sweep-repro.tar.gz \
  -C /tmp/neighbor-sweep-replay
python scripts/run_neighbor_decode_sweep.py --point g2_bw1-1_lat1 \
  --source /tmp/neighbor-sweep-replay/workloads/g2 \
  --results example/out/neighbor_sweep_replay
```

Use a fresh result root; existing point directories are deliberately protected.
The archive's source patches are relative to the recorded main/STeP commits;
`source/untracked/` supplies the new library and orchestration files that patches
cannot capture. Fresh source compilation can choose a different placement; the
frozen instructions preserve the measured placement for comparisons.

Refresh this workload archive only deliberately, after all three placements and
encoders pass:

```sh
python scripts/freeze_neighbor_decode_sweep.py \
  --source example/out/gpt_oss_neighbor_collectives_128k_c8_read1 \
  --source example/out/neighbor_sweep_128k_g4_streamed \
  --source example/out/neighbor_sweep_128k_g2_streamed \
  --destination examples/gpt_oss_c8/saved_neighbor_sweep
```

### Explicit prebuilt regular-PMU models

`DAM_PREBUILT_MODELS=/absolute/path/models.json` selects separately built model
artifacts for a design. The manifest has `design_fingerprint` and `models`,
where `models` maps every node class to its model directory (relative to the
manifest, or absolute). The backend checks full class coverage, compiled geometry,
protocol, transport, regular-PMU selection, local memory read rate, and all binary
hashes before running; post-run artifact checks remain enabled. It refuses cache
models and force-rebuild requests in this mode. Model compiler provenance remains
in each `model.json`; this selection does not create a stock-compiler cache entry.

This is intended for the isolated matching-release patched compiler link
experiment. A completed link must pass the compiled ABI check before selection.
A running compiler or a directory containing partial binaries is not a model.
Backend regression suite: 75 tests passed, including invalid prebuilt-model cases.

The sweep CSV/JSON also reports useful and padding KV bytes separately, KV read-window cycles, and recorded boundary transfers. `kv_only_read_window_utilization` is accepted KV tiles divided by the read window and the grid-specific memory budget (one tile/cycle/chiplet). It excludes other tensors and is not full-layer aggregate MBU. The collector independently rejects duplicate physical KV reads and any attention-temporary spill/reload, even if a stale audit pass flag says otherwise.

### Active-port limitation at the 0.128 setting

The current BSV-matched allocator grants at most one held credit per requesting
port at each refill; unallocated credits from that refill are discarded. Thus
16/125 is a **nominal aggregate ceiling**, not a smoothly available 0.128 rate
for every traffic pattern. With 1, 2, 4, 8, or at least 16 continuously active
ports, observed aggregate rates are respectively 0.008, 0.016, 0.032, 0.064,
and 0.128 tiles/cycle. The other three sweep settings attain their nominal
rates with one saturated port. This limitation is part of the measured existing
interconnect; no running allocator was changed. Do not interpret the 0.128
point as an ideal fractional-rate link or attribute its latency solely to
the nominal bandwidth ratio.

Reproduce the 24 production-allocator checks with:

```sh
python scripts/check_neighbor_bandwidth.py --output /tmp/bandwidth-port-saturation.json
```

This fixture uses the actual Rust allocator source, compiles it with rustc,
and observes transfers. It is separate from full-layer BSV completion tests.


### Corrected fully pipelined latency sweep

The original latency 2/4/8/16 comparison is superseded: a depth-one DAM
forward channel and fixed hop-credit windows reduced sustainable throughput.
The original results are retained, with validity recorded in
`saved_demand_neighbor_sweep/latency-sweep-validity.json`.

The replacement sweep uses one hardware build provisioned for latency 16,
and sweeps runtime forward and return delays 1, 2, 4, 8, 16. Every hybrid
transport plane has L host slots at delay L. The boundary has 34 outstanding
data credits per VC, 34 control credits per class, five 34-entry data FIFOs,
and three 32-entry control FIFOs. The existing two-entry receiving router
banks are unchanged. The data FIFO capacity includes a conservative spare
bank allowance to avoid a full-FIFO enqueue/dequeue scheduling dependency;
the total outstanding data credit count remains 34 per VC, including data
in the forward pipeline, receiver FIFO, and router bank until credit return.
These are boundary payload slots, not connection records. The bound remains
20 connections per physical link and local memory remains 1 tile/cycle/chiplet.

Before launching full-layer runs, `tests/run_dam_registered_edge.py` must
pass at every latency, both normally and with `--stall-data`, using three
real Bluesim workers (`--chiplets 3`). Each run checks 256 ordered data tiles,
128 ordered messages on each of three control classes, one-flit-per-cycle
steady-state throughput, and drained completion through actual delayed
hop-credit returns. These tests are separate from full-layer completion
and from numerical attention correctness.
