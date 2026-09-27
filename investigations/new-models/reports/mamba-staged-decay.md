# Mamba: staged decay and compact loop frames

The current experiment keeps scalar width1,16×16 tiles, neighbors, the hierarchical4×4 fabric, generic weights, and native timing8192 GEMM /256 other FLOPs per cycle.

The previous fully fitted candidate remains pinned at `artifacts/hierarchical-models/deferred-gate/mamba-sp4-gate2/candidate.json` (9055 native cycles).

## Selected result

`artifacts/hierarchical-models/compact-stages/mamba-output8/candidate.json` is fully packed, placed and code-generated at seed2. It takes **6952 native cycles**, a23.2% reduction from9055 and10.2% below the7738.5-cycle physical source-memory floor. The selected graph avoids separate decay staging; it instead uses **eight independent output-channel projection GEMMs** in the final phase and a2×4 merge tree. Input projection degree remains4. Graph SHA256: `f59a801c32ebe9f666e941a0afb29d1e8e5ec3d506b8d5c5d071d9f68faf23f1`.

## Changes

- Project independent weight output rows directly instead of splitting the reduction dimension and all-reducing.
- Parallelize RMS normalization into four channel lanes. Fold its algebra as weighted input times Rsqrt(sum squares+epsilon×width), with sqrt(width) folded into normalization weights.
- Compute raw causal convolution in two channel lanes, remove the zero-lag identity GEMM, and apply SiLU in a separate phase using an eight-lane2×4 routing tree.
- The selected graph retains four recurrent Exp lanes. A separate twelve-Exp preparation stage was explored and rejected because it exceeds PMU capacity.
- Use four state lanes and four deferred output gate lanes.
- Keep independent map lane streams flat and restore loop axes at reassembly/buffer boundaries. Preserve RMS frames for the existing compiler broadcast rewrite.
- Optional staged-decay experiments buffer delta-times-input, B and C once in their producer phase. This option is not enabled in the selected graph.

## Numerical evidence

`compact-stages/mamba-output8`: production checkpoints and final output pass at6952 native cycles. Full published diagnostic graph separately passes at6954, including states and prior states (maximum absolute error4.45e-8); final output error1.53e-7. A further full published-dimension run with D spanning−0.7 to0.9 passes all state/output checks at6953 native cycles (`published-generic-D.json`). Five regressions pass, including nontrivial learned skip D spanning−0.7 to0.9 and all state checkpoints. Tolerances remain atol2e-5/rtol2e-4.

The selected graph has15477 production source reads,48 output writes and16624 physical tile GEMM issues. Its aggregate source-memory lower bound is7738.5 cycles; sum of per-phase bounds is7779.5. Native timing below that lower bound is possible because the simulator uses generous HBM and currently gives retile operations zero compute cost. It does not demonstrate physical bandwidth utilization or hardware performance.

## Capacity status

Initial compact experiment passed7688 but needed43 PMUs in decay phase versus36. Flattening decay framing reduced a subsequent unvalidated variant to40; that variant also failed native stop-token handling and is not selected. The corrected direct-buffer variant passes7684 native cycles but requires42 PMUs (34 native plus8carry). It is not selected. Norm2/output8 passes7018 but seed2 uses13 IO units in raw convolution, above12. Norm4/output8 packs all phases successfully; graph packing searches are global and these outcomes depend on the chosen seed.

|Phase|Native PMU|Carry PMU|Native CU|Native MMU|Native IO|
|---|---:|---:|---:|---:|---:|
|Input normalization/projections|34|0|11|10|12|
|Raw convolution|31|3|2|5|11|
|Conv activation|30|2|16|6|4|
|Delta projection|24|1|7|10|12|
|Recurrence|27|7|13|5|12|
|Output projection|28|4|3|9|12|

Additional carries: raw convolution1 IO and2 MMU; activation1 MMU; delta1 MMU. All are within16MMU/16CU/36standalonePMU/12IO capacities. Maximum logical live activation cut is444416float32 bytes (217KiB BF16); this excludes physical allocation and diagnostic writes. Hardware simulation has not validated performance or correctness yet.

## Reproduce

Run from the integration worktree with `MODEL_COMPUTE_TIMING=tile` and `PYTHONPATH=artifacts/step-perf-softplus/python`:

```sh
python3.11 investigations/mamba-dit-semantics/mamba_layer.py \
  --length 16 --schedule scan --tensor-parallel 4 --state-parallel 4 \
  --activation-parallel 8 --delta-parallel 4 --balanced-conv \
  --defer-gating --precompute-update --gate-parallel 4 \
  --projection-output-shards --output-projection-parallel 8 --norm-parallel 4 --conv-parallel 2 \
  --separate-conv-activation \
  --compact-loop-frames --no-state-diagnostics \
  --out artifacts/hierarchical-models/compact-stages/mamba-output8
```

Remove `--no-state-diagnostics` for the independent full-state check. Use HWSIM_DESIGN=designs/monolithic-n4-4x4.json (absolute path), HWSIM_PACK_ITERS=1000000, HWSIM_ANNEAL_ITERS=10000, HWSIM_PACK_SEED=2, HWSIM_PLACER_SEED=42 and HWSIM_DUMP_PACKING_DETAILS=1 with `hwsim/target/release/pnr --pb .../mamba_layer.pb --out-dir .../pnr-seed2`.
