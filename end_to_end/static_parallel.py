from typing import Dict
from networkx import MultiDiGraph

from end_to_end.flashattn import build_flashattn_graph
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, init_fn, map_fn
from dataclasses import dataclass
import random
from utils.draw_graph import save_graph_format
from utils.gold_checking import reconstruct_numpy
import numpy as np

from end_to_end.model_configs import *


def build_static_par(
    step_graph: MultiDiGraph,
    model_config: BaseModelConfig,
    query: Union[
        StepOps, Tuple[StepOps, int]
    ],  # [1,B,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, head_dim])
    # [B*query_per_kvhead, D] (query_per_kvhead = 4 for Qwen, 8 for Mixtral)
    key: torch.Tensor,  # [B, D]
    value: torch.Tensor,  # [B, D]
    k_cache: torch.Tensor,  # [B * N, D]
    v_cache: torch.Tensor,  # [B * N, D]
    idx: torch.Tensor,  # [B]
    seq_len: torch.Tensor,  # [B]
    offset: torch.Tensor,  # [B]
    par_factor: int,
    metadata_fifo_depth: int,
    cache_write_back_fifo_depth: int,
    cache_row_offset_tiled: int,  # N
    tile_N: int,
    compute_bw: Dict[str, int],
    mock_bf16: bool = False,
    par_dispatch: int = 1,
    channel_dict: Dict[int, int] = {},
) -> List[Union[StepOps, Tuple[StepOps, int]]]:
    B = idx.shape[0]
    query_per_kvhead = model_config.query_per_kvhead
    head_dim = model_config.head_dim

    # ------------ Stage 1: Load the query, key, value, metadata ------------
    # output shape: [1, B, n_kv_head] (tile: [query_per_kvhead, D])
    load_q = query

    # output shape: [1, B, n_kv_head] (tile: [1, D])
    load_k = key

    # output shape: [1, B, n_kv_head] (tile: [1, D])
    load_v = value

    # output shape: [1, B] (tile: [1,1])
    load_idx = MetadataGen(
        tensor=idx,
    )

    # output shape: [1, B] (tile: [1,1])
    load_seq_len = MetadataGen(
        tensor=seq_len,
    )

    # output shape: [1, B] (tile: [1,1])
    load_offset = MetadataGen(
        tensor=offset,
    )

    # ------------ Stage 2: Generate control data for parallelization ------------
    # Don't need it for static parallelization

    # ------------ Stage 3: Partition data to parallelize ------------
    # input stream shape:   [1, B, n_kv_head] (tile: [query_per_kvhead, D])
    #                  =>   [B, n_kv_head] (tile: [query_per_kvhead, D])
    # output stream shape:  [B//par_factor,n_kv_head] x par_factor (tile: [query_per_kvhead, D])
    partition_query = Parallelize(
        graph=step_graph,
        input=Flatten(step_graph, load_q, 1, 2),
        parallelize_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    #                  =>   [B, n_kv_head] (tile: [1, D])
    # output stream shape:  [B//par_factor,n_kv_head] x par_factor (tile: [1, D])
    partition_key = Parallelize(
        graph=step_graph,
        input=Flatten(step_graph, load_k, 1, 2),
        parallelize_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    #       (after flatten) [B, n_kv_head]    (tile: [1, D])
    # output stream shape:  [B//par_factor,n_kv_head] x par_factor (tile: [1, D])
    partition_value = Parallelize(
        graph=step_graph,
        input=Flatten(step_graph, load_v, 1, 2),
        parallelize_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    # output stream shape:  [B//par_factor] x par_factor (tile: [1, 1])
    partition_idx = Parallelize(
        graph=step_graph,
        input=Flatten(graph=step_graph, input=load_idx, min_rank=0, max_rank=1),
        parallelize_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    # output stream shape:  [B//par_factor] x par_factor (tile: [1, 1])
    partition_seq_len = Parallelize(
        graph=step_graph,
        input=Flatten(graph=step_graph, input=load_seq_len, min_rank=0, max_rank=1),
        parallelize_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    # output stream shape:  [B//par_factor] x par_factor (tile: [1, 1])
    partition_offset = Parallelize(
        graph=step_graph,
        input=Flatten(graph=step_graph, input=load_offset, min_rank=0, max_rank=1),
        parallelize_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )

    broadcast_idx_list = [
        Broadcast(graph=step_graph, input=(partition_idx, i), num_consumers=4)
        for i in range(par_factor)
    ]
    broadcast_seq_len_list = [
        Broadcast(graph=step_graph, input=(partition_seq_len, i), num_consumers=6)
        for i in range(par_factor)
    ]
    broadcast_offset_list = [
        Broadcast(graph=step_graph, input=(partition_offset, i), num_consumers=2)
        for i in range(par_factor)
    ]
    for i in range(par_factor):
        channel_dict[broadcast_idx_list[i].instance_id] = metadata_fifo_depth
        channel_dict[broadcast_seq_len_list[i].instance_id] = metadata_fifo_depth
        channel_dict[broadcast_offset_list[i].instance_id] = metadata_fifo_depth

    output_list = []
    for i in range(par_factor):
        # It returns the output stream of RandomOffChipLoad reading the K cache and
        # the output stream for the attentio output
        # We ignore the k_cache output as we're doing static parallelization.
        # The k_cache is connected to a node, so this won't result into disconnected receiver
        _, output_stream = build_flashattn_graph(
            par_region_idx=i,
            step_graph=step_graph,
            model_config=model_config,
            query=(
                partition_query,
                i,
            ),  # [B//par_factor, num_kv_heads] (tile: [query_per_kvhead,D])
            key=(partition_key, i),  # [B//par_factor,num_kv_heads]    (tile: [1,D])
            value=(partition_value, i),  # [B//par_factor,num_kv_heads]    (tile: [1,D])
            k_cache_underlying=k_cache,
            v_cache_underlying=v_cache,
            idx_metadata=broadcast_idx_list[i],
            seq_len_metadata=broadcast_seq_len_list[i],
            offset_metadata=broadcast_offset_list[i],
            cache_row_offset_tiled=cache_row_offset_tiled,
            tile_N=tile_N,
            cache_write_back_fifo_depth=cache_write_back_fifo_depth,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
            compute_bw=compute_bw,
            channel_dict=channel_dict,
        )
        output_list.append(output_stream)

    return output_list


def reshape_o_proj(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config: BaseModelConfig,
    sim_config,
    hidden_dim_tile: int,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """
    4 x [16,num_kv_heads] (tile: [query_per_kvhead, HEAD]
    (static reassemble) => [64,num_kv_heads] (tile:  [query_per_kvhead, HEAD])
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
    # Eager Merge
    # input:  4 x [16,num_kv_heads] (tile: [query_per_kvhead, HEAD]
    # output:     [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
    merge_inputs = StaticReassemble(
        graph=step_graph,
        inputs=inputs,
        merge_rank=1,
        switch_cycles=[1] * 4,
    )
    # merge_inputs.data_stream().shape = (64, model_config.num_kv_heads)

    # RetileStreamify
    # input:  [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
    # output: [64,num_kv_heads * query_per_kvhead] (tile: [1,HEAD])
    streamify_queries = RetileStreamify(
        graph=step_graph,
        input=merge_inputs,
        split_row=True,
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
    )

    # Reshape
    # input:  [64] (tile: [1, num_heads * head_dim])
    # output: [4,16] (tile: [1, num_heads * head_dim])
    reshape_16 = ReshapePadStream(
        graph=step_graph,
        input=accum_cols,
        chunk_size=16,
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=None,
        have_pad_stream=False,
    )

    # Accum (retile row)
    # input:  [4,16] (tile: [1, num_heads * head_dim])
    # output: [4] (tile: [16, num_heads * head_dim])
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
    )

    # ReepatStatic
    # input:  [4] (tile: [16, num_heads * head_dim])
    # output: [4, HID//tile] (tile: [16,num_heads * head_dim])
    repeat_input = RepeatStatic(
        graph=step_graph,
        input=accum_rows,
        repeat_factor=model_config.hidden_dim // hidden_dim_tile,
    )

    # Load weight for o_proj
    # output: [1,4,1,HID//tile] (tile: [N_HEAD*HEAD, tile])
    load_weight = LinearOffChipLoad(
        underlying=torch.randn(
            model_config.num_heads * model_config.head_dim, model_config.hidden_dim
        ),
        stride=(0, 1, 1),
        out_shape_tiled=(4, 1, model_config.hidden_dim // hidden_dim_tile),
        tile_row=model_config.num_heads * model_config.head_dim,
        tile_col=hidden_dim_tile,
        par_dispatch=sim_config["par_dispatch"],
        mock_bf16=sim_config["mock_bf16"],
    )

    # Flatten
    # input:  [4,1,HID//tile] (tile: [num_heads * head_dim, tile])
    # output: [4,HID//tile] (tile: [num_heads * head_dim, tile])
    flatten_weight0 = Flatten(step_graph, load_weight, 2, 3)
    flatten_weight1 = Flatten(step_graph, flatten_weight0, 0, 1)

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
    )

    return final_o_proj
