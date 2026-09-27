# Tensor parallel mapping estimates

Native numerical simulator with `MODEL_COMPUTE_TIMING=tile`: each GEMM operator uses 8192 FLOPs/cycle; each other map operator uses 256 operations/cycle. Scan and accumulation retain their existing 256 settings. Scalar width remains 1 and hardware tiles remain 16x16.

| Model | Projection lanes | Estimated cycles | Numerical comparison |
|---|---:|---:|---|
| mamba | 1 | 29,181 | pass |
| mamba | 2 | 20,122 | pass |
| mamba | 4 | 15,664 | pass |
| dflash | 1 | 561,567 | pass |
| dflash | 2 | 327,658 | pass |
| dflash | 4 | 231,157 | pass |

DFlash four-lane candidate uses seven phases, splitting the MLP; its largest added intermediate cut is 384 KiB in BF16. Compiler capacity checks passed for Mamba four lanes, DFlash two lanes, and staged DFlash four lanes. Unstaged DFlash four lanes did not fit in four placement trials.

These cycles are heuristic estimates, not integrated hardware measurements. Native HBM timing uses 48 channels, one-cycle latency and initiation interval, 256 outstanding requests per channel, and one-cycle startup. It does not model the integrated two-read/one-write tile ports, fabric contention, routing, or configuration costs. Lowered dfsim did not complete the full parallel candidates within 120 seconds.

Reproduce the estimates:

```sh
MODEL_COMPUTE_TIMING=tile python3.11 investigations/new-models/sweep_tensor_parallel.py --native-only --models mamba dflash --degrees 1 2 4 --workers 2 --out artifacts/hierarchical-models/tile-timing
MODEL_COMPUTE_TIMING=tile python3.11 investigations/new-models/sweep_tensor_parallel.py --native-only --staged --models dflash --degrees 4 --out artifacts/hierarchical-models/tile-timing-staged
```

The native extension must be available on PYTHONPATH; the sweep selects `artifacts/step-perf-softplus/python`. Each result records bandwidth settings, graph hash, numerical checks, and simulator binary hash. Default timing remains `unlimited` for compatibility with existing artifacts.

Hardware verification of the merged hierarchical MMU design and these mappings is pending.

## Channel-parallel Mamba recurrence

Experimental `--state-parallel` splits inner channels into independent feedback Scans, preserving token order and the complete state axis within each lane. Direct column streams replace selection GEMMs for u, z, delta and B; output columns are assembled with RetileCol. C remains a shared input-dependent projection. Full state and prior-state diagnostics are reconstructed and checked against float64 reference equations.

With four projection lanes, the original single-state-lane estimate is 15,664 cycles. Before the layout change, two/four/eight state lanes estimated 12,350/10,692/10,500 cycles. Two lanes capture 64% of the eight-lane reduction. After the layout change, two/four state lanes estimate 12,294/10,662 cycles; all numerical comparisons pass. These are native timing estimates. Capacity and integrated hardware completion must be verified separately.

```sh
PYTHONPATH=artifacts/step-perf-softplus/python MODEL_COMPUTE_TIMING=tile python3.11 investigations/mamba-dit-semantics/mamba_layer.py --schedule scan --length 16 --tensor-parallel 4 --state-parallel 2 --out artifacts/hierarchical-models/state-stream-timing/mamba-sp2
```

## Two-lane DFlash attention

`--attention-parallel 2` splits query-head streams, matching replayed K/V and output-weight streams, into two independent attention pipelines. Each pipeline reduces its head contributions locally; an explicit Add combines the two hidden-state outputs. The MLP retains four projection lanes and seven declared phases.

Published B1/C64/D16 numerical validation passes (including attention probabilities and final output). Native estimate: 190,399 cycles, versus 231,157 without attention parallelism. The hierarchical compiler completed packing, placement, and code generation at seed 2, packing budget 1,000,000, placer seed 42. Artifact: `artifacts/hierarchical-models/dflash-head-timing/ap2/pnr-seed2`.

190,399 cycles is below the graph's approximately 197,825-cycle source-read floor at two BF16 tiles/cycle. This exposes the native simulator's generous memory assumptions; the estimate cannot establish actual roofline efficiency. Integrated DAM verification is queued using scalar1, hybrid transport, two read credits and one write credit per cycle. Its mocked tensor transport checks hardware control/completion and timing; numerical validation is separate in the native functional simulator.

```sh
PYTHONPATH=artifacts/step-perf-softplus/python MODEL_COMPUTE_TIMING=tile python3.11 investigations/dflash-layer/validate.py --schedule rolled-staged --dtype float32 --isl 64 --block-length 16 --tensor-parallel 4 --attention-parallel 2 --out artifacts/hierarchical-models/dflash-head-timing/ap2
python3.11 investigations/new-models/run_tensor_parallel_hardware.py --prewarm artifacts/hierarchical-models/dflash-head-timing/ap2
```

Four DFlash attention lanes were also numerically correct but estimated the same 190,399 cycles as two lanes, indicating another stage controls native critical-path timing. Its initial seed-2 packing trial exceeded capacity. Two attention lanes remain the selected candidate.
