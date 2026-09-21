# Saved hybrid flashdecode baseline: C16, sequence length128, .859

Exact saved busy-window configuration, measured September20,2026.

| Configuration | Reader104 | Reader120 | Mean |
|---|---:|---:|---:|
|16contexts, all32sequence lengths128|.8592|.8582|.8587|
|8contexts, identical length128 workload|.6404|.6410|.6407|

Window: hardware cycles10000–15000; mean improvement34.03%. Matched tile-ordinal
comparisons also show the gain; see `hybrid-long-sequence-results.json`.

## Frozen contents

- `PackedConfigs.bsv`: exact BSV program, inherited feedback-near placement.
- `instructions.hex` and `data/`: exact encoded instructions and all input files
  required by the mocked-tensor run; data91has32lengths128 and data99has32trip
  counts8. All three Select context settings and associated counters/repeats
  are16-context settings. No32-context variant is used.
- `reader-busy-window.json`: exact reader issue/response/output counts.
- `provenance.json`, `model.json`, `SHA256.json`: configuration and hashes.
- `hybrid-long-sequence-results.json`: matched8/16-context comparison and traces.
- `hybrid-context-test-results.json`: why the short-sequence case was rejected.

Hardware source commit:3533ff1a1eab2b21e49180925a01f0fee3626f99. Hybrid backend,
GRID_N2,2×2chiplets, scalar simulation width4. Internal one-entry PipelineFIFOFs
remain unchanged. Hybrid E2E fallback window is14, destination capacity24,
4VCs/8directional slots, registered boundary skid capacity4. No hardware or
credit changes are part of this saved program.

The recorded model adds passive endpoint/link and reader traces; its timing was
checked against the uninstrumented hybrid baseline before this experiment.
Retained local binaries are under `example/out/issue52-study/` and are not
committed. The exact model/runtime hashes are in `provenance.json`.

## Reproduce using retained local binaries

From the repository root, choose a fresh output directory:

```sh
python3 investigations/fixed-credit-buffers/saved/hybrid-c16-seq128-0859/reproduce.py --out /tmp/hybrid-c16-seq128-reproduction
```

The simulator requires permission to open local Unix sockets. The script checks
saved-file and binary hashes, runs the exact program, and requires identical
window counts. `--model` and `--runtime` can locate moved binaries. If rebuilding,
use the source commit above with `reader-instrumentation.patch`, and the existing
DAM builder flags `--grid-n 2 --grid-x 2 --grid-y 2 --scalar-bits 4 --opt-level 0
--jobs 4 --transport-mode hybrid`; explicitly use `--allow-rebuilt-model` to
accept changed binary hashes while retaining the exact window-count check.
The passive native profiling build is optional for reader-rate reproduction.

## Remaining bottleneck

See [BOTTLENECK.md](BOTTLENECK.md) for the confirmed14-credit fallback limit,
measured pending-payload stalls, link utilization, and the next program-only lever.

## Measurement scope

These are intentionally bounded18000-cycle runs. The recorded
`fabric did not complete within 18000 cycles` exit is the measurement cap,
not a claim that the full job completed. The full workload has65536tiles per
reader. Tensor arithmetic is mocked. This snapshot is a performance baseline,
not numerical attention validation or a completed full-workload test.

Longer sequences avoid the demonstrated Select one-iteration serialization:
128/16=8iterations per context. The old short-sequence mix must not be described
as having this .859rate; it regressed with16contexts. No controller fix is
included in this snapshot.
