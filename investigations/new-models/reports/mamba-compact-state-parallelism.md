# Compact Mamba channel state parallelism

## Mapping

The recurrence remains the same multiply-then-add feedback Scan, independently
partitioned along INNER channels. No token dependency is removed or approximated.

The compact graph first turns each complete U/Z/delta activation into a token
stream, then splits that token into channel slices. A Parallelize node distributes
successive channel slices to the two independent state-update lanes. Each lane
therefore receives every token in order, with half the channels. This shares token
streamification rather than allocating one sequence buffer per lane.

B token columns and the C selector are generated once and broadcast to both
lanes. Constant A coefficients are evaluated during weight preparation. Each lane
collects its output token columns, and StaticReassemble plus RetileRow restores
the channel order for the output projection. Default runs retain state-history
checks; `--no-state-diagnostics` removes only state/prior-state history exports
and their graph reassembly. U, Z, delta, Y, and final output remain checked against
independent float64 PyTorch equations.

## Evidence

Published architecture: B1, L16, H768, INNER1536, STATE16, delta rank48.
Physical design: monolithic 4x4, hierarchical MMU groups, scalar width 1, tiles16x16.
Native timing: GEMM 8192 FLOPs/cycle; other maps and Scan 256 operations/cycle.

| Candidate | Native cycles | Numerical result | Compiler result |
|---|---:|---|---|
| Existing TP4, state1 | 15664 | Previous baseline passes | Previous baseline fits |
| Whole-sequence split TP4, state2 | 12294 | Pass | Recurrence41 standalone PMU slots exceeds 36 |
| Compact token-major TP4, state2, production | 12340–12341 | U/Z/delta/Y/output pass | Full packing, placement, codegen pass |
| Compact token-major TP4, state2, diagnostic | 12341 | Also states/prior states pass | Diagnostic variant not selected for hardware |
| Compact token-major TP4, state4, production | 10685 | Pass | No fit within 1M proposals, seed 1, overflow 10 |

The selected mapping has a 21.2% native latency reduction versus state1 (1.27x).
The native model is a heuristic; integrated hardware completion and timing are
**not validated**. The old graph's 7747-cycle aggregate-memory floor cannot be
used as a precise roofline for this graph without recounting its traffic, since
production omits state-history diagnostic writes.

Selected final recurrence resources: 23 native standalone PMU sites plus 5 PMU
carry-over sites (28/36 total), 4 native MMU groups plus 1 carry-over MMU group,
6 CU sites and 11 IO sites. All phases fit. Input phase uses 29 PMU, 10 MMU, 2 CU,
11 IO. Seed 2 had an unrelated input-phase resource fit assertion; seed 1 is pinned.

## Reproduce

From the integration checkout:

```sh
MODEL_COMPUTE_TIMING=tile PYTHONPATH=artifacts/step-perf-softplus/python \
python3.11 investigations/mamba-dit-semantics/mamba_layer.py \
  --length 16 --schedule scan --tensor-parallel 4 --state-parallel 2 \
  --no-state-diagnostics --out artifacts/hierarchical-models/compact-token-state/mamba-sp2

HWSIM_DESIGN="$PWD/designs/monolithic-n4-4x4.json" \
HWSIM_PACK_ITERS=1000000 HWSIM_ANNEAL_ITERS=10000 \
HWSIM_PACK_SEED=1 HWSIM_PLACER_SEED=25 HWSIM_DUMP_PACKING_DETAILS=1 \
hwsim/target/release/pnr \
  --pb artifacts/hierarchical-models/compact-token-state/mamba-sp2/mamba_layer.pb \
  --out-dir artifacts/hierarchical-models/compact-token-state/mamba-sp2/pnr-seed1
```

Omit `--no-state-diagnostics` and choose another output directory to reproduce
all state checks. Full diagnostic run max absolute error for states/prior states
was approximately 2.88e-8. A reduced numerical regression covering diagnostic and
production variants lives in `tests/test_mamba_compact_state.py`.

`candidate.json` pins graph hash and placement; `step/` and placement `graph/`
symlinks package the selected artifacts for `run_tensor_parallel_hardware.py`.
Run manifests also record source and native simulator hashes.
