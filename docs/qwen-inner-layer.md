# Qwen1.5-MoE inner-layer schedules

Both `dynamic_combined_elasticy` and `dynamic_combined_elasticy_fa` execute one
decode step of an inner decoder layer, including attention, routed MoE, the
gated shared expert, and both residual additions. The former uses a two-pass
softmax; the latter uses the online softmax recurrence (one decode chunk).

## Model and weights

The non-tiny model is **Qwen/Qwen1.5-MoE-A2.7B**, pinned to revision
`1a758c50ecb6350748b9ce0a99d2352fd9fc11c9`. It is not a dense Qwen 1.5B model.

| Parameter | Non-tiny | Tiny fixture |
| --- | ---: | ---: |
| Hidden width | 2048 | 128 |
| Attention / KV heads | 16 / 16 | 8 / 8 |
| Head width | 128 | 16 |
| Routed experts / selected experts | 60 / 4 | 60 / 4 |
| Expert intermediate width | 1408 | 128 |
| Shared intermediate width | 5632 | 512 |
| RMSNorm epsilon | 1e-6 | 1e-6 |
| RoPE theta | 1e6 | 1e6 |

`build_graph(is_tiny=False)` or `ELASTICY_IS_TINY=0` loads actual checkpoint
tensors. The loader fetches only the selected layer's safetensors byte ranges;
layer 0 contains 194 tensors (about 1.06 GiB in BF16). It retains every expert.
`QWEN_LAYER_INDEX` selects another layer; `QWEN_CHECKPOINT_DIR` accepts an
existing checkpoint directory with its config and safetensors index. Downloaded
tensors are cached under `example/out/qwen-checkpoint`, overridable with
`QWEN_LAYER_CACHE`. Missing weights produce an error, not a random fallback.

The checkpoint's BF16 values are promoted to FP32. Functional simulation is
FP32, so this is not a bit-exact BF16 inference comparison. Tiny weights are
explicitly synthetic. Input hidden states and past KV values are seeded test
fixtures in both modes; they are not activations from an entire language model.

## What the schedule represents

1. Learned input RMSNorm over the complete hidden width.
2. Learned Q/K/V projections, including their biases; no Q/K RMSNorm.
3. Rotary position embeddings at each request's cache position.
4. Per-head KV-cache read/append/write, attention scaled by `head_dim**-0.5`,
   and masking of invalid positions in the final cache tile.
5. Learned output projection and the attention residual.
6. Learned post-attention RMSNorm.
7. Shuffle dispatch into the selected experts; each expert computes
   `down(silu(gate(x)) * up(x))`. Contributions retain their full-softmax router
   probabilities without renormalizing the selected top four, then shuffle
   back and sum by token.
8. Shared SwiGLU expert multiplied by its learned sigmoid gate, added to the
   routed result, followed by the final residual.

The MoE uses static row tiles `N=1` and intermediate tiles `F=64`. Thus it does
not insert 16 or 32 padded token rows per expert. Logical rows are still split
into physical 16-wide tiles by the compiler. A batch buffer before shared
expert computation lets post-norm release its physical PMU before a later
shared-weight context needs that PMU, and decouples Shuffle batch ingestion.
Learned RMSNorm also buffers its unreduced input while the complete hidden
width is reduced. The rank-zero post-attention stream gets a singleton outer
boundary for this buffer; that boundary is removed before multiplication.

## Deliberate scope and remaining limits

- Router logits, full softmax, and top-k are computed on the host from the
  independent eager attention result and actual router weights. The graph
  consumes precomputed selectors and probabilities, as agreed. It therefore
  omits router compute and its runtime dependencies from performance estimates:
  selector/weight-address generation can start before a live router could.
- The additive padding-mask table is also a host-generated input. Its loads
  are part of this schedule, rather than an optimized in-fabric predicate.
- Routing probabilities are expanded across each output row before loading.
  This implements the correct scalar weighting, but adds more HBM traffic
  than loading one coefficient and broadcasting it on the fabric. The
  resulting performance estimate describes this schedule, not an optimized
  Qwen implementation.
- This is one inner layer and one decode step. Embeddings, the remaining
  decoder layers, final model RMSNorm, and the LM head are outside its scope.
  Training losses, router auxiliary loss, and dropout are not inference work.
- Multi-chunk flash decoding is not part of this validation. Ragged request
  lengths are tested numerically, but hardware measurements must state their
  actual lengths and Scan context configuration.
- Hardware arithmetic is still stubbed. DAM/dfsim establish lowered stream
  execution and control behavior; numerical correctness comes from detailed
  step-perf against the eager oracle, not from hardware output values.
- Cache storage in the fixture is sized to the longest padded request. The
  output comparison covers the current decode step; it is not a multi-step
  cache-reuse or complete model-generation test.

Several pre-existing discrepancies became visible when using real weights:
RMSNorm used `2**x` instead of `x*x` and divided by head width; norm weights and
projection biases were missing; Q/K normalization was enabled; rotary inputs
were random; attention scaling/masking and per-head cache addressing needed
correction. The naive softmax also overflowed on real checkpoint scores.
Those paths are corrected for the Qwen inner-layer schedule. A separate dfsim
buffer termination race and step-perf cache-write off-by-one were exposed and
fixed during full-layer validation.

Both softmax schedules seed their maximum with the lowest finite BF16 value,
including its compiler/Select encoding. This avoids underflow on all-negative
scores; the tests include opposing Q/K biases with an empty past cache.
`ELASTICY_LMASK=1` is rejected because it would double-correct the already
masked attention denominator.

Numerical validation: all 10 focused Qwen tests pass. Both real-checkpoint
variants match their independent eager FP32 reference with maximum absolute
error `4.7683716e-7` on the fixture below. The naive detailed simulation reports
466,902 modeled cycles after the buffering changes; online softmax reports
466,913. These cycles include host-generated router inputs,
not runtime router computation.

## Hardware integration and input completion

The integration commit `27fe69e5` includes main's `04c0010c` PMU small-stream
pool and grouped accumulation. After integration, all 10 Qwen numerical tests,
19 packed-codegen tests, three pool-size-hint tests, and all 51
production-wrapper Shuffle cases pass. The tiny online-softmax layer passes
dfsim in 19,141 cycles and placement in three phases. Its regenerated
configuration contains three Shuffles and 54 buffers with known size hints.
The optional CachePMU elaboration check cannot run in this checkout because
`Semi_FIFOF` and `AXI4_Types` are missing; this layer uses the linked-storage PMU.

Full-layer DAM exposed premature completion in three preceding configurations:

- The rank-2 / accum-rank-4 PMU acknowledged its output Ends before consuming
  the reference End returning through its external loop. Completion now also
  requires both input Ends to have been accepted.
- Production `UnifiedMeta` Select reported done while its counter or feedback
  End was still in flight. Completion now requires all three input Ends.
  Output End emission remains independent so feedback loops can close.
- Reassemble emitted End on selector closure without draining trailing Ends
  from every enabled data lane. Those Ends could survive reconfiguration and
  appear before the next configuration's payload. Reassemble now consumes
  data-lane Ends, including never-selected lanes, and waits for every enabled
  input to close before emitting End, matching DFSIM.

These changes fix the preceding configurations; Shuffle does not discard
foreign or stale messages. PR #59's simultaneous-retirement correction is
also retained. Its 33 timing cases pass, but applying it alone did not unblock
MoE dispatch.

`elasticy/test/run_input_completion_tests.py` runs five cases: a real
accumulator-to-Shuffle handoff, delayed Select feedback/counter Ends, and two
Reassemble End arrival orders. The Reassemble cases include an empty,
never-selected lane, payload and terminal backpressure, and preservation of
the selector End's ID. Each regression reproduced premature completion on its
prior implementation. All five pass with the fixes. The internal-replay PMU
case also passes (32 tiles, one data End, zero leaked references), as do the
three unified Select context/throughput/split-acknowledgment cases and both
Reassemble singleton/multi-hot coverage cases.

With all three corrections, both tiny full-layer DAM runs complete on a 4×4
grid with `grid_n=1`, scalar bits 4, batch 16, and 19 past tokens (32 cache
positions allocated):

| Schedule | Execution cycles | Global-done cycle | Run directory |
| --- | ---: | ---: | --- |
| Two-pass softmax | 27,541 | 27,772 | `qwen-tiny-naive/hwsim/dam/run-5uv8_lgs` |
| Online softmax | 45,128 | 45,367 | `qwen-tiny-fa-buffer/hwsim/dam/run-_tk0i5rp` |

Both use model `c10d8733c61d60b77d990327226b7747e8da694f260f9936fab214481cb0d4b0`.
Run directories are relative to `example/out`. Interconnect traces confirm
that all three Shuffles drain their inputs and outputs, including the final
513-flit expert-result stream that was previously blocked. Each output's
`hwsim/interconnect-completion-fixed.html` visualizes the completed execution.

The real-weight two-pass and online graphs passed dfsim in 151,317 and 152,112
cycles respectively, with placement/configuration on a 4×4 chiplet grid and
`grid_n=1` (three and four phases). Those real-weight results predate the
`04c0010c` integration and are baseline evidence, not completed real-weight
DAM validation. Hardware arithmetic remains intentionally stubbed.

## Reproduction

From the integrated worktree, use its Python environment:

```sh
python3 elasticy/test/run_input_completion_tests.py

.venv/bin/python -m pytest -q tests/test_qwen_inner_weights.py

ELASTICY_IS_TINY=0 ELASTICY_BATCH=1 ELASTICY_UNIFORM_TOKENS=19 \
  .venv/bin/python scripts/run_flow.py dynamic_combined_elasticy -cs \
  --detailed-step-perf --out-dir example/out/qwen-real-naive

ELASTICY_IS_TINY=0 ELASTICY_BATCH=1 ELASTICY_UNIFORM_TOKENS=19 \
  .venv/bin/python scripts/run_flow.py dynamic_combined_elasticy_fa -cs \
  --detailed-step-perf --out-dir example/out/qwen-real-fa
```

For tiny full-layer DAM validation, use `dynamic_combined_elasticy` and then
`dynamic_combined_elasticy_fa` with their respective placed output directories:

```sh
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
ELASTICY_IS_TINY=1 ELASTICY_BATCH=16 ELASTICY_UNIFORM_TOKENS=19 \
  .venv/bin/python scripts/run_flow.py dynamic_combined_elasticy -e \
  --out-dir example/out/qwen-tiny-naive \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --dam-scalar-bits 4 --dam-opt-level 0 \
  --dam-max-cycles 131072 --dam-timeout-secs 1200
```

This command executes an existing placement. For a fresh output directory,
first run graph generation, lowering, and placement. Mock tensor traffic is
required while hardware tensor arithmetic is stubbed; selectors and metadata
still exercise the actual stream-control implementation.

The real-weight fixtures use layer 0, batch 1, 19 past tokens plus the current
token, and 16-token cache tiles (32 allocated cache positions). The default
batch is 16 in tiny mode and 1 in non-tiny mode; `ELASTICY_BATCH` overrides it.
The output directory's `step/qwen_inner_config.json` records the checkpoint,
full model configuration, request lengths, and routing decisions.

Compare `step/qwen_inner_output.npy` with `step/qwen_inner_expected.npy` after
a successful detailed simulation. Tests include ragged lengths
`[0, 1, 15, 16, 19, 31, 32, 47]`, padding, empty past caches, and large scores.

References: [official configuration](https://huggingface.co/Qwen/Qwen1.5-MoE-A2.7B/blob/1a758c50ecb6350748b9ce0a99d2352fd9fc11c9/config.json)
and [Transformers Qwen2MoE implementation](https://github.com/huggingface/transformers/blob/v4.45.2/src/transformers/models/qwen2_moe/modeling_qwen2_moe.py).
