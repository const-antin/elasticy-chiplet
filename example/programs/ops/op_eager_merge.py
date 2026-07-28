"""
Minimal STeP program exercising EagerMerge (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import EagerMerge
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

OUTPUT_STEM = "op_eager_merge"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    step_graph: MultiDiGraph = MultiDiGraph()
    load_a = address_reader(torch.randn(2, COLS), out_shape_tiled=(2,), tile_row=1, tile_col=COLS)
    load_b = address_reader(torch.randn(2, COLS), out_shape_tiled=(2,), tile_row=1, tile_col=COLS)
    merged = EagerMerge(step_graph, [load_a, load_b], input_rank=0)
    address_writer(step_graph, merged.data_tuple())
    address_writer(step_graph, merged.select_tuple())

    return infer_broadcast(step_graph)
