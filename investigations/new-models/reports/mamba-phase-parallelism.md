# Mamba: selective parallelism and small stage handoffs

## Measured heuristic bottlenecks

The original compact two-state-lane candidate took 12,341 native simulator
cycles. Making just one phase's compute effectively unlimited gave:

| Phase | Cycles with unlimited compute in that phase | Improvement |
|---|---:|---:|
| Input projections/normalization | 12,061 | 280 |
| Causal convolution | 11,027 | 1,314 |
| Delta projection | 11,395 | 946 |
| Selective recurrence | 10,471 | 1,870 |
| Output projection | 12,247 | 94 |

All compute unlimited gave 7,839 cycles. These sensitivity experiments overlap
and cannot be added. They identify convolution, delta, and recurrence as useful
targets; widening only the output projection would have little benefit.

The native model has 48 generous HBM channels; it does not model the integrated
system's two-read-tile-per-cycle ceiling. Native timing is a mapping heuristic,
not integrated hardware measurement.

## Generic-weight improvements

* Split convolution SiLU across four channel lanes; leave the four shifts and
  surrounding projections shared. Sum the four convolution terms in a balanced
  tree, reducing dependent additions from three to two.
* Shard delta projection by its **output rows** before the narrow K48 GEMM. Each
  of four lanes computes its bias and Softplus before a single reassembly.
  This accelerates the narrow GEMM as well as the activation without another
  split/reassembly pair between them.
* Carry token-major channel slices into independent state Scan lanes. Precompute
  delta times U in the preceding phase, replacing the existing U handoff tensor
  with the same-sized delta-U tensor. Remove the now-redundant per-lane multiply
  and materialization chain.
* Defer the skip addition and Z gate to the output phase. Z, skip, and residual
  take direct phase-3-to-phase-5 buffered edges; recurrence emits only raw Y.
  This removes the replicated gating graph from the state lanes.
* Fuse skip addition and Z multiplication inside two output channel lanes before
  one reassembly. Four gate lanes are faster natively but exceed phase-5 capacity.

These changes preserve learned, nontrivial D weights. There is no D=1 constant
folding in the selected candidates. Generic-skip regression uses D values from
-0.7 to 0.9 and verifies all states, prior states, and final output.

Published-size selected schedule also passes the complete diagnostic run: all
states and prior states have maximum absolute error about 3.62e-8; final output
error is about 1.39e-7 against float64 reference. Reduced generic-D tests pass.

## Comparisons

All rows use the published B1 L16 H768 INNER1536 STATE16 delta-rank48 model,
scalar width 1, physical 16x16 tiles, neighbors enabled, hierarchical MMU groups,
and a monolithic 4x4 placement target unless explicitly marked expanded.

| Candidate | Native cycles | Capacity evidence |
|---|---:|---|
| TP4, state1 baseline | 15,664 | Previous baseline fits |
| Compact token-major state2 | 12,340–12,341 | Fits seed 1 |
| State2 + four activation lanes | 11,215 | Fits seed 1 |
| State3 + activation4 + skip hoisting | 10,110 | Fits seed 2 |
| State3 + delta4 + balanced convolution | 9,505–9,506 | Fits seed 1 |
| State4 + deferred gate + precomputed update | 9,141 | Fits seed 2 |
| Same + two gate lanes | 9,055 | Fits seed 2; selected candidate |
| Same + four gate lanes | 9,009 | Phase5 needs 39 PMU sites, exceeds 36 |
| State4 + delta4 + balanced, original gating | 8,953 | Fits isolated **5x5** fabric; current 4x4 does not fit |

The 9,141 candidate improves 10,110 by 9.6%. The selected 9,055 candidate improves it by 10.4%; complete packing, placement,
and configuration generation succeeded with seed 2. No integrated hardware timing is claimed.

The isolated standard 5x5 design has 25 MMU, 25 CU, 55 standalone PMU sites,
versus 16, 16, 36 on the current design. It is an expansion proposal, not a
hardware implementation. Custom probes adding ten PMU sites, or eight PMU and
two CU sites, still failed bounded packing with overflow 2. More SRAM bytes alone
would not address the graph's metadata and operator-slot allocation constraints.

The selected recurrence uses 29 native PMU sites and 7 carry-over PMU sites
(36/36), 11 CU, 5 MMU, and 12 IO. Output/gating uses 28 native PMU plus 4 carry
(32/36). All phases fit the existing design. Maximum logical live activation cut
is 444,416 float32 bytes (217 KiB at BF16), not an expanded state-history tensor.

## Recounted roofline

`tiny_roofline.roofline(graph)` counts physical GEMM tile issues, including
padding and layout GEMMs, and source/sink tiles. Production ancestry excludes
checkpoint-only U/Z/delta/Y branches and state-history exports. Selected production
ancestry has 16,720 GEMM tile issues, 15,478 reads, and 48 writes.

| Phase | GEMM tile issues | Reads | Writes | Optimistic cycles |
|---|---:|---:|---:|---:|
| Input | 9,216 | 9,312 | 0 | 4,656 |
| Convolution | 384 | 484 | 0 | 242 |
| Delta | 864 | 961 | 0 | 480.5 |
| Recurrence | 1,552 | 112 | 0 | 97 |
| Output/gate | 4,704 | 4,609 | 48 | 2,304.5 |

Assumptions: 16 GEMM tile issues/cycle, two read tiles/cycle, one write tile/cycle;
unconstrained on-chip reuse and handoffs. Aggregate floor: **7,739 cycles**;
phase-summed floor: **7,780 cycles**. The 9,055 candidate is 85.5% of this
aggregate roof in the native estimate, not measured physical bandwidth use.
See `artifacts/hierarchical-models/mamba-sensitivity/final-rooflines.json` for
both production ancestry and the actual graph retaining checkpoints.

## Reproduce current candidates

```sh
MODEL_COMPUTE_TIMING=tile PYTHONPATH=artifacts/step-perf-softplus/python \
python3.11 investigations/mamba-dit-semantics/mamba_layer.py \
  --length 16 --schedule scan --tensor-parallel 4 --state-parallel 4 \
  --activation-parallel 4 --delta-parallel 4 --balanced-conv \
  --defer-gating --precompute-update --gate-parallel 2 \
  --no-state-diagnostics \
  --out artifacts/hierarchical-models/deferred-gate/mamba-sp4-gate2

HWSIM_DESIGN="$PWD/designs/monolithic-n4-4x4.json" \
HWSIM_PACK_ITERS=1000000 HWSIM_ANNEAL_ITERS=10000 \
HWSIM_PACK_SEED=2 HWSIM_PLACER_SEED=42 HWSIM_DUMP_PACKING_DETAILS=1 \
hwsim/target/release/pnr \
  --pb artifacts/hierarchical-models/deferred-gate/mamba-sp4-gate2/mamba_layer.pb \
  --out-dir artifacts/hierarchical-models/deferred-gate/mamba-sp4-gate2/pnr-seed2
```

Use gate-parallel 1 and output directory `mamba-sp4-preupdate` for the pinned
9,141 candidate. Omit `--no-state-diagnostics` and use another directory to
verify all state histories. Run manifests pin graph, source, and simulator hashes;
packaged candidates pin placement seeds and generated configuration paths.

The readout-GEMM alternative is separately recorded: logical-N1 native timing
9,512 cycles versus 9,533 with a 16x padding correction on that readout only. It
did not fit current capacity and is not selected. Direct eight-way activation
Parallelize also failed the hardware template port limit; its 9,926 numerical
result is not a realizable placement.
