"""TP=2 column-parallel 4096x4096x16 GEMV benchmark for GRID_N=2 roofline CI.

Workload (BF16, physical tile 16x16 = 512 B):
  - M = 16, K = 4096, N = 4096, tp_degree = 2, tile_config = (16, 16, 256)
  - FLOPs: 2 * 16 * 4096 * 4096 = 536,870,912 (65,536 physical tile matmuls)
  - Ideal off-chip reads: 65,536 (W) + 256 (A) = 65,792 tiles (33,685,504 B)
  - Ideal off-chip writes: 256 tiles (131,072 B)
  - Ideal compute roofline (2 MMUs @ 1 tile/cycle): 32,768 cycles
  - Ideal memory roofline (2 read credits/cycle = 1024 B/cycle): 32,896 cycles
  - Ideal HBM2 read roofline (307.2 GB/s @ 1 GHz): 109,653 cycles

Every example program exposes:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str
"""

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear_TP_Column, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "gemv_4kx4kx16_tp2"
DEFAULT_SEED = 42
TP_DEGREE = 2


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    m, k, n = 16, 4096, 4096
    inp = torch.randn(m, k)
    weight = torch.randn(n, k)  # [N, K], weight_transposed=True
    tile_config = LinearTileConfig(m=16, k=16, n=256)

    step_graph: MultiDiGraph = MultiDiGraph()
    linear = Linear_TP_Column(
        step_graph=step_graph,
        input=inp,
        weight=weight,
        tile_config=tile_config,
        comp_bw=1024,
        write_back_mu=True,
        tp_degree=TP_DEGREE,
        par_dispatch=1,
    )
    OffChipStore(
        graph=step_graph,
        input=linear,
        par_dispatch=1,
        store_file_name="output",
    )
    return infer_broadcast(step_graph)
