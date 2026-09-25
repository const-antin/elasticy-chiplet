# New models expressed in STeP

This branch adds numerical STeP expressions for **Mamba-130M**, **DiT-S/8**, and
one **Qwen3-4B DFlash-b16 decoder layer**. The single-layer Mamba and DFlash
artifacts have explicit `group_id` cutting points for future Elasticy mapping.
No Elasticy placement or hardware execution is claimed.

## Implemented models and validation

| Model | STeP scope | Numerical validation |
|---|---|---|
| Mamba-130M | Full 24-layer, width-768 model, causal convolution, selective recurrence, input embedding and tied LM head; 129,135,360 parameters | Batch 1, 8 tokens, 60 checkpoints pass against independent float64 PyTorch with exactly cast float32 weights |
| Mamba-130M single layer | Input RMSNorm, mixer and residual; 3,771,648 parameters; three explicit phases | Lengths 1 and 8 pass; retained length-8 run passes 13 checkpoints |
| DiT-S/8 | Full 12-layer, width-384, six-head diffusion denoiser and one deterministic DDIM update; 33,142,016 parameters | Two seeds/timesteps, 16 checkpoints per run pass; also passes regression on the extended simulator |
| Qwen3-4B DFlash-b16 single layer | Prepared context + draft input; GQA, Q/K RMSNorm, RoPE, noncausal attention, residuals and gated MLP; 100,930,816 parameters at published dimensions | Small configurations across batches/context/block lengths and published-width float32 run pass; eight checkpoints per batch |

Synthetic weights exercise nontrivial computation. These are architecture-equivalence
checks, not pretrained quality or acceptance-rate evaluations. Numerical
simulation uses float32, with `atol=2e-5, rtol=2e-4`. Mamba uses an independent
float64 reference to avoid accumulated reference-side float32 rounding error.

Native natural `Log` and stable beta=1 `Softplus` were added through the STeP
Python frontend, both protobuf schemas and the Rust simulator. Four Python
operator tests and two Rust integration tests cover numerical edge cases and
metadata. Hardware/BSV lowering for these new functions has not been added.
The existing Rust library-test target fails to compile with 62 legacy test
errors (obsolete Mongo logging and channel/API mismatches); a passing complete
Rust suite is not claimed.

- [Mamba and DiT implementation, results and reproduction](../mamba-dit-semantics/README.md)
- [Parameterized DFlash layer, results and reproduction](../dflash-layer/README.md)
- [Mamba/DiT recorded numerical results](../mamba-dit-semantics/results.json)
- [DFlash recorded numerical results](../dflash-layer/results.json)

## DFlash configuration and sequence lengths

A shared immutable configuration drives both the STeP graph and PyTorch
reference. It exposes batch size, ISL, available context C, block length D,
hidden size, query/KV head counts, head dimension, MLP width, RoPE offset/theta,
RMSNorm epsilon and dtype. It checks dimensions rather than assuming hidden
size equals query-head count times head dimension.

Published defaults are H=2560, Q=32, KV=8, head=128, MLP=9728, D=16,
theta=1,000,000 and epsilon=1e-6. D includes the anchor: 1 anchor + 15 draft
positions. Queries have shape `[B,32,D,128]`; keys/values before GQA replication
have shape `[B,8,C+D,128]`. **D queries attend to C+D keys/values.** ISL is the
original prompt length; C initially equals ISL and grows during generation.
The context input is already fused/normalized by the outer draft model.

The checkpoint's dtype is bfloat16. The simulator currently supports float32
numerics only: it explicitly rejects bfloat16/float16 simulation instead of
silently casting. Use `--dtype float32` for the published-size architecture
check. Architecture/block changes are allowed experiments and are recorded
separately from the published trained configuration. Runtime workload settings
such as B, C and ISL are not checkpoint architecture changes.

## Phase boundaries in 16x16 bf16 tiles

Each tile contains 256 bf16 values. Counts below tile each tensor independently;
an 8-token Mamba sequence therefore occupies a padded 16-row tile. No packing
of different sequences into the same tile is assumed.

| Layer and cut | Live values | Batch 1 tiles | Batch 16 tiles |
|---|---|---:|---:|
| Mamba input/conv/delta -> selective recurrence | residual `[L,768]`, u/z/delta each `[L,1536]`; L=8 | 336 | 5,376 |
| Mamba selective recurrence -> output/residual | residual `[L,768]`, y `[L,1536]`; L=8 | 144 | 2,304 |
| DFlash attention/residual -> MLP | residual `[B,D,2560]`; D=16 | 160 | 2,560 |

These are **future bf16 tiled-storage estimates**, not the byte counts in the
float32 simulation report. `phase_support.py` audits the actual graph's logical
float32 crossing payloads: 168/72 KiB for single-sequence Mamba and 160 KiB for
single-batch DFlash. Conversion to bf16 halves element storage, but padding
Mamba from 8 to 16 rows doubles its tiled storage again.

All crossing edges are explicit producer-side Bufferize -> consumer-side
Streamify handoffs. Phase names are serialized in `ProgramGraph.phases`.
Weights/constants are loaded in their consuming phase. The graph audit rejects
backward dependencies, undeclared groups and accidental non-buffer crossings.
Expanded state, attention scores and other local intermediates are not carried
across cuts. The budgets include Mamba's residual bypass.

Counts exclude working storage inside a phase, physical allocation granularity,
ports, weights and diagnostic outputs written off chip. At 1,024 such tiles per
PMU, the batch-16 Mamba first cut needs at least **6 PMUs by capacity**, not five.
Packing two 8-token sequences into tile rows could halve Mamba's counts, but
that transformation has not been implemented or numerically validated.

## Expected performance under an ideal roofline

**Illustrative lower bounds: about 17,235 cycles per Mamba layer and 478,720
cycles per DFlash layer**, under the assumptions below. These are analytical
architecture estimates, **not measured latency of the emitted STeP graphs**.
The batch-16 case has not been numerically simulated.

Assumed fabric and workload:

- Aggregate fabric read bandwidth: **2 bf16 tiles/cycle**.
- Aggregate write bandwidth: **1 bf16 tile/cycle**, independent of reads.
- **16 GEMM units**, each issuing one 16x16x16 GEMM/cycle: 65,536 MACs/cycle.
- Batch 16. Mamba L=8, padded independently to 16 rows for batched projections.
  Its per-token B/C projections retain their one-row-to-16-row padding.
- DFlash C=64, D=16, published architecture. It projects all C+D context/block
  rows for K/V; no persistent KV cache or incremental context reuse is assumed.
- Every weight is read once per layer; local operand reuse/multicast supplies
  subsequent uses without more counted fabric reads. This is an optimistic
  assumption, **not a demonstrated capacity/port-compatible reuse schedule**.
- Phase outputs are written and reread, including the Mamba residual carried
  through recurrence. Compute, reads and writes overlap within each phase;
  successive phases do not overlap. Reconfiguration/startup costs are zero.
- Short vectors/kernel parameters are counted as compact payload, not separately
  padded 16x16 matrices. Their actual tiled layout can add traffic.

For an MxK by KxN matmul, the issued tile GEMM count is
`ceil(M/16) * ceil(K/16) * ceil(N/16)`. Apply batch multiplicity where relevant.
For each phase:

```
GEMM_cycles  = ceil(issued_tile_GEMMs / 16)
read_cycles  = ceil((weight_tiles + input_tiles) / 2)
write_cycles = output_tiles
phase_floor  = max(GEMM_cycles, read_cycles, write_cycles)
layer_floor  = sum(phase_floor)
```

The minimum traffic accounting used for the estimate is:

| Phase | Issued tile GEMMs | Weight tiles | Input tiles | Output tiles |
|---|---:|---:|---:|---:|
| Mamba input/conv/delta | 156,672 | 9,831 | 768 | 5,376 |
| Mamba selective recurrence | 24,576 | 294 | 5,376 | 2,304 |
| Mamba output/residual | 73,728 | 4,608 | 2,304 | 768 |
| DFlash attention | 2,990,080 | 102,411 | 12,800 | 2,560 |
| DFlash MLP | 4,669,440 | 291,850 | 2,560 | 2,560 |

This yields:

| Phase | GEMM cycles | Read cycles | Write cycles | Phase floor |
|---|---:|---:|---:|---:|
| Mamba input/conv/delta | 9,792 | 5,300 | 5,376 | **9,792** |
| Mamba selective recurrence | 1,536 | 2,835 | 2,304 | **2,835** |
| Mamba output/residual | 4,608 | 3,456 | 768 | **4,608** |
| **Mamba total** | | | | **17,235** |
| DFlash attention | 186,880 | 57,606 | 2,560 | **186,880** |
| DFlash MLP | 291,840 | 147,205 | 2,560 | **291,840** |
| **DFlash total** | | | | **478,720** |

Mamba's first phase counts the input, low-rank delta and delta-expansion GEMMs;
its recurrence phase counts the B/C projections, not state-update arithmetic.
DFlash counts Q/K/V/output projections, both QK/AV matmuls, and three MLP
projections. All norms, nonlinearities, softmax, RoPE, convolution and recurrent
state arithmetic require execution resources whose throughput was not supplied.
Those costs, recurrence dependencies and finite buffering can increase latency.

The semantic probes also express layout operations using selection/scatter and
signed-permutation matmuls. These are **excluded** from the architecture roofline
and must be replaced by suitable layout/elementwise lowering; directly executing
all of those as general GEMMs would invalidate the estimate. Full matrices are
currently single STeP tiles, not an already lowered 16x16 hardware program.

### Roofline position (ideal local reuse)

The horizontal axis is issued tile GEMMs per tile read. The read-bandwidth roof
is `2 * intensity`, and the compute roof is 16 tile GEMMs/cycle, meeting at an
intensity of 8. The separate write roof is nonlimiting for the listed phases.

```
Tile GEMMs/cycle
16 |                +--------------------Q---------- compute ceiling
   |               /      M
12 |            /
   |         R
 8 |        /
   |      /
 4 |    /
   |  /
 0 +------------------------------------------------>
   0        4       8       12      16      20
                  Tile GEMMs per tile read
```

| Point | Intensity | Effective tile GEMMs/cycle |
|---|---:|---:|
| M: whole Mamba layer | 254,976 / 23,181 = 11.00 | 254,976 / 17,235 = **14.79** |
| R: Mamba recurrence phase | 24,576 / 5,670 = 4.33 | 24,576 / 2,835 = **8.67** |
| Q: whole DFlash layer | 7,659,520 / 409,621 = 18.70 | **16.00** |

Mamba's aggregate point sits below its apparent whole-layer roof because the
read-bound recurrence phase executes separately; unused GEMM capacity cannot
be transferred to another phase. Padded issued GEMMs are counted even when
some lanes do no useful model arithmetic.

**Without local operand reuse or multicast**, each GEMM needs two fresh tile
reads. Two reads/cycle then sustain only **one tile GEMM/cycle**, regardless of
the 16 available units. The optimistic compute-operand read floors alone become
254,976 cycles for Mamba and 7,659,520 cycles for DFlash, before extra traffic,
non-GEMM work or partial-sum spills. Do not use the ideal-reuse numbers if the
stated bandwidth is at an interface where those operand rereads are unavoidable.

Fresh pre-commit validation: **27 Python tests and two Rust integration tests pass**.
The existing full Rust library-test compile failure described above remains.

## Build and reproduce

From the repository root, using Python 3.11, PyTorch, NumPy, pytest, protoc and
Rust dependencies compatible with the checked-out repositories:

```bash
bash investigations/mamba-dit-semantics/build_simulator.sh
export PYTHONPATH="$PWD/artifacts/step-perf-softplus/python:$PWD/step_tl/src:$PWD/step_tl/src/proto"

python3.11 -m pytest investigations/dflash-layer \
  investigations/mamba-dit-semantics/test_mamba_layer.py \
  step_tl/tests/test_log_softplus.py -q

python3.11 investigations/mamba-dit-semantics/mamba_layer.py
python3.11 investigations/dflash-layer/validate.py --dtype float32 \
  --out artifacts/dflash-layer/published-c64-d16-phased

# Full-model numerical evidence (not multi-layer Elasticy mapping):
python3.11 investigations/mamba-dit-semantics/mamba.py
python3.11 investigations/mamba-dit-semantics/probe.py
```

The build helper uses cached Cargo dependencies (`--offline`) and disables
optimization only for symbolica to avoid a rustc 1.92 compiler ICE observed on
this machine. Large `.pb`/`.npy` artifacts and machine-specific binaries are
regenerated locally; compact numerical results and source files are committed.

This work preserves the simulator/IR revisions already checked out when the
operator work began: step-perf `de97bd0`, frontend IR `3ec6563`, and simulator IR
`1130120`. The new dependency commits extend those versions. They differed
from the original parent repository's recorded pointers, so the parent pin
updates also capture that pre-existing dependency selection. Unrelated working
tree edits in designs, Elasticy and hwsim are not part of this feature commit.
