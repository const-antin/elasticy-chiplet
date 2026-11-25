# Reproduce the Llama 3-8B chiplet scaling experiment

The six measurements cover one decoder layer at batch size 1 and 8,192 context positions. Each logical chiplet admits one off-chip read tile per cycle across all its readers. Arbitration favors earlier program phases during contention. Each reader feeds a FIFO prefetch PMU with capacity for 1,024 tiles. The detached operator simulator uses synthetic tensor payloads. A logical FIFO hop takes one cycle, equivalent to 1 ns at an assumed 1 GHz. Physical NoC routing and HBM timing are outside this experiment.

End-to-end cycles include one configuration cycle and zero warm-up cycles. Speedup uses the 16-chiplet end-to-end baseline. Read bandwidth utilization (MBU) is the number of BF16-equivalent bytes admitted divided by chiplets × 512 bytes × end-to-end cycles. The phase timelines show admissions during execution in 256-cycle windows, including the shorter final window. Each phase is the requesting reader's phase. Host wall time is reported separately.

## Regenerate the figures

Run from this directory on Linux or macOS. The reference plotting environment used Python 3.12.

```sh
python3.12 -m venv /tmp/llama-scaling-venv
. /tmp/llama-scaling-venv/bin/activate
python -m pip install -r requirements.txt
python reproduce.py plot --out /tmp/llama-scaling-figures
```

This reads the six audited measurements in `reference/`. It produces the speedup and MBU figure in SVG, PDF and PNG, a CSV and JSON table, and six phase-colored bandwidth timelines as SVG files and a ZIP. The 16-chiplet baseline is 58,240 cycles and 99.02% MBU. The 512-chiplet point is 4,475 cycles, 13.01× speedup and 40.27% MBU.

## Replay the simulations

Install Clang with C++17 support, Rust/Cargo 1.88 or newer and the BSC 2026.07.1 distribution (build `63665af`) for the host, including its Bluesim headers and static libraries. Put its `bsc` and `bluetcl` on PATH. The first build needs the Cargo dependencies from the lockfile and the pinned upstream Bluesim source archive. An existing download can be supplied through `BSC_SOURCE_ARCHIVE`; the native builder checks its SHA-256.

```sh
build=/tmp/llama-scaling-build
runs=/tmp/llama-scaling-runs
python reproduce.py build --out "$build"
python reproduce.py run --runtime "$build/elasticy/sim/operators/runtime/target/release/elasticy-operators" \
  --models "$build/models.json" --out "$runs"
python reproduce.py plot --runs "$runs" --out /tmp/llama-scaling-replayed-figures
```

The build starts in a fresh directory and compiles the archived generated C++ operator models and Rust simulator once. Replay starts from the frozen post-compiler graph and config words for each case. The compressed inputs include phase assignments, reader plans and source graph hashes. No graph generation or placement step is needed. The script checks the packaged inputs against `sha256.json`.

The default run executes 16, 32, 64, 128, 256 and 512 chiplets sequentially on the invoking host. Each case writes raw operator logs and its audited timeline under its chiplet count. To split work across machines, use e.g. `--chiplets 16 32 64 128 256` and `--chiplets 512 --workers 64` on the respective hosts, then collect the numbered analysis directories under one `--runs` path. The reference used eight host workers for 16 through 256 chiplets and 64 workers for 512 chiplets. The large cases need a high open-file limit, substantial RAM and room for one log per operator. To reuse a completed build, pass its runtime and its model map from the same host. A model map is a JSON object from operator kind to native shared-library path.

To recheck existing raw logs, run e.g.
```sh
python reproduce.py audit --chiplets 16 --run-dir "$runs/16/run" --out "$runs/16"
```

The audit checks completion and writer End tokens, weight and KV address coverage, read grants and admissions, prefetch draining, PMU spill/reload and every recorded cycle against the archived phase, chiplet, read-slot, metadata and write arrays. A subsequent plot from replayed results checks the six measured rows against the reference, with host wall time taken from the new run.
