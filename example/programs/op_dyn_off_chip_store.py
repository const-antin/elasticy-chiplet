"""
Minimal STeP program exercising DynOffChipStore (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import DynOffChipStore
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

OUTPUT_STEM = "op_dyn_off_chip_store"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed)
    shape_path = Path(__file__).resolve().parent / "_dyn_shapes" / "op_dyn_off_chip_store.json"
    write_shape_json(shape_path, data.shape)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    DynOffChipStore(
        step_graph,
        load,
        shape_file_name=str(shape_path.with_suffix("")),
        par_dispatch=1,
        store_file_name="output",
    )

    return infer_broadcast(step_graph)
