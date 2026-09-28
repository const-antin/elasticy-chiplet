"""Timing fixture with real Qwen1.5-MoE-A2.7B inner-layer dimensions, synthetic weights.

Hidden 2048, 16 query/KV heads of width 128, 60 routed experts (top-4) of width
1408 and a 5632-wide shared expert, as in the checkpoint. Tensor values do not
matter for fabric timing (hardware reads are mocked), so expert and shared-expert
matrices are zeros; attention and router weights are small random values so
routing still spreads tokens over many experts.
"""
import os
import torch
from end_to_end.qwen_weights import LayerWeights

OUTPUT_STEM = 'dynamic_combined_elasticy_qwen_real'
DEFAULT_SEED = 42
HIDDEN, HEADS, HEAD_DIM, EXPERTS, TOP_K = 2048, 16, 128, 60, 4
EXPERT_WIDTH, SHARED_WIDTH = 1408, 5632


def qwen_real_weights(seed=DEFAULT_SEED):
    config = dict(hidden_size=HIDDEN, num_attention_heads=HEADS, num_key_value_heads=HEADS,
                  head_dim=HEAD_DIM, num_experts=EXPERTS, num_experts_per_tok=TOP_K,
                  moe_intermediate_size=EXPERT_WIDTH, shared_expert_intermediate_size=SHARED_WIDTH,
                  rms_norm_eps=1e-6, rope_theta=1e6, norm_topk_prob=False, model_type='qwen2_moe')
    generator = torch.Generator().manual_seed(seed)
    def weight(*shape):
        return torch.randn(*shape, generator=generator) * .02
    width = HEADS * HEAD_DIM
    state = {'input_layernorm.weight': torch.ones(HIDDEN),
             'post_attention_layernorm.weight': torch.ones(HIDDEN),
             'self_attn.o_proj.weight': weight(HIDDEN, width),
             'mlp.gate.weight': weight(EXPERTS, HIDDEN),
             'mlp.shared_expert_gate.weight': weight(1, HIDDEN)}
    for proj in ('q', 'k', 'v'):
        state[f'self_attn.{proj}_proj.weight'] = weight(width, HIDDEN)
        state[f'self_attn.{proj}_proj.bias'] = weight(width)
    for name, inner in [(f'experts.{i}', EXPERT_WIDTH) for i in range(EXPERTS)] + [('shared_expert', SHARED_WIDTH)]:
        state[f'mlp.{name}.gate_proj.weight'] = torch.zeros(inner, HIDDEN)
        state[f'mlp.{name}.up_proj.weight'] = torch.zeros(inner, HIDDEN)
        state[f'mlp.{name}.down_proj.weight'] = torch.zeros(HIDDEN, inner)
    return LayerWeights(config, state, 'synthetic-qwen1.5-moe-a2.7b-dims', 0)


def build_graph(seed=DEFAULT_SEED):
    from end_to_end.dynamic_combined_elasticy import run_dynamic_layer
    if os.environ.get('ELASTICY_FLASH_DECODE_SIMPLE_MERGE', '0') != '0':
        raise ValueError('Performance fixture requires the exp(m_i)-weighted merge')
    if os.environ.get('ELASTICY_MOE_TP', '2') != '2':
        raise ValueError('Performance fixture requires TP2')
    graph, _ = run_dynamic_layer(
        model_name='qwen1_5b', is_small=True, online_softmax=True,
        tile_seq_len=16, layer_weights=qwen_real_weights(seed), seed=seed,
        run_simulation=False, moe_tensor_parallel=2)
    return graph
