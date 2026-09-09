"""The paired batch-16 GEMM workload on a configurable K-by-N spatial grid.

CHIPLET_LINEAR_M, CHIPLET_LINEAR_K and CHIPLET_LINEAR_N override M=16,
K=1024 and N=1024. Set all three to 1024 for a square GEMM. At the default
dimensions, both chiplet examples use identical seeded inputs and weights.
CHIPLET_SPATIAL_ROWS and CHIPLET_SPATIAL_COLS select the K and N shard
counts (default 2 each), independently of the physical chiplet topology.
K shards must be multiples of 16; N shards must also be multiples of 16
for hardware lowering. Each spatial cell has its own chiplet owner.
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
    grid_rows = int(os.environ.get('CHIPLET_SPATIAL_ROWS', '2'))
    grid_cols = int(os.environ.get('CHIPLET_SPATIAL_COLS', '2'))
    if grid_rows < 1 or grid_cols < 1:
        raise ValueError('Spatial rows and columns must be positive')
    if k % (16 * grid_rows) or n % (16 * grid_cols):
        raise ValueError('K and N must divide into 16-aligned spatial shards')
    x = torch.randn(m, k, generator=generator)
    weight = torch.randn(n, k, generator=generator) * (k ** -0.5)
    graph = MultiDiGraph()
    result = Linear_Spatial(graph, x, weight, LinearTileConfig(16, 16, n // grid_cols),
                            1024, True, grid_rows=grid_rows, grid_cols=grid_cols,
                            spatial_activation_reads=True, chiplet_domain=0,
                            chiplet_float_output=True)
    owner = result.chiplet_placement
    store = OffChipStore(graph, result, par_dispatch=1, parallel_factor=1,
                         store_file_name='output')
    if owner is not None:
        store.on_chiplet(domain=owner.domain, shard=owner.shard)
    return infer_broadcast(graph)
