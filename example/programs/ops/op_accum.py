"""
Minimal STeP program exercising Accum (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn
from step_py.ops import Accum

from programs._op_test_common import (
    DEFAULT_SEED,
    LAYOUT_4X1,
    TILE_COL,
    TILE_ROW,
    TileStreamLayout,
    address_reader_grid,
    address_writer,
    seed_everything,
)

OUTPUT_STEM = "op_accum"

# Stream [1, 4, 1] with 32×32 tiles (underlying 128×32).
STREAM_LAYOUT: TileStreamLayout = LAYOUT_4X1


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader_grid(seed, layout=STREAM_LAYOUT)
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
