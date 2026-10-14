# Frozen neighbor-decode sweep

> **Superseded workload checkpoint:** subsequent 4×4 runs at 1, 1/2, and
> 1/4 tiles/cycle failed the zero-spill audit (648 spilled and reloaded tiles
> each). The original archive is retained as diagnostic evidence. The four
> 8×8 measurements below passed their audits, but are not corrected-program
> results. See ../saved_mask_streaming_correction for the cause, compiler fix,
> regression evidence, and pending validation. Counts below describe the
> historical save, not current sweep completion.

The archive preserves the three encoded workloads (2×2, 4×4, 8×8), placements,
reader images, source revisions and patches, and reproduction scripts.
It was refreshed on 2026-10-13 to include the feedback return queue fix:
data/control DAM boundary FIFOs have depth 1; unbackpressured feedback has
one slot per transit cycle. The local connection bound remains 20. The compiled hybrid router has five
data VCs, depth two per VC, and control depth two. Increasing DAM latency consequently also changes possible throughput.

## Scope

BS=1, context 131072, C=8, bounded streaming attention, regular PMU,
expert EP=1 and TP=chiplet count. Attention HP/SP is 4/1, 8/2, 8/8 respectively.
Bandwidth points are 1, 1/2, 1/4, 16/125 tiles/cycle per NSEW direction;
8×8 at bandwidth 1 also has a latency-2 point: 13 unique measurements.
Credits can accumulate at endpoints; these are sustained bandwidth budgets.
Synthetic-payload hardware runs establish timing, addresses, and completion;
real-data numerical validation is separate.

This is a workload/source snapshot, not a claim that the sweep has finished.
At this save, four points have passed the completion and address audits:

| Grid | NSEW tiles/cycle | DAM latency | Execution cycles |
|---|---:|---:|---:|
| 8×8 | 1 | 1 | 32,626 |
| 8×8 | 1/2 | 1 | 32,915 |
| 8×8 | 1/4 | 1 | 34,780 |
| 8×8 | 1 | 2 | 32,886 |

Each read 524,288 KV tiles, with no duplicate or missing required KV addresses
and zero attention-temporary spill/reload. The remaining nine points are pending.
`results/summary.json` and the individual reports/audits preserve the measured
numbers; the raw-trace replay is separately archived in the delay-analysis folder.
Failed pre-simulation attempts are not measurements. Latency 2 uses feedback
depth 2 and data/control depth 1, so this is not a pure fixed-throughput latency test.

## Replay

Use the recorded main and STeP revisions plus their patches and untracked source
from the archive in a configured checkout. Python, BSV, DAM and compiler dependencies
are required; this is not a standalone SDK. The source manifest records revisions
and per-file SHA-256 values. The archive excludes raw simulation logs and numerical
weight tensors. See ../README.md for source regeneration and dependency details.

```sh
mkdir /tmp/neighbor-sweep-replay
tar -xzf examples/gpt_oss_c8/saved_neighbor_sweep/neighbor-sweep-repro.tar.gz -C /tmp/neighbor-sweep-replay
python scripts/run_neighbor_decode_sweep.py --point g2_bw1-1_lat1 --source /tmp/neighbor-sweep-replay/workloads/g2 --results example/out/neighbor_sweep_replay
python scripts/collect_neighbor_decode_sweep.py --root example/out/neighbor_sweep_replay --output example/out/neighbor_sweep_replay/summary --require-complete
```

Select workloads/g4 or workloads/g8 for the corresponding point IDs.
Use a fresh result root. The collector deliberately fails until all 13 unique
points have completed and passed their audits; it never fills missing data with
estimates. Frozen instructions preserve exact placement; regeneration may differ.

The earlier completed delay-analysis run is independently archived and replayable
in ../saved_read1_delay_analysis, including its raw trace and bandwidth plot.
Nothing has been pushed.

## Selected hardware model provenance

`selected-model-provenance.tar.gz` preserves the model descriptors, compiled
artifact hashes, native build settings, pinned DAM driver identity, and validated
launch scripts for the actual Lagos models. Its 27 inputs have been verified
against the enclosed SHA-256 manifest. Hardware binaries/toolchains remain
external dependencies. The 8×8 model uses generated C++ from BSC 2026.07.1;
2×2 and 4×4 use the recorded patched BSC 2025.01.1 link. Model descriptors
preserve these differences. Model validation does not replace run completion
and address audits.

## Refresh the interactive comparison

After collecting current audited results, regenerate the selectable matrix:

```sh
python scripts/render_neighbor_sweep.py --summary example/out/neighbor_sweep_128k/summary/summary.json --output /path/to/neighbor-sweep.html
```

The view is a dated snapshot. Pending points never receive estimated results.
Its renderer and template are included in the source archive. Selection behavior
and absence of horizontal overflow were checked at 736px and 320px viewports.

## Transport-depth correction

The original sweep manifest's phrase “hardware link depth 20 unchanged” is a
documentation error. Twenty is the local connection-table bound. The actual
selected hybrid models report five data VCs per direction, depth two per VC,
and control depth two. DAM boundary data/control FIFOs have depth one; feedback
depth equals visibility latency. `transport-invariants.json` records the selected
model descriptors and source checks. No running simulation or hardware setting
was changed by this correction. Historical manifests are preserved verbatim.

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

## Result identity checks

New sweep directories omit the source workload's old completion audit. The
collector requires matching execution-cycle counts in the status, hardware
report, layer audit and KV audit, and requires the layer audit to identify the
actual run directory. These checks also support reports copied between hosts.
Ten collection tests passed, including rejection of inherited or mismatched
audits; all four saved completed measurements pass these stronger checks.
The nine already-running experiments retain their launch inputs unchanged.
