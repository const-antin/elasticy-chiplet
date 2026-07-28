"""
Minimal STeP program exercising RepeatRef (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import RepeatRef
from step_py.utility_ops import SelectGen

from programs._op_test_common import (
    COLS,
    DEFAULT_SEED,
    ROWS,
    TILE_COL,
    TILE_ROW,
    address_reader,
    address_writer,
    rand_matrix,
    seed_everything,
    write_shape_json,
)

OUTPUT_STEM = "op_repeat_ref"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    ref = address_reader(
        data,
        out_shape_tiled=(1, 1, 2),
        stride=(1, 1, 1),
        tile_row=TILE_ROW,
        tile_col=TILE_COL,
    )
    # Token is 1×1 underlying: use 1×1 tiles (32×32 tiles ⇒ tensor_shape_tiled (0,0) in STeP).
    token = address_reader(
        torch.ones(1, 1),
        out_shape_tiled=(1, 1),
        tile_row=1,
        tile_col=1,
    )
    repeated = RepeatRef(step_graph, token, ref)
    address_writer(step_graph, repeated)

    return infer_broadcast(step_graph)
