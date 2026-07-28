"""
Minimal STeP program exercising RetileStreamify (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import RetileStreamify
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

OUTPUT_STEM = "op_retile_streamify"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    retiled = RetileStreamify(step_graph, load, split_row=True, chunk=2)
    address_writer(step_graph, retiled)

    return infer_broadcast(step_graph)
