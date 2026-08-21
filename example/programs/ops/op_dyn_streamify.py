"""
Minimal STeP program exercising DynStreamify (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import Bufferize, DynStreamify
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

OUTPUT_STEM = "op_dyn_streamify"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    ref = address_reader(data, out_shape_tiled=(1, 2), stride=(1, 1, 1))
    load = address_reader(
        torch.zeros(1, 1, 1, dtype=torch.float32),
        out_shape_tiled=(1, 1, 1),
        tile_row=1,
        tile_col=1,
    )
    buff = Bufferize(step_graph, load, rank=1)
    out = DynStreamify(step_graph, buff, ref, repeat_rank=1, bufferized_rank=1)
    address_writer(step_graph, out)

    return infer_broadcast(step_graph)
