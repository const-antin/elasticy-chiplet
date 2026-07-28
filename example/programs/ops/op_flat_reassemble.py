"""
Minimal STeP program exercising FlatReassemble (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import FlatPartition, FlatReassemble, PromoteOuter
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

OUTPUT_STEM = "op_flat_reassemble"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    b = 2
    experts = 2
    step_graph: MultiDiGraph = MultiDiGraph()
    control = SelectGen(
        is_multihot=True,
        tensor=torch.nn.functional.one_hot(torch.tensor([0, 1]), num_classes=experts),
        n=experts,
    )
    data = torch.randn(b, COLS)
    load = address_reader(data, out_shape_tiled=(b, 1), tile_row=1, tile_col=COLS)
    parts = FlatPartition(
        step_graph,
        load,
        control,
        partition_rank=1,
        switch_cycles=[1] * experts,
        write_back_mu=True,
        num_consumers=experts,
    )
    parts.stream_list[0].shape = (1, 1)
    parts.stream_list[1].shape = (1, 1)
    merged = FlatReassemble(
        step_graph,
        [(parts, 0), (parts, 1)],
        control,
        reassemble_rank=1,
        switch_cycles=[1] * experts,
        write_back_mu=True,
    )
    address_writer(step_graph, merged)

    return infer_broadcast(step_graph)
