"""
Minimal STeP program exercising Accum (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import Accum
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

OUTPUT_STEM = "op_accum"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    out = Accum(
        step_graph,
        load,
        output_stream_dtype=load.stream.stream_dtype,
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(TILE_ROW, TILE_COL), dtype=Float32()),
        accum_rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )
    address_writer(step_graph, out)

    return infer_broadcast(step_graph)
