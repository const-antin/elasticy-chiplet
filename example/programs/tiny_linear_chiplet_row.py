"""Batch-16 GEMM workload with four K shards and a balanced reduction.

CHIPLET_LINEAR_K and CHIPLET_LINEAR_N override the common 1024 dimensions
for measured pilots; both examples retain identical seeded inputs and weights.
The logical N tile spans the full output width to keep routing metadata within
the initial 12-PMU fabric. Hardware lowering still uses physical 16x16 tiles.
"""
import os

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear_TP_Row, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = 'tiny_linear_chiplet_row'
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    generator = torch.Generator().manual_seed(seed)
    k, n = int(os.environ.get('CHIPLET_LINEAR_K', '1024')), int(os.environ.get('CHIPLET_LINEAR_N', '1024'))
    x = torch.randn(16, k, generator=generator)
    weight = torch.randn(n, k, generator=generator) * (k ** -0.5)
    graph = MultiDiGraph()
    result = Linear_TP_Row(graph, x, weight, LinearTileConfig(16, 16, n),
                           1024, True, tp_degree=4, chiplet_domain=0)
    owner = result.chiplet_placement
    OffChipStore(graph, result, par_dispatch=1, parallel_factor=1,
                 store_file_name='output').on_chiplet(domain=owner.domain, shard=owner.shard)
    return infer_broadcast(graph)
