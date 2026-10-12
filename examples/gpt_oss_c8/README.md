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
