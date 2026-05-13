"""
Small tiled linear layer: convenient template for new example programs.

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)
"""

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "tiny_linear"

DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    m, n, k = 512, 512, 512
    model = torch.nn.Linear(k, n, bias=False)
    inp = torch.randn(m, k)
    weight = model.weight.detach().clone().contiguous()  # shape [N, K] (transposed)

    step_graph: MultiDiGraph = MultiDiGraph()
    linear = Linear(
        step_graph=step_graph,
        input=inp,
        weight=weight,
        tile_config=LinearTileConfig(m=512, k=512, n=512),
        comp_bw=1024,
        write_back_mu=True,
        par_dispatch=4,
        load_parallel_factor=4,
        matmul_parallel_factor=4,
    )
    OffChipStore(
        graph=step_graph,
        input=linear,
        par_dispatch=4,
        store_file_name="output",
    )
    return infer_broadcast(step_graph)
