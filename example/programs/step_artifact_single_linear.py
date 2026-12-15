"""
STeP Artifact Single Linear benchmark (Slide 49 & Slide 57).

Exact STeP graph & tensor/tile shapes:
  - input:  [M, 256], Float32 (default M=64; sweep M in [64..8192])
  - weight: [256, 128], Float32
  - output: [M, 128], Float32
  - tiles:  m=16, k=256, n=32
  - Graph:
      OffChipLoad_0:         [1, M/16, 4, 1], Tile(Float32, (16, 256))
      OffChipLoad_1:         [1, M/16, 4, 1], Tile(Float32, (256, 32))
      BinaryMapAccum_2:      [1, M/16, 4],    Tile(Float32, (16, 32))  (Matmul)
      OffChipStore_3:        output

Supports standalone invocation via build_graph() / build_graph_for_m(m),
and run_flow.py parameterization via STEP_ARTIFACT_M env var.
"""

import os
import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "step_artifact_single_linear"

DEFAULT_SEED = 42
DEFAULT_M = 64
K_DIM = 256
N_DIM = 128
TILE_M = 16
TILE_K = 256
TILE_N = 32


def build_graph_for_m(m: int = DEFAULT_M, seed: int = DEFAULT_SEED) -> MultiDiGraph:
    if m <= 0 or m % TILE_M != 0:
        raise ValueError(f"M must be a positive multiple of {TILE_M}, got {m}")

    torch.manual_seed(seed)
    np.random.seed(seed)

    inp = torch.randn(m, K_DIM, dtype=torch.float32)
    weight = torch.randn(K_DIM, N_DIM, dtype=torch.float32)

    step_graph: MultiDiGraph = MultiDiGraph()
    linear = Linear(
        step_graph=step_graph,
        input=inp,
        weight=weight,
        tile_config=LinearTileConfig(m=TILE_M, k=TILE_K, n=TILE_N),
        comp_bw=4096,
        write_back_mu=True,
        par_dispatch=1,
        weight_transposed=False,
    )
    OffChipStore(
        graph=step_graph,
        input=linear,
        par_dispatch=1,
        store_file_name="output",
    )
    return infer_broadcast(step_graph)


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    m = int(os.environ.get("STEP_ARTIFACT_M", str(DEFAULT_M)))
    return build_graph_for_m(m=m, seed=seed)
