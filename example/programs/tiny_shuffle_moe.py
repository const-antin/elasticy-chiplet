"""Small MoE using Shuffle for expert routing and token reassembly."""

from programs._shuffle_moe_common import build_shuffle_moe

OUTPUT_STEM = "tiny_shuffle_moe"


def build_graph(seed=5):
    return build_shuffle_moe(seed=seed, recorded_mixtral=False)
