# Reproduce hardware-passing performance selections

`selection.json` pins the current passing selection. It is separate from the
published correctness baselines in `../selected-models`. At present it selects
Mamba's Meta-separated12975-cycle program; DFlash experiments are not selected
until their hardware run passes.

Use the dependencies and original-hardware setup described in
`../selected-models/README.md`, then run from the repository root:

```sh
python3 investigations/new-models/performance/reproduce.py mamba --stage check
python3 investigations/new-models/performance/reproduce.py mamba --stage all \
  --out artifacts/performance-reproduction \
  --hardware-root /path/to/hardware-fc2d79c6/elasticy
```

The same individual stages (`generate`, `strict`, `place`, `encode`, `hardware`)
are available. Complete prebuilt original-source caches can be supplied through
`--cached-runtime`, with the same provenance requirements as the baseline
runner. The hardware wall-time watchdog defaults to three hours; the historical
DFlash run alone took71 minutes, so a one-hour default was insufficient.

The driver checks graph, config, instruction and exact-volume snapshot hashes.
It expands compressed config/instruction snapshots into a temporary directory,
then uses the same generation, encoding and hardware checks as the baseline
runner. The encoder's output must match the selected instruction hash.
`--use-placed-config` explicitly selects a fresh search result instead; its
instructions are not required to match the historical selection.

Mamba placement uses the pinned exact trace volumes plus
`HWSIM_SEPARATE_META_CONTEXT=5`, the unchanged graph, seed2/200k packing and10k
placement proposals. Ambient carry/trace/Meta experimental flags are cleared so
that they cannot silently change this selection. The selected config remains
fixed even if a future search chooses another valid placement.

Verification so far: performance and both baseline pin checks pass, including
all decompressed instruction bytes. The new wrapper also regenerated the exact
pinned Mamba graph (all native numerical checks passed), and its strict
real-reader simulation completed in 5,050 cycles. Evidence is in
`/tmp/performance-wrapper-check/mamba/{generate.log,strict.log}`.
The underlying selected native, strict,
encoder and hardware stages have recorded successful runs. The complete new
wrapper pipeline has not been rerun from a cold hardware checkout; no claim of
such a run is made. No tensors or hardware build caches are included.
