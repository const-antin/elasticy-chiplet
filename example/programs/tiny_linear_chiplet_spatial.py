"""The paired batch-16 GEMM workload on a 2x2 K-by-N spatial grid.

CHIPLET_LINEAR_M, CHIPLET_LINEAR_K and CHIPLET_LINEAR_N override M=16,
K=1024 and N=1024. Set all three to 1024 for a square GEMM. At the default
dimensions, both chiplet examples use identical seeded inputs and weights.
Each column computes one full-width logical N shard. This keeps shared
activation broadcasts independent of column-major output draining; physical
hardware tiles remain 16x16 after lowering.
"""
import os

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear_Spatial, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = 'tiny_linear_chiplet_spatial'
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    generator = torch.Generator().manual_seed(seed)
    m = int(os.environ.get('CHIPLET_LINEAR_M', '16'))
    k, n = int(os.environ.get('CHIPLET_LINEAR_K', '1024')), int(os.environ.get('CHIPLET_LINEAR_N', '1024'))
    x = torch.randn(m, k, generator=generator)
    weight = torch.randn(n, k, generator=generator) * (k ** -0.5)
    graph = MultiDiGraph()
    result = Linear_Spatial(graph, x, weight, LinearTileConfig(16, 16, n // 2),
                            1024, True, grid_rows=2, grid_cols=2,
                            spatial_activation_reads=True, chiplet_domain=0)
    owner = result.chiplet_placement
    OffChipStore(graph, result, par_dispatch=1, parallel_factor=1,
                 store_file_name='output').on_chiplet(domain=owner.domain, shard=owner.shard)
    return infer_broadcast(graph)
