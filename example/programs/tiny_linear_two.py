"""
Two chained tiled linear layers.

Reconstruction of the `tiny_linear_two` program from GH #2, whose source lived
outside the repo (only the packed configs were committed). The structure is
recovered from `elasticy/debug/PackedConfigsTinyLinearTwo.bsv`: three linear
address readers (input, weight 1, weight 2), two matmuls each with a rank-3
AccumBigTile, and one writer -- i.e. two chained Linear kernels feeding an
OffChipStore.

Shapes here are deliberately smaller than the original. The committed config has
reader shape (4,4,32,32), which at hwsim's 16x16 tile means 4x4 blocks of 32x32
tiles = 2048x2048 matrices; that takes millions of cycles to simulate. The block
COUNT is what determines the graph's structure and its buffers' ranks, so this
keeps 4x4 blocks and shrinks the block size instead.
"""

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import OffChipStore

OUTPUT_STEM = "tiny_linear_two"

DEFAULT_SEED = 42

# 4x4 blocks, matching the committed config's block count.
MATRIX = 128
BLOCK = 32


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    inp = torch.randn(MATRIX, MATRIX)
    w1 = torch.nn.Linear(MATRIX, MATRIX, bias=False).weight.detach().clone().contiguous()
    w2 = torch.nn.Linear(MATRIX, MATRIX, bias=False).weight.detach().clone().contiguous()

    step_graph: MultiDiGraph = MultiDiGraph()
    tile_config = LinearTileConfig(m=BLOCK, k=BLOCK, n=BLOCK)

    layer1 = Linear(
        step_graph=step_graph,
        input=inp,
        weight=w1,
        tile_config=tile_config,
        comp_bw=1024,
        write_back_mu=True,
        par_dispatch=1,
        load_parallel_factor=1,
        matmul_parallel_factor=1,
    )
    layer2 = Linear(
        step_graph=step_graph,
        input=layer1,
        weight=w2,
        tile_config=tile_config,
        comp_bw=1024,
        write_back_mu=True,
        par_dispatch=1,
        load_parallel_factor=1,
        matmul_parallel_factor=1,
    )
    OffChipStore(
        graph=step_graph,
        input=layer2,
        par_dispatch=1,
        parallel_factor=1,
        store_file_name="output",
    )
    return infer_broadcast(step_graph)
