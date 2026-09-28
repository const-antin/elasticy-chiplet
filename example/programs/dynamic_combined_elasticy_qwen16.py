"""16-head step toward real Qwen1.5-MoE: real attention heads, small hidden width.

Hidden 128 (as in small-perf), but 16 query/KV heads of width 128 like the
real checkpoint, so Q/K/V project 128 -> 2048 and O projects 2048 -> 128.
Routed and shared experts keep the small-perf width 512. Synthetic weights.
"""
import os
import torch
from end_to_end.qwen_weights import LayerWeights, tiny_layer_weights

OUTPUT_STEM = 'dynamic_combined_elasticy_qwen16'
DEFAULT_SEED = 42
HIDDEN, HEADS, HEAD_DIM, EXPERT_WIDTH = 128, 16, 128, 512


def qwen16_weights(seed=DEFAULT_SEED):
    base = tiny_layer_weights(seed)
    config = dict(base.config, num_attention_heads=HEADS, num_key_value_heads=HEADS,
                  head_dim=HEAD_DIM, moe_intermediate_size=EXPERT_WIDTH,
                  shared_expert_intermediate_size=EXPERT_WIDTH)
    state = dict(base.state)
    attention = torch.Generator().manual_seed(seed + 30000)
    width = HEADS * HEAD_DIM
    for proj in ('q', 'k', 'v'):
        state[f'self_attn.{proj}_proj.weight'] = torch.randn(width, HIDDEN, generator=attention) * .02
        state[f'self_attn.{proj}_proj.bias'] = torch.randn(width, generator=attention) * .02
    state['self_attn.o_proj.weight'] = torch.randn(HIDDEN, width, generator=attention) * .02
    # Same expert generator as small-perf so routed weights match that fixture.
    generator = torch.Generator().manual_seed(seed + 10000)
    for expert in range(config['num_experts']):
        for projection, shape in [('gate', (EXPERT_WIDTH, HIDDEN)), ('up', (EXPERT_WIDTH, HIDDEN)),
                                  ('down', (HIDDEN, EXPERT_WIDTH))]:
            state[f'mlp.experts.{expert}.{projection}_proj.weight'] = (
                torch.randn(*shape, generator=generator) * .02)
    return LayerWeights(config, state, 'synthetic-qwen16-h128', 0)


def build_graph(seed=DEFAULT_SEED):
    from end_to_end.dynamic_combined_elasticy import run_dynamic_layer
    if os.environ.get('ELASTICY_FLASH_DECODE_SIMPLE_MERGE', '0') != '0':
        raise ValueError('Performance fixture requires the exp(m_i)-weighted merge')
    if os.environ.get('ELASTICY_MOE_TP', '2') != '2':
        raise ValueError('Performance fixture requires TP2')
    graph, _ = run_dynamic_layer(
        model_name='qwen1_5b', is_small=True, online_softmax=True,
        tile_seq_len=16, layer_weights=qwen16_weights(seed), seed=seed,
        run_simulation=False, moe_tensor_parallel=2)
    return graph
