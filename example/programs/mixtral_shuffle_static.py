"""First 32 tokens of recorded SmallerMixtral routing, fixed tiles N=32/F=64."""

from programs._shuffle_moe_common import build_shuffle_moe

OUTPUT_STEM = "mixtral_shuffle_static"


def build_graph(seed=5):
    return build_shuffle_moe(seed=seed, recorded_mixtral=True)
