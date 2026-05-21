"""
Minimal STeP program exercising FlatmapCounter (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import FlatmapCounter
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

OUTPUT_STEM = "op_flatmap_counter"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    count = torch.tensor([[3]], dtype=torch.uint64)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(count, out_shape_tiled=(1, 1), tile_row=1, tile_col=1)
    out = FlatmapCounter(step_graph, load)
    address_writer(step_graph, out, store_file_name="counter")

    return infer_broadcast(step_graph)
