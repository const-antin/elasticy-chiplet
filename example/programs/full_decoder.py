"""Full transformer decoder block example.

Combines attention and SwiGLU MLP components with residual connections and layer norms.
Demonstrates a complete transformer decoder layer with all subcomponents.
Imports from step_tl/tests/test_elasticy_full_decoder.py.
"""

from networkx import MultiDiGraph
import torch
import numpy as np

from rewrite.broadcast import infer_broadcast
from step_py.ops import LinearOffChipLoad, OffChipStore, Bufferize, Streamify, UnaryMap, BinaryMap
from step_py.functions import map_fn
from step_py.kernels.linear import Linear, LinearTileConfig
from tests.test_elasticy_full_decoder import (
    build_layernorm,
    build_prefill_attention,
    n, d, d_qkv, tile_n, tile_d, tile_d_qkv, tile_intermediate,
    LAYERNORM_1_0, LAYERNORM_1_1, QK_GEN, OUT_PROJ, RESIDUAL,
    LAYERNORM_2, GATE_LINEAR, UP_LINEAR, ACT, DOWN_LINEAR, RESIDUAL_2,
    par_dispatch, GATE_UP_COMPUTE_BW, MULT_COMPUTE_BW, DOWN_COMPUTE_BW, ACT_FN_COMPUTE_BW,
    w_gate, w_up, w_down,
)

OUTPUT_STEM = "full_decoder"
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    """Build full transformer decoder block graph."""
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

    buff_ln_x = Bufferize(step_graph, ln_x, 1, group_id=QK_GEN)
    broadcasted_ln_x = Streamify(step_graph, buff_ln_x, [d_qkv // tile_d_qkv], 1, group_id=QK_GEN)

    self_attn = build_prefill_attention(
        step_graph=step_graph, input_stream=broadcasted_ln_x, input_stream_t=ln_xt
    )

    out_proj = Linear(
        step_graph=step_graph,
        input=self_attn,
        weight=torch.randn(d_qkv, d),
        tile_config=LinearTileConfig(tile_n, tile_d_qkv, tile_d),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=OUT_PROJ,
    )

    buff_residual_x = Bufferize(step_graph, x, 2, group_id=RESIDUAL)
    residual_x = Streamify(step_graph, buff_residual_x, [], 2, group_id=RESIDUAL)

    residual_add_1 = BinaryMap(
        step_graph,
        out_proj,
        residual_x,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL,
    )

    ln_x_2 = build_layernorm(
        step_graph=step_graph,
        input_stream=residual_add_1,
        buff_front=False,
        buff_end=True,
        group_id=LAYERNORM_2,
        n=n,
        d_qkv=d,
        tile_n=tile_n,
        tile_d_qkv=tile_d,
    )

    gate = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_gate,
        tile_config=LinearTileConfig(tile_n, tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=GATE_LINEAR,
    )
    up = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_up,
        tile_config=LinearTileConfig(tile_n, tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=UP_LINEAR,
    )

    act_gate = UnaryMap(
        graph=step_graph,
        input=gate,
        fn=map_fn.Silu(),
        write_back_mu=False,
        compute_bw=ACT_FN_COMPUTE_BW,
        group_id=ACT,
    )

    proj = BinaryMap(step_graph, act_gate, up, map_fn.Mul(), False, MULT_COMPUTE_BW, ACT)

    down = Linear(
        step_graph=step_graph,
        input=proj,
        weight=w_down,
        tile_config=LinearTileConfig(tile_n, tile_intermediate, tile_d),
        comp_bw=DOWN_COMPUTE_BW,
        write_back_mu=True,
        par_dispatch=par_dispatch,
        group_id=DOWN_LINEAR,
    )

    buff_residual_x_2 = Bufferize(step_graph, residual_add_1, 2, group_id=RESIDUAL_2)
    residual_x_2 = Streamify(step_graph, buff_residual_x_2, [], 2, group_id=RESIDUAL_2)

    residual_add_2 = BinaryMap(
        step_graph,
        down,
        residual_x_2,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL_2,
    )

    OffChipStore(
        graph=step_graph,
        input=residual_add_2,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=RESIDUAL_2,
    )

    return infer_broadcast(step_graph)
