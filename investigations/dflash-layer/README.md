# Parameterized DFlash decoder layer in STeP

`config.py` is the shared configuration for the STeP graph (`layer.py`), the
independent PyTorch reference and the numerical runner (`validate.py`). All
shapes derive from it. This expresses **one complete Qwen3 DFlash decoder
layer**, using synthetic weights. It does not load the checkpoint or implement
the full five-layer draft model, target model, vocabulary projection, or
speculative acceptance loop.

The default architecture is
[z-lab/Qwen3-4B-DFlash-b16](https://huggingface.co/z-lab/Qwen3-4B-DFlash-b16/blob/b74e3a329c4d963783143b1e970d95b002be72bd/config.json):

| Setting | Published default | Small test preset |
|---|---:|---:|
| Hidden size H | 2560 | 24 |
| Query heads Q | 32 | 4 |
| KV heads K | 8 | 2 |
| Head dimension E | 128 | 8 |
| MLP intermediate size M | 9728 | 40 |
| Draft block D, including anchor | 16 | 16 |
| RoPE theta | 1,000,000 | 1,000,000 |
| RMSNorm epsilon | 1e-6 | 1e-6 |
| Dtype | bfloat16 | float32 |

Batch size defaults to 1, position offset to 0, and ISL to 64 (5 for the small
preset). These are **probe workload choices**, not trained checkpoint settings.
Unless supplied explicitly, context length defaults to ISL. The published
checkpoint has five layers; this probe instantiates just one.

## Sequence and tensor shapes

Let B be batch size, C the **currently available target context**, and D the
block length. D includes one known anchor and D-1 draft positions. At the first
step, C=ISL, the initial prompt length. As accepted tokens become available,
C grows while ISL stays fixed. The anchor occupies the first position after
that context; it must not also be counted in C.

| Tensor | Logical shape |
|---|---|
| Prepared target context | `[B, C, H]` |
| Draft hidden states / layer output | `[B, D, H]` |
| Queries | `[B, Q, D, E]` |
| Keys and values before GQA replication | `[B, K, C+D, E]` |
| Attention scores / probabilities | `[B, Q, D, C+D]` |
| Concatenated head output | `[B, D, Q*E]` |
| Gated MLP intermediates | `[B, D, M]` |

For example, C=64 and D=16 means **16 queries and 80 keys/values**. Later,
C=96 with the same block means 16 queries and 112 keys/values. Attention sees
all context and all block positions, including later mask positions: this is
bidirectional block drafting. No causal mask is applied.

The context input is already fused and normalized by the outer DFlash model
(`hidden_norm(fc(target_hidden))`). Within this layer, input RMSNorm applies
only to draft hidden states. Shared K/V projections operate on the prepared
context and normalized draft states. Q/K then receive per-head RMSNorm and
split-half RoPE; grouped-query attention, output projection, residual,
post-attention RMSNorm and a SiLU-gated MLP complete the layer. The implementation
follows the official
[Qwen3 DFlash layer source](https://github.com/z-lab/dflash/blob/07ebd93db9f472af339b644bb70221ad8428328a/dflash/model.py).

`position_offset` is the absolute position of the **first context token**.
Context positions are offset through offset+C-1; block positions are
 offset+C through offset+C+D-1. A single scalar offset applies to the batch.
This probe uses full history, not a sliding window: C must be at least ISL.
C=ISL=0 is allowed for an empty-context experiment.

Q must be divisible by K, and E must be even for RoPE. Sizes must be positive
integers (C, ISL and offset may be zero), and theta/epsilon finite and positive.
**H need not equal Q*E**: the published layer projects 2560 to 4096 for Q, then
projects the 4096 attention output back to 2560. The small preset deliberately
also exercises unequal widths.

## Dtype and scope of numerical validation

The published configuration retains `dtype='bfloat16'`. The current STeP
numerical backend supports **float32 only**. Graph construction and simulation
reject float16/bfloat16 with an explicit error. Select `--dtype float32` to
validate the architecture in float32; there is no silent cast or mock-bfloat16
claim. PyTorch inputs/weights must match the shared configuration's dtype.
Adding actual reduced-precision arithmetic to the simulator remains necessary
for bfloat16 numerical equivalence.

Weights are synthetic, nonzero and reproducible. This tests expression of the
layer equations, not pretrained quality, trained block-length flexibility, or
speculative acceptance rates. Changing dimensions or D is supported as an
**experiment**; reports list `architecture_overrides` and
`checkpoint_architecture_matches`. Dtype changes are reported separately.
ISL, C, batch and position offset are runtime workload settings. No alternate
architecture or block length is presented as the checkpoint's trained setup.

STeP specializes the graph to configured lengths. It statically unrolls batch
and heads, shares KV heads across query groups, and computes all input-dependent
layer operations in the simulator. Constant RoPE tables and signed permutation
matrices are host-generated. Projected K/V concatenation uses constant column-embedding
matrices. Every GEMM explicitly uses a transposed RHS (`A @ Bᵀ`). Full matrices are tiles; this prioritizes semantic validation and can
be expensive for long contexts. There is no persistent cache, hardware mapping,
tile-limit verification or performance claim. The runner reuses the small
native-operator wrapper in `../mamba-dit-semantics/probe.py`.

## Run

Use a compatible local extension; the original global extension is too old for
this checkout's schema. Build it if needed:

```bash
bash investigations/mamba-dit-semantics/build_simulator.sh
export PYTHONPATH="$PWD/artifacts/step-perf-softplus/python"

# Inspect exact published defaults (including bfloat16) without simulation.
python3.11 investigations/dflash-layer/validate.py --describe

# Fast numerical check.
python3.11 investigations/dflash-layer/validate.py --preset small \
  --out artifacts/dflash-layer/small-c5-d16

# Actual architecture dimensions, explicitly using float32 arithmetic.
python3.11 investigations/dflash-layer/validate.py --dtype float32 \
  --isl 64 --context-length 64 --block-length 16 \
  --out artifacts/dflash-layer/published-c64-d16

# Growing context and an experimental block length.
python3.11 investigations/dflash-layer/validate.py --preset small \
  --batch-size 2 --isl 8 --context-length 24 --block-length 8 \
  --position-offset 100 --rope-theta 10000 --rms-norm-eps 1e-5 \
  --out artifacts/dflash-layer/experiment-c24-d8

python3.11 -m pytest investigations/dflash-layer/test_layer.py -q
```

Every configuration field has a corresponding CLI option, including
`--hidden-size`, `--query-heads`, `--kv-heads`, `--head-dim`, and
`--intermediate-size`. Python callers can use immutable `Config` plus
`dataclasses.replace`, and call `build(config, weights, draft, context)` or
`run(config, output_directory, seed)`. Supply both ISL and C when changing them
with `replace`; context is resolved when each configuration is created.

The reference uses batched native PyTorch RMSNorm and scaled-dot-product
attention, explicit GQA replication, and concatenated head projection. STeP
uses primitive row reductions, arithmetic, per-head matmuls and a sum of
projected heads. Eight sinks per batch compare Q/K after RoPE, V, probabilities,
attention output, post-norm, MLP and final output. Success requires a successful
functional simulation, finite outputs, and `atol=2e-5, rtol=2e-4` at every sink.
Reports contain configuration, shapes, deviations, source/binary/graph hashes,
and errors. Old outputs are removed before each run to prevent stale passes.

`test_layer.py` covers default shapes, context growth, invalid configurations,
explicit dtype rejection, and numerical cases `(B,C,D) = (1,0,1), (2,3,4),
(1,11,16), (2,7,3)`. They exercise GQA, MQA and ordinary multi-head attention,
changed head dimension, theta, epsilon and nonzero position offset.

## Recorded results

All 21 DFlash pytest cases passed (16 configuration checks, four numerical cases,
and one phase-cut check). The combined suite including two Mamba lengths has
23 passing tests.
Separate retained runs in `results.json` both passed all eight sinks:

| Run | B / C / D | Layer parameters | Output max absolute error |
|---|---|---:|---:|
| small_phased | 1 / 5 / 16 | 5,248 | 2.38419e-07 |
| published_width_float32_phased | 1 / 64 / 16 | 100,930,816 | 1.07288e-06 |

Both runs use float32 and synthetic weights. The graph now has explicit phase boundaries, as described below.
Hardware placement and execution have not been validated.

## Phase boundaries for future Elasticy mapping

This remains **one decoder layer**. Group 1 (`attention`) includes draft input
RMSNorm, Q/K/V projections, Q/K head RMSNorm, RoPE, attention, output projection
and the attention residual. Group 2 (`mlp`) includes post-attention RMSNorm,
SiLU-gated MLP and the final residual. `ProgramGraph.phases` records those names;
every operator, including inferred broadcasts, carries its phase's `group_id`.

An explicit Bufferize→Streamify handoff carries only the attention residual
`[B,D,H]`, with payload **B*D*H*4 bytes** in float32. At the published dimensions
with B=1,D=16, that is **163,840 bytes (160 KiB)**. Context, Q/K/V, scores and
weights do not cross the cut. The graph-derived `phase_boundaries` report checks
this accounting and rejects accidental weight crossings or backward edges.
Tests also check batch scaling of this budget.

These are logical boundary bytes, not peak working storage inside attention or
MLP, PMU allocation overhead, or proof that either phase fits an Elasticy fabric.
The single-tile probes use one-axis buffer handoffs that materialize the entire
activation. Their metadata supports later serial phase scheduling; numerical
simulation itself remains a dataflow execution, not a fabric-reconfiguration
simulation. A future tiled lowering must preserve full-activation barriers.

Retained phased artifacts use output directories
`artifacts/dflash-layer/published-c64-d16-phased` and
`artifacts/dflash-layer/small-c5-d16-phased`; pass those via `--out` to reproduce.

Current transposed-GEMM numerical and structural dfsim results, including the
remaining MLP stream mismatch, are recorded in the
[model overview](../new-models/README.md#follow-up-taylor-lowering-and-explicit-transposed-gemms).
## Rolled head schedule

Use `--schedule rolled --dtype float32` to stream heads through shared operators.
Five phases perform input normalization, KV projection, Q projection, attention,
and the MLP. Each KV head is projected once, then replayed for its GQA query
group. Per-head output projections are summed by a streaming `Accum`.
No implicit 16-way GEMM expansion is assumed: multiple GEMMs within a phase
can pipeline, and each GEMM has one explicit lane. Batch instances remain
unrolled. This changes scheduling, not the checkpoint architecture.

For the published dimensions at B=1, C=64, D=16, the graph has **174 nodes**;
all eight float32 numerical comparisons pass, including final output with
maximum absolute error 1.08e-6. Small tests cover C/D pairs (0,1), (5,3),
(9,16), B=2, KV=1 and Q=KV. Increasing heads from Q4/KV2 to Q32/KV8
does not increase graph node count. Tensor storage still grows with head count
and context length. The largest logical cut is **1,056 bf16 16x16 tiles**,
excluding diagnostic stores, weights, and allocator overhead.

Packing, placement and `PackedConfigs.bsv` generation pass for
`designs/monolithic-n4-4x4.json` (physical 4x4, local GRID_N=1).
These are not hardware execution or hardware latency results. Dfsim and
hardware execution status are recorded separately in the new-models report.
The experimental `tensor_parallel` option must remain 1 with this schedule;
the whole-matrix sharding helper does not handle streamed heads.

## Hardware execution

The published rolled layer runs to completion on `monolithic-n4-4x4` under
DAM/Bluesim in **494,259 cycles**, with mock tensor data, 2 read / 1 write
off-chip tiles per cycle, and off-chip-only PMU spilling. It previously
deadlocked at cycle 248,159. The MLP residual (`s.add(residual, mlp)`) forks
from the post-attention norm input. The first MLP output tile depends on the
whole 160-tile hidden row, but the skip branch had only FIFO slack. The residual
is now materialized in a passthrough PMU before the add.

`reproduce_published_elasticy.sh` reruns the compile, numerical check and
hardware run. The STeP graph is deterministic. hwsim packing is not, and this
layer fills the KV-projection phase exactly, so the script uses the committed
placement in `reference/published-residual-pt/` unless `--rerun-pnr` is given.
