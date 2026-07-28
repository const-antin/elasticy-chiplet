"""
Minimal STeP program exercising DynLinearOffChipLoad.

Graph: LinearOffChipLoad (static AR) → DynLinearOffChipLoad → OffChipStore (AW).

The static load stages ``input.npy`` / ``input.json`` for the dyn load (name-based link).
Both loads share the same tiled layout.
"""

from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.ops import DynLinearOffChipLoad, LinearOffChipLoad
from step_py.utility_ops import ConsumerContext

from programs._op_test_common import (
    DEFAULT_SEED,
    LAYOUT_1X1,
    TileStreamLayout,
    address_reader_grid,
    address_writer,
    rand_matrix_for_layout,
    save_dyn_input_bundle,
    seed_everything,
)

OUTPUT_STEM = "op_dyn_linear_off_chip_load"

INPUT_TENSOR_NAME = "input"
STREAM_LAYOUT: TileStreamLayout = LAYOUT_1X1


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix_for_layout(seed, STREAM_LAYOUT)
    save_dyn_input_bundle(Path("."), INPUT_TENSOR_NAME, data)

    step_graph: MultiDiGraph = MultiDiGraph()

    # Static AddressReader: same tensor/tiles as the dyn load will use.
    static_load: LinearOffChipLoad = address_reader_grid(
        seed, layout=STREAM_LAYOUT, tensor=data
    )
    ConsumerContext(step_graph, static_load)

    dyn_load = DynLinearOffChipLoad(
        input_tensor_name=INPUT_TENSOR_NAME,
        tensor_shape_tiled=STREAM_LAYOUT.out_shape_tiled,
        dtype=torch.float32,
        tile_row=STREAM_LAYOUT.tile_row,
        tile_col=STREAM_LAYOUT.tile_col,
        par_dispatch=1,
    )
    step_graph.add_node(dyn_load)

    address_writer(step_graph, dyn_load)

    return infer_broadcast(step_graph)
