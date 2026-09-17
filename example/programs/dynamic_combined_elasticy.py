"""Qwen1.5-MoE inner layer with single-shot softmax and Shuffle MoE.

Set ELASTICY_IS_TINY=0 (or pass is_tiny=False) for official checkpoint
dimensions and weights. Routing is precomputed from the eager layer oracle.
"""
from programs._qwen_inner_common import build_inner_layer

OUTPUT_STEM = "dynamic_combined_elasticy"
DEFAULT_SEED = 42


def build_graph(seed=DEFAULT_SEED, *, is_tiny=None, checkpoint_dir=None, layer_index=None):
    return build_inner_layer(seed=seed, online_softmax=False, is_tiny=is_tiny,
                             checkpoint_dir=checkpoint_dir, layer_index=layer_index)
