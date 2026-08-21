"""
Minimal STeP program exercising FlatmapFilterRowStreamify (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import FlatmapFilterRowStreamify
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

OUTPUT_STEM = "op_flatmap_filter_row_streamify"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    from step_py.datatype import Bool, Tile

    data = rand_matrix(seed)
    mask = torch.ones(ROWS, COLS, dtype=torch.float32)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    mask_load = address_reader(mask, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    mask_load._stream.stream_dtype = Tile(tile_dtype=Bool(), shape=(4, 4))
    out = FlatmapFilterRowStreamify(step_graph, load, mask_load)
    address_writer(step_graph, out)

    return infer_broadcast(step_graph)
