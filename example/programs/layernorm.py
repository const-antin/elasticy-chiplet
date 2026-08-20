"""Layer normalization example.

Demonstrates a complete layer norm computation with mean and variance normalization.
Imports from step_tl/tests/test_elasticy_full_decoder.py.
"""

from networkx import MultiDiGraph
import torch
import numpy as np

from rewrite.broadcast import infer_broadcast
from step_py.ops import LinearOffChipLoad, OffChipStore
from tests.test_elasticy_full_decoder import (
    build_layernorm,
    n, d, tile_n, tile_d,
    LAYERNORM_1_0, LAYERNORM_1_1,
    par_dispatch,
)

OUTPUT_STEM = "layernorm"
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    """Build layer norm graph."""
    torch.manual_seed(seed)
    np.random.seed(seed)

    x_tensor = torch.randn(n, d)
    step_graph = MultiDiGraph()

    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_0,
    )
    xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_1,
    )

    ln_x = build_layernorm(
        step_graph=step_graph,
        input_stream=x,
        buff_front=False,
        buff_end=True,
        group_id=LAYERNORM_1_0,
        n=n,
        d_qkv=d,
        tile_n=tile_n,
        tile_d_qkv=tile_d,
    )
    ln_xt = build_layernorm(
        step_graph=step_graph,
        input_stream=xt,
        buff_front=False,
        buff_end=True,
        group_id=LAYERNORM_1_1,
        n=n,
        d_qkv=d,
        tile_n=tile_n,
        tile_d_qkv=tile_d,
    )

    OffChipStore(
        graph=step_graph,
        input=ln_x,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=LAYERNORM_1_0,
    )
    OffChipStore(
        graph=step_graph,
        input=ln_xt,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=LAYERNORM_1_1,
    )

    return infer_broadcast(step_graph)
