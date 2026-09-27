# Mamba placement after corrected stop-token lowering

## Selected candidate

Use `artifacts/hierarchical-models/hardware-debug/mamba-fit-recovery/norm2-candidate`. It contains `candidate.json` and a `step` directory linking the source graph and data. Its selected placement is `artifacts/hierarchical-models/hardware-debug/mamba-output8-rows-fixed/norm2-pnr`; all six phases completed packing, placement and code generation, including `graph/PackedConfigs.bsv`.

The source graph is `compact-stages/mamba-output8-norm2/mamba_layer.pb`, SHA256 `972e0ae1a3b037cfb703f779785b6bb3865905d159c48e82ab75d2862c56eebb`. The original 6952-cycle output8 candidate and the older 9055-cycle candidate remain intact.

This changes normalization parallelism from four lanes to two. State lanes remain four; output projection lanes remain eight. Scalar width 1, tile 16×16, hierarchical 4×4 fabric, neighbor links and synthesis boundaries are unchanged. Normalization costs 66 additional native cycles but releases sufficient capacity after the compiler's correct row split/merge lowering.

## Evidence

- Native checkpoint and output validation: PASS, 7018 estimated cycles.
- Independent full published-dimension diagnostic with generic D spanning −0.7 to 0.9: PASS, 7019 cycles. Output maximum absolute error 7.165e−8; states and prior states 3.212e−8. Report: `hardware-debug/mamba-fit-recovery/published-generic-D.json`.
- Strict lowered graph simulation: PASS, 5234 cycles, no mismatched stop tokens or missing End. This checks lowered control completion using placeholder payloads, not numerical hardware results.
- Full six-phase compiler placement/codegen: PASS with packing seed 2, one million packing iterations, placer seed 42, 10000 anneal iterations, default barrier splice.
- Hardware validation remains pending. Neither native nor strict dataflow timing is measured hardware performance.

| Phase | Native PMU | Carry PMU | CU | Native MMU | IO | Carry MMU |
|---|---:|---:|---:|---:|---:|---:|
| Input |24|0|8|9|12|0|
| Raw convolution |26|2|2|5|12|1|
| Activation |33|3|16|3|4|0|
| Delta |20|2|6|10|12|1|
| Recurrence |27|7|13|6|12|0|
| Output |24|3|3|9|12|1|

Activation uses all 36 standalone PMUs; recurrence uses 34. All other resource totals fit. A direct-boundary trial with unchanged 6952 graph and `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1` still required 37 PMUs in phase 1; it is rejected. The failed trial is preserved under `hardware-debug/mamba-output8-rows-fixed/pnr-direct-boundary`.

## Roofline accounting

Production ancestry has 15477 source-read tiles, 48 output-write tiles and 16624 physical tile GEMM issues. The aggregate source-memory floor remains 7738.5 cycles; sum of phase floors is 7779.5 cycles. These counts exclude checkpoint/state diagnostic branches. The actual validated graph retains U/Z/delta/Y checkpoints and omits state diagnostic writes; independent diagnostic validation checks states separately.

The native estimate is 9.3% below the aggregate physical memory floor and 22.5% below 9055. This is a heuristic scheduling result: generous simulator HBM and zero-cost layout operations allow it to cross a bound that the physical machine cannot beat. No claim of physical bandwidth utilization follows from this estimate. No bandwidth inflation, special constant-D folding, or expanded hardware was used.

## Reproduce

From the integration worktree:

```sh
PYTHONPATH=artifacts/step-perf-softplus/python MODEL_COMPUTE_TIMING=tile \
python3.11 investigations/mamba-dit-semantics/mamba_layer.py \
  --length 16 --schedule scan --tensor-parallel 4 --state-parallel 4 \
  --activation-parallel 8 --delta-parallel 4 --balanced-conv \
  --defer-gating --precompute-update --gate-parallel 4 \
  --projection-output-shards --output-projection-parallel 8 \
  --norm-parallel 2 --conv-parallel 2 --separate-conv-activation \
  --compact-loop-frames --no-state-diagnostics --out /tmp/mamba-norm2-reproduce

HWSIM_DESIGN="$PWD/designs/monolithic-n4-4x4.json" \
HWSIM_PACK_ITERS=1000000 HWSIM_ANNEAL_ITERS=10000 \
HWSIM_PACK_SEED=2 HWSIM_PLACER_SEED=42 HWSIM_DUMP_PACKING_DETAILS=1 \
artifacts/hierarchical-models/hardware-debug/mamba-fit-recovery/pnr-rowfix \
  --pb artifacts/hierarchical-models/compact-stages/mamba-output8-norm2/mamba_layer.pb \
  --out-dir /tmp/mamba-norm2-pnr-reproduce

HWSIM_DF_SIM_TIMEOUT_SECS=180 \
artifacts/hierarchical-models/hardware-debug/mamba-fit-recovery/pnr-rowfix \
  --pb artifacts/hierarchical-models/compact-stages/mamba-output8-norm2/mamba_layer.pb \
  --dfsim-only --out-dir /tmp/mamba-norm2-dfsim-reproduce
```

For full-state validation omit `--no-state-diagnostics`. The generic-D run patches `make_inputs` to replace D with `torch.linspace(-0.7,0.9,D.numel())`; all other options above remain unchanged. The published generic-D report records source and simulator hashes.

Packing and strict completion were recorded against the pinned `pnr-rowfix` executable, SHA256 `d1d01fd2d439b58451d90b91f66cb2f210ff01e3ae07e504e5e03c4d9128fa9a`; source hashes are in `hardware-debug/mamba-fit-recovery/compiler.json`. The subsequent compiler adds DFlash column-block lowering only for multiple physical rows. Its strict norm2 rerun also passes at 5234 cycles; final pnr SHA256 `ac5db3832f743bf95c50991e949c2ee9bcc62caabae35b764541df0ebf1a2e40`, downtiler SHA256 `98e95af87fe49974a8da64c05a261983003916ffdc5fff151aaf4b57f20e64ef`. This later check does not replace the pinned placement provenance.
