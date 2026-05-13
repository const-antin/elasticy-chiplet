"""
Elementwise add: two address readers (par 1) → binary add (par 2) → one store (par 1).

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)
"""

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.functions import map_fn
from step_py.ops import BinaryMap, LinearOffChipLoad, OffChipStore

OUTPUT_STEM = "add_par2"

DEFAULT_SEED = 42

# Tiling: two [rows, cols] tensors, same tile schedule for elementwise add.
_ROWS = 64
_COLS = 64


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    a = torch.randn(_ROWS, _COLS, dtype=torch.float32)
    b = torch.randn(_ROWS, _COLS, dtype=torch.float32)

    # Tiled traversal: (rows // tile_row, cols // tile_col) logical tiles.
    out_shape_tiled = (_ROWS, _COLS)
    stride = (1, 1)

    load_a = LinearOffChipLoad(
        underlying=a,
        stride=stride,
        out_shape_tiled=out_shape_tiled,
        tile_row=_ROWS,
        tile_col=_COLS,
        par_dispatch=1,
        parallel_factor=1,
    )
    load_b = LinearOffChipLoad(
        underlying=b,
        stride=stride,
        out_shape_tiled=out_shape_tiled,
        tile_row=_ROWS,
        tile_col=_COLS,
        par_dispatch=1,
        parallel_factor=1,
    )

    step_graph: MultiDiGraph = MultiDiGraph()
    summed = BinaryMap(
        step_graph,
        load_a,
        load_b,
        map_fn.Add(),
        write_back_mu=True,
        compute_bw=1024,
        parallel_factor=2,
    )
    OffChipStore(
        graph=step_graph,
        input=summed,
        par_dispatch=1,
        store_file_name="output",
        parallel_factor=1,
    )
    return infer_broadcast(step_graph)
