"""Shared-weight-reader spatial GEMM for the five-stage MMU experiment.

Default: 1024^3, four K shards by four N shards on a monolithic fabric.
MMU_GEMM_SIZE and MMU_TILE_M/K/N permit reproducible pilots and tiling sweeps.
"""
import os

import torch
from networkx import MultiDiGraph
from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear_Spatial, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "mmu_three_buffer_spatial"


def build_graph(seed: int = 42) -> MultiDiGraph:
    size = int(os.environ.get("MMU_GEMM_SIZE", "1024"))
    tiles = [int(os.environ.get("MMU_TILE_" + axis, "32")) for axis in "MKN"]
    generator = torch.Generator().manual_seed(seed)
    x = torch.randn(size, size, generator=generator)
    weight = torch.randn(size, size, generator=generator) * size**-0.5
    graph = MultiDiGraph()
    result = Linear_Spatial(
        graph, x, weight, LinearTileConfig(*tiles),
        comp_bw=1024, write_back_mu=True, grid_rows=4, grid_cols=4,
        share_weight_readers=True, spatial_activation_reads=True,
    )
    OffChipStore(graph, result, par_dispatch=1, parallel_factor=1,
                 store_file_name="output")
    return infer_broadcast(graph)
