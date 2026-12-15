"""
Two Linear STeP benchmark (step_artifact Slide 58 & 61).

Shapes:
  - input:   [M, 256]   Float32
  - weight1: [256, 128] Float32
  - weight2: [128, 128] Float32
  - output:  [M, 128]   Float32

Tiles:
  - L1: (m=16, k1=256, n1=16)
  - L2: (m=16, k2=16,  n2=16)

Environment variables:
  - STEP_TWO_LINEAR_M: batch/sequence dimension M (default: 64)
  - STEP_TWO_LINEAR_WEIGHT_TRANSPOSED: "0" (default, Slide 58 exact [K, N]) or "1" ([N, K])
"""

import os
import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "step_artifact_two_linear"
DEFAULT_SEED = 42


def get_m() -> int:
    m = int(os.environ.get("STEP_TWO_LINEAR_M", "64"))
    if m <= 0 or m % 16 != 0:
        raise ValueError(f"STEP_TWO_LINEAR_M must be a positive multiple of 16, got {m}")
    return m


def build_graph(seed: int = DEFAULT_SEED, m: int | None = None) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    M = get_m() if m is None else m
    K1, N1 = 256, 128
    K2, N2 = 128, 128

    weight_transposed = os.environ.get("STEP_TWO_LINEAR_WEIGHT_TRANSPOSED", "0") == "1"

    inp = torch.randn(M, K1, dtype=torch.float32)
    if weight_transposed:
        w1 = torch.randn(N1, K1, dtype=torch.float32).contiguous()
        w2 = torch.randn(N2, K2, dtype=torch.float32).contiguous()
    else:
        w1 = torch.randn(K1, N1, dtype=torch.float32).contiguous()
        w2 = torch.randn(K2, N2, dtype=torch.float32).contiguous()

    step_graph: MultiDiGraph = MultiDiGraph()

    l1_tiles = LinearTileConfig(m=16, k=256, n=16)
    l2_tiles = LinearTileConfig(m=16, k=16, n=16)

    layer1 = Linear(
        step_graph=step_graph,
        input=inp,
        weight=w1,
        tile_config=l1_tiles,
        comp_bw=4096,
        write_back_mu=True,
        par_dispatch=1,
        weight_transposed=weight_transposed,
    )
    layer2 = Linear(
        step_graph=step_graph,
        input=layer1,
        weight=w2,
        tile_config=l2_tiles,
        comp_bw=4096,
        write_back_mu=True,
        par_dispatch=1,
        weight_transposed=weight_transposed,
    )
    OffChipStore(
        graph=step_graph,
        input=layer2,
        par_dispatch=1,
        store_file_name="output",
    )
    return infer_broadcast(step_graph)
