"""
Minimal STeP program exercising Bufferize (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.ops import Bufferize, RepeatStatic, Streamify

from programs._op_test_common import (
    DEFAULT_SEED,
    LAYOUT_4X1,
    TileStreamLayout,
    address_reader_grid,
    address_writer,
    seed_everything,
)

OUTPUT_STEM = "op_bufferize"

# Stream [1, 4, 1] with 32×32 tiles (underlying 128×32). Use LAYOUT_1X1 for [1, 1, 1].
STREAM_LAYOUT: TileStreamLayout = LAYOUT_4X1


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader_grid(seed, layout=STREAM_LAYOUT)
    buff = Bufferize(step_graph, load, rank=1)
    rpt = RepeatStatic(step_graph, buff, 4)
    tiles = Streamify(step_graph, rpt, [], rank=1)
    address_writer(step_graph, tiles)

    return infer_broadcast(step_graph)
