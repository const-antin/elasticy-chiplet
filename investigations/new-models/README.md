# New models expressed in STeP

This branch adds numerical STeP expressions for **Mamba-130M**, **DiT-S/8**, and
one **Qwen3-4B DFlash-b16 decoder layer**. The single-layer Mamba and DFlash
artifacts have explicit `group_id` cutting points for future Elasticy mapping.
Rolled single-layer Mamba and DFlash now pass Elasticy placement and code
generation on the monolithic 4x4/local GRID_N=1 design; hardware execution
is tracked separately below. Earlier unrolled results remain historical.

## Latest recovery runs (2026-09-27)

The neighbor-enabled scalar-width-1, 16×16-tile hardware simulations complete for
both selected larger single-layer models: **Mamba 14,061 execution cycles** and
**DFlash 390,310 execution cycles**. Native floating-point validation and strict
DFSIM pass separately. Hardware runs use mock tensor payloads and real control
traffic, so they establish completion/timing rather than floating-point hardware
accuracy. Mamba retains four state shards and six phases; its branch FIFO and
one boundary buffer placed in a spare MMU remove the reconvergence stall.

See [reproduction commands and pinned snapshots](selected-models/README.md),
[roofline accounting](reports/final-hardware-roofline.md),
[recovery status](reports/model-recovery-status.md), and
[Mamba hardware evidence](reports/mamba-reconvergence-hardware.md).
The included compile-time changes measured a 4.20× cold build improvement for
one representative node, with matching schedules and four fixture traces;
[scope and evidence](../compile-time-experiments/hardware-profiling/WHOLE-NODE-RESULTS.md).
These model timing runs used the original cached hardware, not the optimized
hardware build. The measurements below are historical smaller-model results.

## Current main-based hardware validation

The isolated branch `feature/new-models-main` starts at `origin/main` commit
`72a99090`. The following six recorded runs pass native numerical comparison,
strict debug dfsim, placement/code generation, and actual Elasticy termination
on the monolithic 4x4 fabric with local GRID_N=1. All use batch 1 and 16 draft
or sequence positions. These are experimental reduced architectures.

| Model | Size | Main dimensions | Dfsim cycles | Elasticy execution cycles |
|---|---|---|---:|---:|
| Mamba | tiny | H16, inner32, state16, delta-rank16 | 329 | 3,525 |
| Mamba | small | H32, inner64, state16, delta-rank16 | 542 | 3,368 |
| Mamba | medium | H128, inner256, state16, delta-rank16 | 1,829 | 3,879 |
| DFlash | tiny | H32, Q2/KV1, head16, MLP64, C16 | 260 | 2,858 |
| DFlash | small | H64, Q4/KV2, head16, MLP128, C32 | 439 | 2,882 |
| DFlash | medium | H256, Q8/KV2, head32, MLP512, C64 | 2,925 | 4,436 |

Evidence, graph/source hashes, numerical checkpoints, and complete hardware
reports are in [main-validation-results.json](main-validation-results.json).
These measurements precede the published-size reconvergence-buffer changes;
they are retained as versioned evidence, not measurements of every later edit.
Hardware uses mock tensor payloads and real shape/control/address traffic.
Numerical correctness comes from the separate float32 native simulation.
Execution cycles exclude initial programming and the final quiet suffix.

The runtime uses one **fabric-wide external-memory** pool: 2 read tiles/cycle,
1 write tile/cycle. A tile is 16x16xbf16. Diagnostic outputs are included in both
these measured cycles and their graph-derived roofline work counts.

For independent read/write ports, define `E = max(read_tiles, 2*write_tiles)`
and intensity `I = tile_GEMMs/E`. The aggregate roof is `min(16, 2*I)` tile
GEMMs/cycle; its ridge is I=8. Read/write counts are minimum graph source/sink
traffic assuming on-chip reuse, not measured PMU spill traffic.

| Point | I | Measured tile GEMMs/cycle | Aggregate roof | Sum of phase floors (cycles) |
|---|---:|---:|---:|---:|
| m = Mamba tiny | 1.932 | 0.080 | 3.863 | 83 |
| n = Mamba small | 1.973 | 0.171 | 3.945 | 170 |
| M = Mamba medium | 2.219 | 0.668 | 4.438 | 818 |
| d = DFlash tiny | 1.097 | 0.024 | 2.194 | 35 |
| e = DFlash small | 1.454 | 0.098 | 2.907 | 105 |
| D = DFlash medium | 1.398 | 0.748 | 2.797 | 1,187 |

```text
 tile GEMMs/cycle (log y; schematic)
16.0 |                                      /------------ compute roof
 8.0 |                         /           /
 4.0 |             /----------/
 2.0 | /----------/     external-memory roof = 2 I
 1.0 |
 0.7 |     D          M
 0.2 |             n
 0.1 |      e      m
0.024| d
     +--------------------------------------------------> I
       1     1.5   2   2.5          4          8       12
```

The points are far below the roof: small programs pay phase/control/startup
costs and have recurrence, routing, and non-GEMM dependencies. A slightly larger
program can finish sooner because placement and scheduling change. This is a
first measured baseline, not a claim of roofline efficiency or implicit 16-way
GEMM parallelism.

Published-dimension numerical checks and hardware runs now reproduce on the
integrated main-based branch. The saved Mamba and DFlash placements complete
in 41,429 and 472,803 execution cycles, respectively, with all 16 nodes done.
The original hardware graphs stalled on wide
reconvergent paths. Explicit fast-path PMU buffers address the RMSNorm row
reduction, and Mamba's B/C projections run beside delta and cross the existing
cut as two small tensors. The recurrence remains one Scan body and the layer
remains five phases. The integrated hardware runs are documented in the
[root reproduction guide](../../new-models.md); failed or unfinished runs are
not cycle measurements. The historical sections below describe earlier
versions and must not override this status.

Stale task-owned caches and regenerable tensor sidecars were removed after the
main port, reclaiming about 7.76 GiB of logical file data including later failed-run payloads. The audit is recorded in
[cleanup-record.json](cleanup-record.json); unrelated worktrees were untouched.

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
metadata. Softplus now lowers through the quadratic Taylor pass; hardware Log remains unsupported.
The main-based Rust library test target compiles; selected lowering/runtime
regressions pass. A passing complete Rust suite is not claimed.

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

## Follow-up: Taylor lowering and explicit transposed GEMMs

hwsim recognizes wire field 33 as `Softplus` and downtiles it as an elementwise
operation. `ExpToTaylorPass` now lowers it to `ln(2) + x/2 + x²/8`, implemented
as `x * (0.125*x + 0.5) + ln(2)`. The rewrite preserves tile shape, phase metadata
and external channels. This approximation is local to zero: it is not accurate
Softplus over the full input range. Native STeP numerical simulation continues
to use exact, stable Softplus; its passing results do not validate Taylor-lowered
model accuracy. Raw Softplus has a structural dfsim identity stub and is rejected
by hardware opcode generation if it survives lowering.

Both single-layer builders now use explicit `A @ Bᵀ` GEMMs throughout, avoiding
the weak `PushTranspose` traversal through elementwise operations. Mamba keeps
u/z/delta transposed at the first phase cut and forms its recurrence outer product
with a GEMM instead of a two-axis elementwise broadcast. DFlash projects and
concatenates K/V in transposed layout. Real elementwise operations remain.
The cut storage budgets are unchanged; additional layout GEMMs remain excluded
from the ideal roofline estimates above.

Validation:

- Five Rust Softplus tests pass: wire format, Taylor graph/polynomial/metadata,
  parser-to-downtiler-to-Taylor-to-dfsim, and rejection of raw hardware opcodes.
  The 32x48 test produces six 16x16 tiles with `(st,t_st)` tags
  `(0,2),(0,2),(1,2),(0,2),(0,2),(4,2)`, then one `End`.
- All 25 Python layer tests pass, including numerical checks at multiple lengths
  and assertions that every GEMM uses a transposed RHS.
- Representative numerical simulation passes for Mamba L=16 (21 checkpoints)
  and published-width DFlash B=1, C=64, D=16 (8 checkpoints), using float32
  synthetic weights. Compact results are in `transposed-gemm-results.json`.
- Mamba L=16 completes `pnr --dfsim-only` (reported 10,729 simulator cycles).
  This is structural execution, not a hardware performance measurement or
  numerical validation of the Taylor approximation. Default L=8 still needs
  buffer padding for the downtiler's 1-or-multiple-of-16 requirement.
- Published-width DFlash now completes dfsim after widening repeat counts and
  counters to `u16` (reported 205,366 simulator cycles). The previous failure
  was `608 as u8 == 96`: the MLP activation replay ended before its weight
  stream. Mamba L=16 also still completes after this change.
  At ISL=context=2,048 (B=1, D=16), DFlash completes in 547,075 dfsim cycles,
  about 2.66x the C=64 run. This larger-context run checks structural flow only.
- The width change covers dfsim standalone and internal PMU replay, graph
  folding/codegen, the Rust Elasticy model, and BSV standalone/unified meta
  units and PMU replay. Counts beyond 65,535 are rejected at conversion.
  Existing packed configuration images must be regenerated for the wider fields.


Reproduce the representative probes:

```bash
cargo test --manifest-path hwsim/Cargo.toml --offline --release --test softplus
PYTHONPATH=artifacts/step-perf-softplus/python python3.11 \
  investigations/mamba-dit-semantics/mamba_layer.py --length 16 \
  --out artifacts/mamba-dit-semantics/mamba-layer-tgemm-l16
PYTHONPATH=artifacts/step-perf-softplus/python python3.11 \
  investigations/dflash-layer/validate.py --dtype float32 \
  --out artifacts/dflash-layer/published-c64-d16-tgemm
HWSIM_DF_SIM_TIMEOUT_SECS=30 hwsim/target/release/pnr --dfsim-only \
  --pb artifacts/mamba-dit-semantics/mamba-layer-tgemm-l16/mamba_layer.pb \
  --out-dir artifacts/new-models-dfsim/mamba-tgemm-l16
HWSIM_DF_SIM_TIMEOUT_SECS=30 hwsim/target/release/pnr --dfsim-only \
  --pb artifacts/dflash-layer/published-c64-d16-tgemm/layer.pb \
  --out-dir artifacts/new-models-dfsim/dflash-tgemm
```

Repeat-width checks:

```bash
cargo test --manifest-path hwsim/Cargo.toml --offline --release --test repeat_width
cargo test --manifest-path hwsim/Cargo.toml --offline --release --lib repeat -- --test-threads=1
make -C elasticy TOPFILE=test/SCU/Operators/RepeatWidthTest.bsv TOPMODULE=mkRepeatWidthTest b_all
make -C elasticy TOPFILE=test/SCU/Operators/UnifiedRepeatWidthTest.bsv TOPMODULE=mkUnifiedRepeatWidthTest b_all
make -C elasticy TOPFILE=test/PMURepeatCorrectnessTest.bsv TOPMODULE=mkPMURepeatCorrectnessTest BSC_DEFS='-D TEST_REPEAT_COUNT=608' b_all
```

Two new Rust tests pass (counts 1, 255, 256, 608 and 65,535); the existing repeat
subset has 17 passes and one previously ignored nonquiescing test. Standalone
and unified BSV meta-unit tests each emit 608 tiles followed by `End`.
The full BSV PMU test also passes: 608 replays of 8 tiles produce 4,864 tiles
with zero value mismatches. Five folding integration tests pass, including
external/internal replay equivalence at 256 and 608 repeats.

Current dfsim results: [dfsim-u16-results.json](dfsim-u16-results.json).
Local audit logs: `artifacts/new-models-dfsim/{mamba,dflash}-u16-dfsim.log`.
The older `*-tgemm-dfsim.log` files retain the pre-fix failure evidence.
Elasticy placement and serial phase reconfiguration are not validated.


### Larger context and batching

For ISL=context=2,048 and D=16, the same ideal fixed-fabric roofline assumptions
above give 320,373 cycles at B=1 and 3,081,728 cycles at B=16 (~9.62x latency
for 16x work). B=16 attention issues 44,638,208 tile GEMMs and MLP issues
4,669,440; both phases are compute bound. B=1 MLP remains weight-read bound,
so weight sharing amortizes its cost at B=16. This excludes layout GEMMs,
non-GEMM arithmetic and capacity/scheduling constraints as before. It is not
a batch-16 dfsim result. Dfsim's concurrent graph execution does not enforce
the assumed 16-unit fabric, so its measured cycle counts cannot be scaled
as hardware latency.


### Explicit sharding experiment and Mamba placement

`--tensor-parallel` is an opt-in graph-construction setting (default 1).
The experimental stream helper creates explicit K-shard GEMM nodes with
`parallel_factor=1` and a balanced reduction tree. A 16-lane runtime-input
numerical probe passes; the full Python layer regression also passes.
Hardware lowering of that probe does **not** yet pass dfsim: the multi-row
RHS column-retiling path emits no rank-2 shard boundaries, so the lowered
partition routes data into its first output and GEMM streams desynchronize.
It is not a validated spatial hardware mapping and remains disabled by default.
Mamba does not use this rewrite for the placement attempt below.

The existing validated Mamba B=1, L=16 graph was attempted on
`designs/monolithic-n4-4x4.json` (non-chiplet, 4x4 nodes, local GRID_N=1;
16 MMUs, 36 PMUs and 16 CUs). Packing with seed 42 and 20,000 proposals
failed: 554 groups, resource overflow 391. No placement/configuration or
Elasticy execution was produced. Independently of search budget, the recurrence
phase contains **129 GEMM nodes**, versus 16 MMUs on the fabric; the other
phases contain 11 and 1. Its 16 token steps are statically unrolled into one
phase. This graph does not fit as declared. It needs temporal reuse (a loop
or more sequential phases), with fresh boundary/liveness accounting, before
its layer can be mapped. Weight-bandwidth dominance does not eliminate this
spatial operator-count constraint.

Local evidence: `artifacts/new-models-elasticy/mamba-l16-monolithic-4x4/`
and `artifacts/new-models-dfsim/tp16-gemm/`.

### Rolled schedules (supersede the unrolled placement failure)

Both layers have a five-phase schedule that passes native float32 numerical
simulation and monolithic 4x4/local GRID_N=1 packing, placement, and BSV config
generation. Details and per-phase resource counts are in `rolled-results.json`.

| Layer / configuration | STeP nodes | Largest logical cut (bf16 tiles) | Dfsim |
|---|---:|---:|---|
| Mamba B1 L16, `--schedule scan` | 140 | 336 | 15,213 cycles, passes |
| DFlash B1 C64 D16, `--schedule rolled` | 174 | 1,056 | 180s timeout; deferred pending tiny checks |

Mamba reuses Flash Decode's multiply/add feedback Scan. DFlash streams heads
through shared projection/attention operators, replays each KV head for GQA,
and accumulates projected head outputs. Batch remains explicit in DFlash.
The operator counts are independent of token count (Mamba) or head count
(DFlash); tensor storage still grows. These schedules use several pipelined
single-lane GEMMs, not hidden 16-way lowering. The earlier roofline estimates
are ideal compute/bandwidth bounds, not measured latency for these schedules.
Configuration generation is not evidence that hardware execution drains.

### Tiny hardware-first validation

Performance tuning is deferred until small programs terminate on Elasticy.
These are synthetic reduced architectures, not published checkpoint dimensions.

The table and failure diagnosis below record the previous-base runs. The work
is now on `feature/new-models-main`, based on `origin/main` at `72a99090`.
Fresh validation is tracked in `main-port-validation.json`; previous results
are not treated as proof that the main-based hardware terminates.

| Model | Tiny dimensions | Native numerical | Dfsim | Placement / BSV generation |
|---|---|---|---:|---|
| Mamba | B1, L16, hidden16, inner32, state16, delta-rank16 | Pass | 352 cycles | Pass |
| DFlash | B1, C16, D16, hidden32, Q2/KV1, head16, MLP64 | Pass | 254 cycles | Pass |

The shared hardware build and ABI checks completed. Both tiny programs still
fail the hardware termination gate: the latest diagnostic runs reached 10k
cycles without draining. Larger ladder runs remain gated. Logs point to a
configuration-completion race: an IO group reconfigures while old metadata is
still in its pipeline. All four group types now wait for their internal pipeline
FIFOs to empty before retiring a configuration. A focused BSV regression failed
before this fix and passes after it; hardware models are rebuilding for the retry.
This is not yet a passing full-layer hardware result.

Focused completion regression (require the PASS marker because this Bluesim
harness can return zero after `$fatal`):

```bash
make -C elasticy TOPFILE=test/SCU/Groups/IOCompletionDrainTest.bsv TOPMODULE=mkIOCompletionDrainTest B_SIM_BUILD_DIR=build/io-drain-small BSC_COMP_FLAGS='-cpp -aggressive-conditions -no-warn-action-shadowing -D ADDRESS_STREAM_EXTERNAL_MEMORY -D SIM_SCALAR_BITS=1 -D CHIPLET_SYSTEM -D CHIPLET_STREAM_SLOTS=4' NPROC=10 b_all > /tmp/io-drain-test.log 2>&1
rg '^PASS IO retains configuration under output backpressure$' /tmp/io-drain-test.log
```


Hardware checks use `DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1`: real
address/control traffic with mock payloads. Native STeP simulation supplies
numerical evidence. The native float32 word files are not directly compatible
with the hardware address engine’s packed memory-word format.

Packed code generation now avoids unsigned underflow for rank-zero Flatten.
Downtiling replays entire rows for row broadcasts and preserves the logical
axis introduced by RepeatStatic(1). Both tiny graphs pass debug dfsim assertions
before Taylor expansion (Mamba 313 cycles, DFlash 253); the table above reports
the complete release lowering pipeline, including Taylor expansion.
Evidence is in `tiny-validation-results.json`. Run the native checks with:

```bash
PYTHONPATH=artifacts/step-perf-softplus/python python3.11 investigations/mamba-dit-semantics/mamba_layer.py --schedule scan --length 16 --hidden-size 16 --inner-size 32 --state-size 16 --dt-rank 16 --out artifacts/mamba-dit-semantics/mamba-tiny-scan
PYTHONPATH=artifacts/step-perf-softplus/python python3.11 investigations/dflash-layer/validate.py --schedule rolled --dtype float32 --hidden-size 32 --query-heads 2 --kv-heads 1 --head-dim 16 --intermediate-size 64 --isl 16 --block-length 16 --out artifacts/dflash-layer/tiny-rolled
```

`tiny_roofline.py` derives physical tile work and traffic from the graph.
At 16 tile GEMMs/cycle, 2 tiles read/cycle and 1 tile written/cycle:
the bandwidth boundary here is external source/sink traffic, assuming
unconstrained on-chip reuse. This does not model aggregate PMU traffic.
The main-based worktree includes the shared `OFFCHIP_EXTERNAL_POOL` for
monolithic designs, with default fabric-wide refill rates of 2 reads and
1 write per cycle. Actual run configuration and grant counters must be checked
before presenting measured cycles as a bandwidth-matched roofline benchmark.

| Model | Tile GEMMs | Read tiles | Output tiles | GEMMs/read tile | Ideal cycles |
|---|---:|---:|---:|---:|---:|
| Tiny Mamba | 278 | 70 | 1 | 3.97 | 35 |
| Tiny DFlash | 64 | 62 | 2 | 1.03 | 31 |

Both ideal points lie on the read roof, left of the ridge at 8 GEMMs/read tile.
The table gives continuous bounds; rounding each phase to whole cycles gives
36 cycles for tiny Mamba and 31 for tiny DFlash.
These counts include padded/layout GEMMs but exclude diagnostic-only branches.
Counting diagnostic branches gives bounds of 83 and 35 cycles respectively
when summing phase bounds (`tiny-roofline.json` contains both). All bounds
ignore non-GEMM throughput, dependencies, configuration, startup, and routing;
they are not predicted or measured hardware latency.

The gated progression is recorded in `validation-ladder.json`: tiny, small,
medium, then published dimensions. Each exploratory hardware run has a 100k
cycle cap. A timeout is a failed gate, not a performance result; diagnose or
shrink it before proceeding. Only compare measured roofline utilization after
completion, and distinguish diagnostic traffic and startup from layer work.
Published-size validation follows the smaller passing runs and can require a
larger cycle budget. Numerical correctness is checked in native simulation;
dfsim and Elasticy check the lowered graph's structure and termination.
