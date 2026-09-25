# Mamba / diffusion STeP feasibility probe

This is an exploratory model-expression experiment. The follow-up authorized
native `Log` and stable beta=1 `Softplus` operators in the Python frontend,
protobuf schemas, and Rust numerical simulator. Unrelated workspace changes
are left intact.

## Result

**DiT-S/8 and Mamba-130M pass numerical functional simulation.** Recorded results are in
[`results.json`](results.json); the executable experiment is [`probe.py`](probe.py).

| Seed | Timestep | Class | Checked sinks | Denoiser max absolute error | DDIM max absolute error |
|---|---|---|---|---|---|
| 42 | 137 | 7 | 16/16 pass | 1.54972e-6 | 4.76837e-7 |
| 7 | 999 | 1000 (unconditional) | 16/16 pass | 1.31130e-6 | 4.76837e-7 |

Both runs execute the complete connected 2,811-node graph in `step_perf` with
numerical computation enabled. The reference model has the full DiT-S/8 width
and depth, not a reduced block standing in for a full model.

## Selected models

- **Mamba-130M**: `state-spaces/mamba-130m`, 24 layers, model width 768,
  inner width 1536, state size 16, convolution width 4.
- **DiT-S/8**: full 12-layer diffusion transformer, width 384, six heads,
  MLP width 1536, 8x8 patches, 32x32 four-channel latent input, 1001-entry
  class embedding, eight-channel output (noise and variance). The probe has
  **33,142,016 trainable parameters**, below 1B. Fixed positional encodings are
  not included in the trainable parameter count.

Sources:

- [Mamba model configuration](https://huggingface.co/state-spaces/mamba-130m/blob/main/config.json)
- [Mamba reference implementation](https://github.com/state-spaces/mamba/blob/main/mamba_ssm/modules/mamba_simple.py)
- [DiT reference architecture and configurations](https://github.com/facebookresearch/DiT/blob/main/models.py)

## Mamba expression and validation

`mamba.py` expresses all 24 layers of Mamba-130M, including input embedding,
causal depthwise convolution, SiLU, delta projection and native Softplus,
selective state recurrence, output projection, residuals, RMSNorm and tied LM
head. There are 129,135,360 synthetic trainable parameters. Batch is one and
the validation sequence has eight tokens; recurrence steps are statically
unrolled with native Mul/Add. No input-dependent neural computation is done
on the host. Scan can also express the affine recurrence; this probe uses
unrolling to make intermediate state checks explicit.

All **60 sinks pass**, including eight first-layer states, every layer's output
and final state, final normalization and full-vocabulary logits. The reference
uses independent PyTorch convolution, RMSNorm, linear layers and recurrence,
evaluated in float64 using exactly the float32 weights supplied to STeP.
This avoids accumulating reference-side float32 error over 24 layers. The
original tolerance remains `atol=2e-5, rtol=2e-4`; maximum logit error is
2.35862e-5 (relative tolerance also applies). A separate float64 diagnostic
showed STeP closer to float64 than the original float32 reference.

Native operator verification: four Python tests and two Rust integration tests
pass, including infinities, NaNs, tiny softplus tails and padding metadata.
The existing Rust library-test target does not compile: 62 errors in legacy
tests include obsolete Mongo logging imports and channel/API type mismatches.
Consequently a passing full Rust suite is not claimed. No hardware/BSV lowering
for these new operators has been added.

Build the local extension and run from the repository root:

```bash
bash investigations/mamba-dit-semantics/build_simulator.sh
PYTHONPATH=artifacts/step-perf-softplus/python \
  python3.11 investigations/mamba-dit-semantics/mamba.py
PYTHONPATH=artifacts/step-perf-softplus/python:step_tl/src:step_tl/src/proto \
  python3.11 -m pytest step_tl/tests/test_log_softplus.py -q
```

The build disables optimization only for the existing symbolica dependency to
avoid a rustc 1.92 compiler ICE on this machine. DiT's 16-sink regression also
passes against the newly built simulator. Results and binary hashes are in
`results.json` and `artifacts/mamba-dit-semantics/mamba-seed42/results.json`.

## DiT expression and numerical validation

`probe.py` builds one connected STeP graph covering input projection, timestep
MLP, class conditioning, all 12 transformer blocks, final projection, and one
deterministic **DDIM eta=0 update** from timestep `t` to `t-1`. The variance
channels are verified as denoiser outputs but are not used by deterministic DDIM.

| Model operation | Existing STeP expression |
|---|---|
| Linear / patch projection | `BinaryMap(Matmul)` + bias `Add` |
| Layer normalization | row sum, subtraction, square, row sum, `Rsqrt`, multiplication |
| Six-head attention | per-head Q/K/V projections, QK transpose, stable softmax, AV, projected head sum |
| Stable softmax | `RowWiseMax`, `Sub`, `Exp`, `RowWiseSum`, `Div` |
| Adaptive layer normalization | learned SiLU/linear conditioning, scale/shift/gate arithmetic |
| GELU with tanh approximation | `x * sigmoid(2 * sqrt(2/pi) * (x + .044715*x^3))` |
| DDIM update | constant coefficients, `Mul`, `Sub`, `Add` |
| Noise-channel gather / patch permutation | multiplication by a constant selection matrix |

The independent reference uses PyTorch `conv2d`, `layer_norm`,
`scaled_dot_product_attention`, and `gelu(approximate='tanh')`. It does not
evaluate the generated STeP graph to obtain expected outputs. Every block is
checked, along with embeddings, conditioning, the denoiser output, and DDIM.
The comparison requires finite values and `atol=2e-5, rtol=2e-4` at all 16 sinks;
the simulator must also report success. A simulator success flag alone is not
treated as numerical equivalence.

### Scope and assumptions

- Uses reproducible **synthetic nonzero weights**, not a pretrained checkpoint.
  This exercises every branch, unlike DiT's original zeroed output/gate
  initialization. This is a functional architecture test, not image-quality
  validation.
- Batch size one, full model width/depth, 16 spatial tokens, float32 execution,
  `functional_sim=True`, `mock_bf16=False`.
- Each graph is specialized to an integer diffusion timestep and a class label.
  Sine/cosine timestep features and positional encodings are constants. The
  learned timestep MLP and all input-dependent neural computation run in STeP.
  Runtime arbitrary/fractional timestep sine/cosine is **not** implemented.
- Host input patch packing/output unpacking only permute elements. Input patch
  projection is checked against native convolution; output channel/patch
  permutation is exercised by the DDIM comparison against the image-layout
  reference.
- No VAE, classifier-free guidance, training/backward pass, or complete image
  sampling trajectory. DiT is a latent denoiser; one diffusion update is included.
- Full matrices are used as STeP tiles for this semantic probe. Hardware mapping,
  hardware tile limits, and performance are not validated.
- Timing uses large transactions and high dispatch/compute bandwidth to avoid
  spending the experiment on memory-event scheduling. Reported cycles are not
  hardware performance estimates. Numerical operations remain enabled.

## Reproduce

Run from the repository root with a compatible `step_perf` extension:

```bash
python3.11 investigations/mamba-dit-semantics/probe.py
```

The globally installed July `step_perf` extension predates this checkout's
operator schema and panics when loading this graph. The existing September
extension in the local worktree accepts the required operations:

```bash
PYTHONPATH=.worktrees/decode-moe-tp2/.venv/lib/python3.11/site-packages \
  python3.11 investigations/mamba-dit-semantics/probe.py
```

This only selects an existing binary; it does not change that worktree or the
global Python installation. Its exact path and SHA-256 are recorded in the
results. Alternatively build an extension from the compatible current sources.

Outputs default to `artifacts/mamba-dit-semantics/seed42/`:

- `dit_s8.pb`: full executable STeP graph; input/weight `.npy` files accompany it.
- `reference_*.npy`: independent PyTorch outputs.
- `embedding.npy`, `conditioning.npy`, `block00.npy` through `block11.npy`,
  `denoiser.npy`, `ddim.npy`: numerical simulator outputs.
- `results.json`: numerical errors, tolerances, simulator result and provenance.
- `mamba-audit.json`: current supported vocabulary.

Use `--seed`, `--timestep`, `--label`, and `--out` for another input case.

## Single-layer artifact for future Elasticy mapping

Use `mamba_layer.py` for the **single layer** requested for future mapping.
The original `mamba.py` full-model run above remains numerical evidence and
has no phase annotations. The new layer accepts synthetic hidden activations
`[L,768]`, starts with zero recurrent/convolution state, and includes input
RMSNorm, the Mamba mixer and its residual. It excludes embeddings, the final
model norm and the LM head.

```bash
PYTHONPATH=artifacts/step-perf-softplus/python \
  python3.11 investigations/mamba-dit-semantics/mamba_layer.py --length 8
PYTHONPATH=artifacts/step-perf-softplus/python \
  python3.11 -m pytest investigations/mamba-dit-semantics/test_mamba_layer.py -q
```

The serialized `mamba_layer.pb` declares three named phases and every operator
has a nonzero `group_id`. Explicit producer-side Bufferize and consumer-side
Streamify pairs materialize each crossing. All weights/constants are loaded
in the phase that uses them. The complete cross-phase activation payload is:

| Cut | Live tensors | Float32 bytes, L=8 |
|---|---|---:|
| 1 input/conv/delta → 2 selective recurrence | residual `[L,768]`; u, z, delta each `[1536,L]` | 172,032 (168 KiB) |
| 2 selective recurrence → 3 output/residual | residual `[L,768]`; y `[L,1536]` | 73,728 (72 KiB) |

The residual is explicitly carried through phase 2; it is included in both
budgets. Expanded recurrent states and discretization intermediates stay in
phase 2. Per-token state diagnostics go to off-chip output files in phase 2;
they are not inputs to later phases. No parameter tensor crosses either cut.

`phase_support.py` computes these budgets from actual graph edges and stream
types. It rejects backward edges, undeclared groups and any cross-phase edge
that is not an explicit Bufferize→Streamify handoff. Its report is embedded in
`results.json`. It counts each unique live producer payload once at each cut,
including bypass edges, rather than counting only immediately adjacent edges.

These are **cut payload sizes**, not maximum live storage inside a phase,
physical PMU allocations, or successful Elasticy placement. Full matrices are
still single tiles. Each handoff buffers one stream axis; because all stream
dimensions are one, this stores the entire activation. This also avoids an
existing simulator issue where a singleton multi-axis buffer emits the wrong
stop-token level. A future tiled lowering must preserve the full-activation
barrier and validate stop tokens again.

The transposed-GEMM follow-up also passes structural dfsim at L=16, with
Softplus Taylor lowering; see [current validation](../new-models/README.md#follow-up-taylor-lowering-and-explicit-transposed-gemms).
Elasticy scheduling, placement and capacity remain unvalidated. The phase metadata provides legal candidate
cuts; the numerical simulator does not model serial fabric reconfiguration.

The retained length-8 phased run passes all **13 checkpoints** (u, z, delta,
eight recurrent states, y and output); output max absolute error is
1.33844e-7 against the float64 reference. The layer has 3,771,648 parameters.
Tests also pass at length 1 and check serialized phase IDs/names and exact
cut payloads. Artifacts: `artifacts/mamba-dit-semantics/mamba-layer-phased/`.
## Rolled single-layer Mamba

`mamba_layer.py --schedule scan --length 16` uses the same `Scan(Mul, Add)`
feedback pattern as Flash Decode's `scan_o` in
`step_tl/end_to_end/attention/flashattn.py`. It reuses one token body rather
than emitting one body per token. Five phases cover input projection,
convolution, delta projection, selective recurrence, and output projection.
The earlier `--schedule token` is a separate, unrolled 20-phase fallback at L=16.

At B=1, L=16, the rolled graph has 140 nodes. Native float32 simulation agrees
with PyTorch for every state, prior state, and final output; regression tests
also cover L=1 and L=3. Dfsim completes in **15,213 cycles**. Packing, placement,
and `PackedConfigs.bsv` generation pass for `designs/monolithic-n4-4x4.json`
(physical 4x4, local GRID_N=1). These checks alone do not establish hardware
execution or a hardware latency. Hardware execution is tracked separately.

The largest logical phase cut is **336 bf16 tiles** (16x16 elements each);
the recurrent state itself is **96 tiles**. This excludes diagnostic outputs,
weights and allocator overhead. Graph node count is independent of L, but
activation storage grows with L and selector/scatter constants grow as L².
The shared recurrence GEMMs use one lane and bypass the experimental
`tensor_parallel_gemms` reporting helper; that list is not exhaustive here.

Preserving `st_from_input=0` on the state-times-C join is necessary: the scan
supplies physical tile boundaries, while broadcast C supplies logical ones.
Without this, dfsim's subsequent row reduction incorrectly reduces 96 row
tiles into one and desynchronizes the skip connection.
