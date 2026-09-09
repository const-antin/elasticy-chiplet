"""Per-head decode benchmark: B=16, S=2048, D=128; sequence/K/V TP=2.

This is one attention head, not a complete decoder layer. The unscaled
softmax convention matches the existing sequence-TP attention helper.
"""
from programs.tiny_decode_chiplet import build_graph as _build_graph

OUTPUT_STEM = 'decode_chiplet_b16_s2048_d128'


def build_graph(seed=42):
    return _build_graph(seed, batch=16, sequence_length=2048, head_dim=128)
