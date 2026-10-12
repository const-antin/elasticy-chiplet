# GPT-OSS expert tensor/expert parallelism

The full-layer example defaults to **TP=64, EP=1**. Configure its expert kernel
with `GPT_OSS_TP` and `GPT_OSS_EP`, or pass `tensor_parallel` and
`expert_parallel` to `end_to_end.gpt_oss.build_layer`. The standalone builder is
`end_to_end.gpt_oss_experts.build_expert_waves`.

These are graph construction parameters. For GPT-OSS's four selected experts:

| TP | EP | Logical ranks | Expert waves per group |
| ---: | ---: | ---: | ---: |
| 64 | 1 | 64 | 4 |
| 32 | 2 | 64 | 2 |
| 16 | 4 | 64 | 1 |

Each group reuses the same TP pipelines for successive expert waves. Gate/up
projections partition the intermediate dimension, followed by local clamped
SwiGLU and row-parallel down projections. A balanced reduction produces one
expert output at the group root, where its output bias is added once. Live
routing probabilities weight the outputs; accumulation combines waves, then a
balanced reduction combines EP groups. The output contract is sum-to-root,
not replicated all-reduce.

At TP64, each rank owns 45 of the 2,880 intermediate elements. Hardware lowering
uses 48 padded elements per rank, with neutral gate/up/down padding. Uneven
partitions and inactive final wave slots are supported. EP cannot exceed the
number of selected experts; TP cannot exceed the intermediate width. Increasing
the number of waves does not allocate more operators or ranks. Adjacent experts
can overlap in different stages of the shared pipeline.

## Export and run

From the repository root, using a Python environment with the STeP dependencies:

```sh
GPT_OSS_FULL=1 GPT_OSS_LAYER_INDEX=1 GPT_OSS_CONTEXT=2048 \
GPT_OSS_TP=64 GPT_OSS_EP=1 \
python scripts/build_and_simulate.py gpt_oss_layer \
  --out-dir example/out/gpt_oss_tp64_ep1_dfsim
```

Use TP16/EP4 (and a different output directory) for the mixed configuration.
`GPT_OSS_FULL=1` selects the full 120B layer dimensions; omitting it selects a
small functional fixture. Odd layer indices use full attention; even indices
use the sliding window. The manifest records rank ownership, wave-to-expert
assignments, padding, reader traffic, and operator roles.

Run the resulting protobuf with `pnr --dfsim-only`, setting
`HWSIM_DF_TRACE=jsonl`, `HWSIM_DF_TRACE_FILE`, `HWSIM_DF_GRAPH_JSON`, and
`HWSIM_DFSIM_REAL_HEX=1`. Use a fresh trace path because traces are appended.
Then verify it with:

```sh
python scripts/check_gpt_oss_dfsim.py \
  --graph example/out/gpt_oss_tp64_ep1_dfsim/hwsim/dfsim_graph.json \
  --trace example/out/gpt_oss_tp64_ep1_dfsim/hwsim/dfsim_trace.jsonl \
  --log /tmp/gpt-oss-tp64-dfsim.log \
  --manifest example/out/gpt_oss_tp64_ep1_dfsim/step/gpt_oss_layer_manifest.json \
  --output example/out/gpt_oss_tp64_ep1_dfsim/completion.json
```

## Validation and scope

`tests/test_gpt_oss_layer.py` has 60 passing cases: full-layer numerical checks,
native STeP simulation, mixed TP/EP, TP64, padding, inactive slots, bias placement,
and operator reuse. Full-sized TP64/EP1 at BS1/context2048 completes in **9,189
dfsim cycles**, with all 11,670 channels ending exactly once and all 18 sinks
receiving their expected tile counts. The previous graph completed in 69,630
cycles. The full-sized TP16/EP4 mixture completes in **9,193 cycles**, with all
11,745 channels and 18 sinks complete. Completion records are retained beside
each exported graph.

These are token-flow timings, not placed-chiplet or MAC performance results.
Chiplet ownership is metadata; dfsim does not enforce shared HBM bandwidth,
physical compute budgets, or realistic collective link costs. Numerical tests
use STeP separately because hwsim's dfsim arithmetic is simplified. The full-size
fixture uses synthetic FP32 weights and host-selected expert IDs; routing
probabilities are computed from live logits, but dynamic expert dispatch is not
implemented here. This experiment does not alter the PMU or local interconnect
capacity.
