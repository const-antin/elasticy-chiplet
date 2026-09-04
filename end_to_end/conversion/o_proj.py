from typing import Dict
from networkx import MultiDiGraph

from end_to_end.attention.flashattn import build_flashattn_graph
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, init_fn, map_fn
from step_py.kernels.linear import Linear, LinearTileConfig
from dataclasses import dataclass
import random
from utils.draw_graph import save_graph_format
from utils.gold_checking import reconstruct_numpy
import numpy as np

from end_to_end.model_configs import *


def reshape_o_proj(
    step_graph: MultiDiGraph,
    input: Union[StepOps, Tuple[StepOps, int]],
    model_config: BaseModelConfig,
    sim_config,
    hidden_dim_tile: int,
    tile_b: int = 16,
    par_factor: int = 4,
    group_id: int = 0,
    use_linear: bool = False,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """
    [64,num_kv_heads] (tile:  [query_per_kvhead, HEAD])
    (retile streamify) => [64,num_kv_heads * query_per_kvhead] (tile: [1,HEAD])
    (retile col) => [64] (tile: [1, num_kv_heads * query_per_kvhead * HEAD])

    (reshape) => [4,16] (tile: [1, num_kv_heads * query_per_kvhead * HEAD])
    (retile row) => [4] (tile: [16, N_HEAAD * HEAD])
    (repeatstatic) => [4, HID//tile] (tile: [16,N_HEAD*HEAD])

    (OffchipLoad [N_HEAD*HEAD, HID]) => [4,1,HID//tile] (tile: [N_HEAD*HEAD, tile])
    (flatten) => [4,HID//tile] (tile: [N_HEAD*HEAD, tile])

    (Binarymap(matmul)) => [4,HID//tile] (tile: [16, tile])

    (retile col) => [4] (tile: [16, HID])
    """

    # RetileStreamify
    # input:  [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
    # output: [64,num_kv_heads * query_per_kvhead] (tile: [1,HEAD])
    streamify_queries = RetileStreamify(
        graph=step_graph,
        input=input,
        split_row=True,
        group_id=group_id,
    )

    # Accum (retile col)
    # input:  [64,num_kv_heads * query_per_kvhead] (tile: [1,HEAD])
    # output: [64] (tile: [1, num_kv_heads * query_per_kvhead * HEAD])
    tile_dtype = get_stream(streamify_queries).stream_dtype.tile_dtype

    accum_cols = Accum(
        graph=step_graph,
        input=streamify_queries,
        output_stream_dtype=Tile(
            tile_dtype=tile_dtype,
            shape=(
                1,
                model_config.num_heads * model_config.head_dim,
            ),
        ),
        fn=accum_fn.RetileCol(),
        init_fn=init_fn.Zero(
            shape=(1, 0),
            dtype=tile_dtype,
        ),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
        group_id=group_id,
    )

    # Reshape
    # input:  [64] (tile: [1, num_heads * head_dim])
    # output: [par_factor,tile_b] (tile: [1, num_heads * head_dim])
    reshape_16 = ReshapePadStream(
        graph=step_graph,
        input=accum_cols,
        chunk_size=tile_b,
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=None,
        have_pad_stream=False,
        group_id=group_id,
    )

    # Accum (retile row)
    # input:  [par_factor,tile_b] (tile: [1, num_heads * head_dim])
    # output: [par_factor] (tile: [tile_b, num_heads * head_dim])
    accum_rows_tile_dtype = get_stream(reshape_16).stream_dtype.tile_dtype
    tile_row_size = get_stream(reshape_16).shape[-1]
    accum_rows = Accum(
        graph=step_graph,
        input=reshape_16,
        output_stream_dtype=Tile(
            tile_dtype=accum_rows_tile_dtype,
            shape=(
                tile_row_size,
                model_config.num_heads * model_config.head_dim,
            ),
        ),
        fn=accum_fn.RetileRow(),
        init_fn=init_fn.Empty(
            shape=(0, model_config.num_heads * model_config.head_dim),
            dtype=accum_rows_tile_dtype,
        ),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
        group_id=group_id,
    )

    o_proj_weight = torch.randn(
        model_config.num_heads * model_config.head_dim, model_config.hidden_dim
    )

    if use_linear:
        # Linear expects an explicit trailing K-tile dimension and preserves
        # dimensions between its leading stream dimension and that K axis.
        linear_input = PromoteOuter(
            graph=step_graph,
            input=Reshape(
                graph=step_graph,
                input=accum_rows,
                chunk_size=1,
                reshape_rank=0,
                write_back_mu=False,
                group_id=group_id,
            ),
            group_id=group_id,
        )
        tiled_o_proj = Linear(
            step_graph=step_graph,
            input=linear_input,
            weight=o_proj_weight,
            tile_config=LinearTileConfig(
                m=tile_b,
                k=model_config.num_heads * model_config.head_dim,
                n=hidden_dim_tile,
            ),
            comp_bw=sim_config["compute_bw"]["matmul"],
            write_back_mu=False,
            par_dispatch=sim_config["par_dispatch"],
            weight_transposed=False,
            group_id=group_id,
            mock_bf16=sim_config["mock_bf16"],
        )
        matmul_o_proj = Flatten(
            step_graph,
            tiled_o_proj,
            min_rank=1,
            max_rank=2,
            group_id=group_id,
        )
    else:
        # ReepatStatic
        # input:  [4] (tile: [16, num_heads * head_dim])
        # output: [4, HID//tile] (tile: [16,num_heads * head_dim])
        repeat_input = RepeatStatic(
            graph=step_graph,
            input=accum_rows,
            repeat_factor=model_config.hidden_dim // hidden_dim_tile,
            group_id=group_id,
        )

        # Load weight for o_proj
        # output: [1,4,HID//tile] (tile: [N_HEAD*HEAD, tile])
        # (the leading 1 is LinearOffChipLoad's own mandatory outer dim, not
        # something we chose - no need to also ask for a redundant middle 1 in
        # out_shape_tiled/stride just to immediately flatten it back out)
        load_weight = LinearOffChipLoad(
            underlying=o_proj_weight,
            stride=(0, 1),
            out_shape_tiled=(par_factor, model_config.hidden_dim // hidden_dim_tile),
            tile_row=model_config.num_heads * model_config.head_dim,
            tile_col=hidden_dim_tile,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
            group_id=group_id,
        )

        # Flatten
        # input:  [1,4,HID//tile] (tile: [num_heads * head_dim, tile])
        # output: [4,HID//tile] (tile: [num_heads * head_dim, tile])
        flatten_weight1 = Flatten(step_graph, load_weight, 1, 2, group_id=group_id)

        # BinaryMap (matmul)
        # input (repeat_input):  [4,HID//tile] (tile: [16, num_heads * head_dim])
        # input (flatten_weight): [4,HID//tile] (tile: [num_heads * head_dim, tile])
        # output: [4,HID//tile] (tile: [16, tile])
        matmul_o_proj = BinaryMap(
            graph=step_graph,
            in1=repeat_input,
            in2=flatten_weight1,
            fn=map_fn.Matmul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["matmul"],
            group_id=group_id,
        )

    # Accum (retile col)
    # input:  [4,HID//tile] (tile: [16, tile])
    # output: [4] (tile: [16, HID])
    tile_dtype = get_stream(matmul_o_proj).stream_dtype.tile_dtype
    tile_row_size = get_stream(matmul_o_proj).stream_dtype.shape[0]
    final_o_proj = Accum(
        graph=step_graph,
        input=matmul_o_proj,
        output_stream_dtype=Tile(
            tile_dtype=tile_dtype,
            shape=(
                tile_row_size,
                model_config.hidden_dim,
            ),
        ),
        fn=accum_fn.RetileCol(),
        init_fn=init_fn.Zero(
            shape=(tile_row_size, 0),
            dtype=tile_dtype,
        ),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
        group_id=group_id,
    )

    return final_o_proj
