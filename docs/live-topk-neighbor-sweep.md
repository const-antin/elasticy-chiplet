# Live GPT-OSS selection on the neighbor-only fabric

The live mode computes TopKMultihot from router logits, converts the selected
mask to expert indices, and drives the existing dynamic expert weight readers.
No selected-expert weight tensors are prepacked. EP=1; TP equals chiplet count.
Selected scores, dynamic weight addresses, and mixture weights use ascending
expert-ID order. GPT-OSS softmax normalizes only the four selected logits.
A bounded score-row buffer breaks the collect-then-select fork/join.

The selector was ported from `isca/reproduce-all-models` (134dd6d1 through
024eaf7b, plus the compact timed-override fix from ce212545). Its IR changes are
48e7d39 and 3a918b7, rebased onto the existing chiplet IR. Existing interconnect,
bounded attention, C=8 feedback PMUs, and neighbor forwarding remain in place.
No physical-link connection table is enlarged: the bound remains 20.

## Validation and claims

`tests/test_gpt_oss_live_topk.py` runs real-data, complete small layers against
the eager oracle, using deliberately incorrect host-selected expert IDs.
It covers global and windowed attention, C=8, TP4/EP1, router probabilities,
and final output. The host IDs cannot determine the live result.

`scripts/test_topk_hardware.py` exercises actual BF16 selection, stable ties,
packed rows, selected-ID routing, compact timed overrides, malformed sidecars,
existing metadata operations, and synthesizable RTL. Testbench timeout rules
are separated from the cycle tick so output checking can fire. The production
ready flag uses ordered CReg ports so output polling and acknowledgement do
not suppress selection. Trace output records first result availability once.

The full 128K layer uses synthetic scalar payloads in regular-PMU BSV. Its
selector waits for router data and performs all selection cycles, then substitutes
a reference mask from a simulation-only sidecar. This measures the live routing
dependency and its timing; it does **not** numerically validate a full BF16 layer.
The real numerical checks and BF16 selector hardware tests are separate gates.
`scripts/audit_live_topk.py` requires exactly one selection result and verifies
that every dynamic expert reader starts at or after that result.

## Controlled experiments

All points: BS=1, context=131072, a single full-attention GPT-OSS layer,
regular PMUs, grid_n=4, local memory=1 tile/cycle/chiplet, C=8, bounded KV
streaming, neighbor-only reductions/forwarding, EP=1. This is not an average
of GPT-OSS sliding-window and full-attention layers.

| Grid | Chiplets / expert TP | Attention HP/SP | Global reservations | Extra phase reservations |
|---|---:|---|---|---|
| 2x2 | 4 | 4/1 | PMU3, IO2, MMU2 | context2 IO2; context3 IO1 |
| 4x4 | 16 | 8/2 | PMU3, IO2, MMU2 | context2 IO1 |
| 8x8 | 64 | 8/8 | PMU3, IO2, MMU2 | none |

The 12 bandwidth points use directed-side inter-chiplet rates 1, 1/2, 1/4,
and 16/125 tiles/cycle, with hop latency1. The last rate is 0.128, not 0.125.
The five separate 8x8 latency points use BW1 and latencies1,2,4,8,16 with a
fixed boundary sized for latency16. Do not mix the two latency1 baselines.
Only inter-chiplet bandwidth varies; local off-chip bandwidth stays constant.
All new measurements run on Lagos; no cross-host equivalence is claimed.

## Reproduction

Use the pinned recursive submodules, Python with torch/numpy/protobuf and the
STeP dependencies, the patched BSC toolchain, and Rust1.92.0. Initialize the DAM
fork using `elasticy/sim/dam/setup_dam.py`. Generate Python protobuf files using
a protoc compatible with the installed protobuf runtime (Lagos uses
`python3 -m grpc_tools.protoc`). Build `hwsim`'s release `pnr`.

Compile each grid with `scripts/reproduce_gpt_oss_c8.py compile`, using
`--context 131072 --grid-n 4 --bounded-streaming --neighbor-collectives
--reduction-topology linear --batch-local-projections --live-topk
--topk-simulation-override --pack-iters 160000` and the table's grid,
head-parallel and reservation settings. Output names expected by the queue are
`example/out/live_topk_128k_g2`, `...g4`, and `...g8`. For example:

```sh
python3 scripts/reproduce_gpt_oss_c8.py compile \
  --out example/out/live_topk_128k_g2 --context 131072 --grid 2 --grid-n 4 \
  --head-parallel 4 --bounded-streaming --neighbor-collectives \
  --reduction-topology linear --batch-local-projections \
  --live-topk --topk-simulation-override --pack-iters 160000 \
  --owner-reservations '{"1":{"PMU":3,"IO":2,"MMU":2}}' \
  --phase-owner-reservations '{"2":{"1":{"IO":2}},"3":{"1":{"IO":1}}}'
```

Run the TopK hardware gate and `tests/run_dam_registered_edge.py --chiplets 3`
with and without `--stall-data`, storing pipeline results under `pipeline/normal`
and `pipeline/stall`. Use distinct Cargo target directories for these tests;
concurrent builds sharing an NFS target produced corrupt intermediate files.

Then run:

```sh
python3 scripts/run_live_topk_sweep.py \
  --output example/out/live_topk_sweep \
  --validation-root example/out/live_topk_validation/pipeline \
  --topk-log example/out/live_topk_validation/topk-hardware-trace-fixed.log
```

The queue serializes placement (Symbolica's unlicensed instance restriction),
preserves each workload's recorded partition/reservation settings, freshly
encodes instructions, builds models and the shared runtime, and dispatches all
17 measurements with a 144-chiplet worker budget. Each grid starts its
measurements as soon as its artifacts are ready, while later grids prepare.
A process lock prevents a second launcher from duplicating the sweep. It records commands, PIDs,
return codes, and source hashes. Failed checks prevent publication. Each point
checks completion, exact-once KV addresses, attention spill/reload, neighbor
links, live selection dependency, and accepted memory reads. The collector
reports cycles and full-run memory roofline utilization separately for the two
series. Existing results are never overwritten.

An interrupted queue needs inspection before retry: the point runner intentionally
rejects an existing output directory. Preserve failed logs and choose a fresh
result root; successful encoded workloads and content-addressed model builds
can be reused only with their matching audits and hashes.
