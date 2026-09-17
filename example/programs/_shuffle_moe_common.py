"""Expose the upstream Shuffle MoE builder to the integrated flow."""

from pathlib import Path

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from timeshare_mem_bound.test_membound_qwen_sweep_shuffle import timeshare_mn_mk_gemm_shuffle
from utils.moe import topk_to_multihot


def build_shuffle_moe(*, seed: int, recorded_mixtral: bool):
    torch.manual_seed(seed)
    if recorded_mixtral:
        root = Path(__file__).resolve().parents[2]
        trace = root / "step_tl/dyn_tiling/expert_routing/mixtral_b64/iter_008_layer_010.npz"
        with np.load(trace) as archive:
            # Use the first half of the recorded batch for the reduced-token run.
            indices = torch.from_numpy(archive["data"][:32].copy()).long()
        experts, dim, hidden, tile_n, tile_f = 8, 512, 1792, 32, 64
    else:
        # Includes an unused expert and multiple physical pieces per logical row.
        indices = torch.tensor([[3, 1], [1, 0], [3, 1], [0, 3], [1, 3],
                                [3, 1], [1, 0], [3, 1], [0, 3]])
        experts, dim, hidden, tile_n, tile_f = 4, 32, 32, 16, 16
    inputs = torch.randn(len(indices), dim)
    gate = torch.empty(experts, dim, hidden).uniform_(-(dim ** -0.5), dim ** -0.5)
    up = torch.empty(experts, dim, hidden).uniform_(-(dim ** -0.5), dim ** -0.5)
    down = torch.empty(experts, hidden, dim).uniform_(-(hidden ** -0.5), hidden ** -0.5)
    result = timeshare_mn_mk_gemm_shuffle(
        MultiDiGraph(), inputs, topk_to_multihot(indices, experts), gate, up, down,
        tile_n, tile_f, 1024, 1024, 4, static_tiling=True,
    )
    return infer_broadcast(result.graph)
