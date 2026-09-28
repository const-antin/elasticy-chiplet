# Reproduce hardware-passing performance selections

`selection.json` pins the current passing selections, separate from the
published correctness baselines in `../selected-models`: Mamba's
Meta-separated 12,975-cycle program and DFlash's Q4/shared-K4/V4/two-output-
weight-reader 254,620-cycle program. The DFlash [hardware outcome](dflash/ow2-hardware-outcome.json)
records exit status, completion markers, post-run binary hashes, and both
compute and source-memory roof fractions. Q4 and Q4/KV4 passing alternatives
remain in [the candidate manifest](dflash/candidates.json).

Use the dependencies and original-hardware setup described in
`../selected-models/README.md`, then run from the repository root:

```sh
python3 investigations/new-models/performance/reproduce.py mamba --stage check
python3 investigations/new-models/performance/reproduce.py mamba --stage all \
  --out artifacts/performance-reproduction \
  --hardware-root /path/to/hardware-fc2d79c6/elasticy
python3 investigations/new-models/performance/reproduce.py dflash --stage check
python3 investigations/new-models/performance/reproduce.py dflash --stage all \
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

DFlash generation adds `--q-head-groups 4 --kv-head-groups 4
--attention-weight-groups 2` to the documented base model flags. Placement
uses the original 4×4 scalar-1, 16×16-tile design, seed2/20k packing and
seed42/10k placement proposals, with no opt-in placement flags. The runner
uses the pinned graph, config, and instruction snapshots in
`dflash/snapshots/ow2`. The recorded hardware run reused the original cached
node/source identity with two shared read credits and one write credit per
cycle, mocked tensor payloads, and real metadata/control. Native and strict simulations
separately verify numerical and stream semantics.

Verification so far: performance and both baseline pin checks pass, including
all decompressed instruction bytes. The new wrapper also regenerated the exact
pinned Mamba graph (all native numerical checks passed), and its strict
real-reader simulation completed in 5,050 cycles. Evidence is in
`/tmp/performance-wrapper-check/mamba/{generate.log,strict.log}`.
The underlying selected native, strict, encoder and hardware stages have
recorded successful runs for both models. The complete wrapper pipeline has
not been rerun from a cold hardware checkout; no claim of such a run is made.
No tensors or hardware build caches are included.
