# Reproduce the selected single-layer models

The two subdirectories contain the exact selected frontend graph and generated
hardware configuration. Their SHA-256 values are checked by the runner. These
small snapshots keep the successful instruction programs reproducible if a
later placement search selects a different valid layout.

From this checkout, initialize submodules and install the Python dependencies
used by `mamba_layer.py` and `validate.py`. Build the local Python 3.11 native
simulator and release compiler with:

```sh
git submodule update --init --recursive
python3.11 -m pip install torch numpy protobuf networkx
bash investigations/mamba-dit-semantics/build_simulator.sh
HWSIM_STEP_PERF_IR="$PWD/step_tl/step_perf_ir" cargo build --release --offline --manifest-path hwsim/Cargo.toml --bin pnr
```

Use an online Cargo build if its offline dependency cache is unavailable.
Provide `bsc` in `PATH` (or set `BSC`) for the standalone instruction encoder.
For example:

```sh
python3 investigations/new-models/reproduce_selected_models.py mamba --stage check
python3 investigations/new-models/reproduce_selected_models.py dflash --stage check
python3 investigations/new-models/reproduce_selected_models.py mamba --stage all --out artifacts/selected-model-reproduction
python3 investigations/new-models/reproduce_selected_models.py dflash --stage all --out artifacts/selected-model-reproduction
```

Stages `generate`, `strict`, `place`, `encode`, and `hardware` can also be run
separately in that order. `generate` runs all native numerical checkpoints and
checks the graph hash; `strict` uses real reader sidecars, including real
metadata. `place` runs full capacity and placement checks on the 4×4
neighbor-enabled design. Mamba pins seed 2, 200,000 packing proposals,
`HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`, and
`HWSIM_BOUNDARY_MMU_CONTEXT=5`. DFlash pins seed 2 and 20,000 proposals.
Both use 10,000 placer iterations and scalar width 1. The `encode` stage uses
the selected snapshot by default; `--use-placed-config` selects the newly
searched configuration, which may differ without being incorrect. It regenerates
reader hex from the native `.npy` files and the compiler's reader plan, and
rejects missing readers. Neither `.npy` arrays nor compiled node caches are
stored here.

The default `hardware` stage builds or reuses node classes from **current
checkout sources** through `backend.run_config`; it sets tensor reads/writes
to mocked timing mode while preserving real metadata and control readers.
It uses one shared read pool of two tiles/cycle and write pool of one tile/cycle,
plus the same scalar/tile/topology settings. If already built node classes
are available, `--cached-runtime /path/to/runtime-config.json` accepts a
complete runtime configuration with explicit `nodes` and `links`; the caller
must verify that cache's source provenance. The runner hashes each referenced
node executable, its companion Bluesim shared library when present, and the
runtime driver before and after execution. It saves `cache-provenance.json`
and checks global completion. Use a new
`--out` directory for a second hardware run to avoid stale reports.

The hardware stage uses the standard hybrid VC mesh (`--transport-mode hybrid`,
the default); `--transport-mode legacy` selects the original end-to-end-credit
VC interconnect. Both carry cross-node PMU spill lanes.

The reported **14,061 Mamba** and **390,310 DFlash** execution cycles came
from original cached node classes on the hybrid VC mesh whose source snapshot
was `fc2d79c6`.
They are control/timing runs with mocked tensor payloads. Native runs separately
verified numerical outputs. Current optimized hardware sources are included in
this branch, but a fresh current-source full-model timing run has **not** been
measured; running `--stage hardware` without `--cached-runtime` measures it.
To rebuild the historical hardware source without relying on old cached binaries,
make a separate checkout of commit `fc2d79c6`, initialize its submodules and
DAM fork, then pass its `elasticy` directory:

```sh
git clone https://github.com/const-antin/elasticy-integrated.git /path/to/hardware-fc2d79c6
git -C /path/to/hardware-fc2d79c6 checkout fc2d79c6
git -C /path/to/hardware-fc2d79c6 submodule update --init --recursive
python3 /path/to/hardware-fc2d79c6/elasticy/sim/dam/setup_dam.py
python3 investigations/new-models/reproduce_selected_models.py mamba --stage hardware \
  --out artifacts/selected-model-reproduction --hardware-root /path/to/hardware-fc2d79c6/elasticy
```

Run `generate`, `strict`, and `encode` in the same `--out` first, and use a
fresh `--out` for DFlash. The historical source clean build has not been
rerun. The roofline assumptions and fractions are in
`../reports/final-hardware-roofline.md`.

This wrapper itself has passed `--stage check`, native generation and exact
graph-hash checks, and strict DFSIM for both models using the original
compatible `step_tl` source snapshot (Mamba 5,050; DFlash 159,870 cycles).
The Mamba standalone encoder generated 318 instruction lines with SHA-256
`15a069e89abb3a577f1ecceb5efb87792c8679654926215288256a5694b4c1e7`,
exactly matching the completed hardware replay.
The historical DFlash strict run used random tensor reader values and reported
161,152 cycles; the wrapper uses the real native `.npy` reader values. Metadata
readers use real values in both modes. This DFSIM timing variation does not
change the graph hash or the separate native numerical pass.
A clean-cache full pipeline has not been rerun solely for this wrapper. Stage
logs, generated arrays, and hardware reports are written beneath `--out`.
