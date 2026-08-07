"""
Minimal STeP program exercising RetileCol (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.functions import accum_fn, init_fn
from step_py.ops import Accum, Tile, get_stream

from programs._op_test_common import (
    DEFAULT_SEED,
    address_reader,
    address_writer,
    rand_matrix,
    seed_everything,
)

OUTPUT_STEM = "op_retile_col"

# Stream [1, 8, 2, 1]: 8 broadcast groups, each a 2x1 grid of TILE_ROW x TILE_COL tiles
# (underlying 2*TILE_ROW x TILE_COL). accum_rank=2 retiles each group's 2x1 tiles into a
# single TILE_ROW x (2*TILE_COL) tile.
BATCH = 32
ACCUM_FACTOR = 2
OUT_SHAPE_TILED = (BATCH, ACCUM_FACTOR)
TILE_ROW = 16
TILE_COL = 64


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)

    data = rand_matrix(seed, rows=2 * TILE_ROW, cols=TILE_COL)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(
        data,
        out_shape_tiled=OUT_SHAPE_TILED,
        stride=(0, 1, 1),
        tile_row=TILE_ROW,
        tile_col=TILE_COL
    )

    tile_dtype = get_stream(load).stream_dtype.tile_dtype
    out = Accum(
        step_graph,
        load,
        output_stream_dtype=Tile(tile_dtype=tile_dtype, shape=(TILE_ROW, ACCUM_FACTOR * TILE_COL)),
        fn=accum_fn.RetileCol(),
        init_fn=init_fn.Zero(shape=(TILE_ROW, 0), dtype=tile_dtype),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=1024,
    )
    address_writer(step_graph, out)

    return infer_broadcast(step_graph)
