"""
Minimal STeP program exercising Parallelize (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import Parallelize, StaticReassemble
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

OUTPUT_STEM = "op_parallelize"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = torch.randn(2 * ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, out_shape_tiled=(2, 1), stride=(1, 1))
    # KNOWN BROKEN as generated: Stream.rank is len(shape)-1, so this rank-2
    # [1, 2, 1] stream fails the parallelize_rank==3 assert; with rank=2 it
    # then fails shape[0] % num_consumers (Parallelize splits the OUTER dim,
    # which the loader pins to 1). A valid program needs the stream reshaped
    # to [num_consumers, ...] first (see step_tl/tests/test_parallelize.py).
    par = Parallelize(
        step_graph, load, parallelize_rank=3, num_consumers=2, write_back_mu=True
    )
    merged = StaticReassemble(
        step_graph, [(par, 0), (par, 1)], merge_rank=3, write_back_mu=True
    )
    address_writer(step_graph, merged)

    return infer_broadcast(step_graph)
