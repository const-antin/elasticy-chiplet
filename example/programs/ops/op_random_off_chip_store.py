"""
Minimal STeP program exercising RandomOffChipStore (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import RandomOffChipStore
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

OUTPUT_STEM = "op_random_off_chip_store"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    addrs = torch.arange(ROWS * COLS, dtype=torch.uint64).reshape(ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    waddr = address_reader(addrs, tile_row=1, tile_col=1, out_shape_tiled=(ROWS, COLS))
    wdata = address_reader(data)
    RandomOffChipStore(
        step_graph,
        underlying=data,
        wdata=wdata,
        waddr=waddr,
        tile_row=TILE_ROW,
        tile_col=TILE_COL,
        base_addr_byte=0,
        par_dispatch=1,
    )

    return infer_broadcast(step_graph)
