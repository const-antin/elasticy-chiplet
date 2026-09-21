# Reproduce the five-VC FlashDecode run

The saved program is
[`PackedConfigs.bsv`](investigations/fixed-credit-buffers/saved/hybrid-five-vc-c16-seq128-09375/PackedConfigs.bsv).
It achieved **0.9378 and 0.9372 tiles/cycle** for the two KV readers
(mean **0.9375**) over hardware cycles **10000–15000**.

Run commands from the repository root on `feature/fast_flash_decode`.
The simulator needs local Unix-socket access. The measured setup uses macOS,
Bluespec/Bluesim, a C++ compiler, Python 3.12+, Rust 1.88+, Cargo, make, and patch.
Put `bsc` and `bluetcl` on `PATH` before starting.

## 1. Prepare dependencies

```sh
git submodule update --init --recursive elasticy/bsc-contrib
python3 elasticy/sim/dam/setup_dam.py

export BSC="$(command -v bsc)"
export CXX="$(command -v clang++)"
export LC_ALL=C

# The rebuild script uses Cargo offline; populate its cache first if needed.
cargo fetch --locked --manifest-path elasticy/sim/dam/runtime/Cargo.toml

snapshot="$PWD/investigations/fixed-credit-buffers/saved/hybrid-five-vc-c16-seq128-09375"
experiment="$PWD/example/out/fast-flashdecode-reproduction"
```

Use a **fresh** `experiment` directory. The scripts refuse to overwrite an
existing experiment. Required dependency revisions are bsc-contrib
`3df92cf133863c68550189fad1a782517a26c9f1` and DAM
`73e2b10793e45921829f959a700e73cc8118b03e`; the rebuild checks both.

## 2. Build, encode the BSV, and run

```sh
python3 "$snapshot/rebuild.py" --out "$experiment" --run
```

This command:

1. Extracts pinned hardware source `3533ff1a` into the experiment directory.
2. Applies the saved **five-VC hardware patch** and passive reader logging patch.
3. Builds the Bluesim node and Rust DAM fabric runtime.
4. Encodes `PackedConfigs.bsv` using `mkPackedConfigsSmoke` and verifies that
   the generated `instructions.hex` exactly matches the saved instructions.
5. Runs the simulator with the saved inputs and checks the exact reader counts.

The configuration is GRID_N=2, a 2×2 chiplet grid, scalar simulation width 4,
16 contexts, and 32 sequences of length 128. The hybrid model has four private
VCs plus one fallback VC, depth two per VC, and 14 fallback credits.
Internal group FIFOs remain `mkPipelineFIFOF`.

**The repository's default hardware is not silently changed to five VCs.**
Use the isolated model built by this command; an existing four-VC model is not
an equivalent reproduction.

If preparation or compilation is interrupted, resume in the same directory:

```sh
python3 "$snapshot/rebuild.py" --out "$experiment" --resume --run
```

If simulation already created `"$experiment/run"`, use the fresh-run command
below instead of attempting to overwrite it.

## 3. Run again without rebuilding

After a successful build:

```sh
python3 "$snapshot/reproduce.py" \
  --out "$experiment/run-2" \
  --model "$experiment/model" \
  --runtime "$experiment/runtime/release/elasticy-dam" \
  --allow-rebuilt-model
```

`--allow-rebuilt-model` permits the rebuilt binary's hash to differ from the
original recorded binary. Saved input hashes and exact performance counts are
still checked.

On the original research machine, the retained binaries also support this
shortcut without rebuilding:

```sh
python3 "$snapshot/reproduce.py" --out /tmp/fast-flashdecode-replay
```

That shortcut depends on uncommitted local binaries under
`example/out/issue52-study`; use step 2 on a new checkout.

## What the simulator executes

The BSV file is a **configuration encoder**, not the simulator's hardware top.
Encoding emits `instructions.hex`; the fabric runtime loads those instructions
into the separately compiled hybrid node model. The encoding command used by
the rebuild script is equivalent to:

```sh
make -C "$experiment/source/elasticy" lightning \
  TOPFILE="$snapshot/PackedConfigs.bsv" \
  TOPMODULE=mkPackedConfigsSmoke \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=2 -D CHIPLET_GRID_Y=2 -D CHIPLET_GRID_N=2 -D SIM_SCALAR_BITS=4' \
  NPROC=2
```

The reproduction wrapper prepares `run/runtime.json` and the input directory,
then invokes:

```sh
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
  "$experiment/runtime/release/elasticy-dam" fabric \
  "$experiment/run/runtime.json"
```

Use the wrapper for normal runs: it also verifies provenance and results.

## Expected output and measurement scope

Inspect:

- `run/reader-busy-window.json`: 4689 outputs for reader 104 and 4686 for
  reader 120 in the 5000-cycle measurement window.
- `run/simulation.log`: simulator termination message.
- `run/sim/chip_*.log`: per-chiplet reader traces.
- `model/model.json`: model descriptor; expect `data_vcs: 5`, `data_depth: 2`,
  `skid_slots: 5`, `data_bits: 1365`, and `control_bits: 473`.

The saved reproduction deliberately stops at **18000 cycles**. The message
`fabric did not complete within 18000 cycles` is expected for this bounded
benchmark; the wrapper then checks the window and prints its PASS verdict.
It is **not** a full-job completion result. Tensor payloads are mocked, so this
reproduces cycle/control behavior rather than numerical attention correctness.

For a full-length run, prepare a separate run directory and runtime JSON using
the same instructions, data and model, but a larger `max_cycles` watchdog.
Invoke the runtime directly; the bounded reproduction wrapper intentionally
expects the 18000-cycle stop. Require successful fabric completion and drain,
plus 65536 issues/responses/outputs and one End per KV reader, before calling
that run complete.

For exact PMU insertions, placement, context changes, and historical evidence,
see [COMPILE_FLOW.md](investigations/fixed-credit-buffers/saved/hybrid-five-vc-c16-seq128-09375/COMPILE_FLOW.md)
and [JOURNEY.md](investigations/fixed-credit-buffers/saved/hybrid-five-vc-c16-seq128-09375/JOURNEY.md).
