from typing import Dict, List, Tuple, Union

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
from end_to_end.model_configs import BaseModelConfig


def build_dynamic_par(
    step_graph: MultiDiGraph,
    model_config,
    query: Union[
        StepOps, Tuple[StepOps, int]
    ],  # [1,B,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, head_dim])
    key: Union[StepOps, Tuple[StepOps, int]],  # [1,B,N_KV_HEAD] (tile: [1, head_dim])
    value: Union[StepOps, Tuple[StepOps, int]],  # [1,B,N_KV_HEAD] (tile: [1, head_dim])
    k_cache: torch.Tensor,  # [B * N, N_KV_HEAD, D]
    v_cache: torch.Tensor,  # [B * N, N_KV_HEAD, D]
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
) -> List[RandomOffChipStore]:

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
    # The EagerMerge node receives a feedback stream that creates a cycle in the graph
    # To construct this, we instantiate the EagerMerge with mock streams first and then
    # replace it with the real streams after the graph is constructed.
    # num_req_region{i} = number of request routed to region i
    req_per_region = [DynDim(f"num_req_region{i}") for i in range(par_factor)]
    mock_input_list = [
        MockStreamOp(
            stream=Stream(
                stream_dtype=Tile(tile_dtype=Uint64(), shape=(1, 1)),
                shape=(req_per_region[i],),
            )
        )
        for i in range(par_factor)
    ]

    # input stream shape: [D0,], [D1,], ... [D_{par_factor-1},] (tile: [1,1])
    # output stream shape: [Σ(D_i),] (=[B,]) (tile: [1,1])
    eager_merge = EagerMerge(
        graph=step_graph,
        inputs=mock_input_list,
        input_rank=0,
    )
    sink_eager_merge_data = ConsumerContext(
        graph=step_graph, input=eager_merge.data_tuple()
    )

    get_stream(eager_merge.select_tuple()).shape = (B,)

    # output stream shape: [B] (dtype: multihot)
    control_for_partition_eagermerge = Flatten(
        graph=step_graph,
        input=SelectGen(
            is_multihot=True,
            tensor=torch.nn.functional.one_hot(  # pylint: disable=not-callable
                torch.cat(
                    [
                        torch.ones(B - par_factor, dtype=torch.long),
                        torch.zeros(par_factor, dtype=torch.long),
                    ]
                ),
                num_classes=2,
            ),
            n=2,
        ),
        min_rank=0,
        max_rank=1,
    )

    # input stream shape: [B] (dtype: multihot)
    # control stream shape: [B] (dtype: multihot)
    # output stream shape:
    # - 0: [par_factor] (dtype: multihot)
    # - 1: [B - par_factor] (dtype: multihot)
    partition_eager_merge = FlatPartition(
        graph=step_graph,
        input=eager_merge.select_tuple(),
        control=control_for_partition_eagermerge,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
    )
    sink_last_iter = ConsumerContext(graph=step_graph, input=(partition_eager_merge, 0))
    get_stream((partition_eager_merge, 1)).shape = (B - par_factor,)
    print(
        f"get_stream((partition_eager_merge, 1)): {get_stream((partition_eager_merge, 1)).shape}"
    )

    # output stream shape: [par_factor] (dtype: multihot)
    initial_round_robin = Flatten(
        graph=step_graph,
        input=SelectGen(
            is_multihot=True,
            tensor=torch.nn.functional.one_hot(  # pylint: disable=not-callable
                torch.arange(par_factor), num_classes=par_factor
            ),
            n=par_factor,
        ),
        min_rank=0,
        max_rank=1,
    )

    # output stream shape: [1,B] (dtype: multihot)
    control_for_reassemble_eagermerge = SelectGen(
        is_multihot=True,
        tensor=torch.nn.functional.one_hot(  # pylint: disable=not-callable
            torch.cat(
                [
                    torch.zeros(par_factor, dtype=torch.long),
                    torch.ones(B - par_factor, dtype=torch.long),
                ]
            ),
            num_classes=2,
        ),
        n=2,
    )

    # input stream shape
    #   - [par_factor,]     (dtype: multihot)
    #   - [B - par_factor,] (dtype: multihot)
    # control stream shape: [1,B] (dtype: multihot)
    # output stream shape: [1,B,1] (dtype: multihot)
    raw_reassemble_eagermerge = FlatReassemble(
        graph=step_graph,
        inputs=[initial_round_robin, (partition_eager_merge, 1)],
        control=control_for_reassemble_eagermerge,
        reassemble_rank=0,
        switch_cycles=[1, 1],
        write_back_mu=False,
    )

    # Replace the dyn dim in the output of reassemble as we know all the elements
    # in the control stream is one hot.
    raw_reassemble_eagermerge.stream.shape = raw_reassemble_eagermerge.stream.shape[
        :-1
    ] + (1,)

    # input stream shape:  [1,B, 1] (dtype: multihot)
    # output stream shape: [1,B] (dtype: multihot)
    reassemble_eager_merge = Flatten(
        graph=step_graph,
        input=raw_reassemble_eagermerge,
        min_rank=0,
        max_rank=1,
    )

    # ------------ Stage 3: Partition data to parallelize ------------
    # input stream shape:   [1, B, n_kv_head] (tile: [query_per_kvhead, D])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0,n_kv_head], [D1,n_kv_head], ... [D_{par_factor-1},n_kv_head] (tile: [query_per_kvhead, D])
    partition_query = FlatPartition(
        graph=step_graph,
        input=load_q,
        control=reassemble_eager_merge,
        partition_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_query.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0,n_kv_head], [D1,n_kv_head], ... [D_{par_factor-1},n_kv_head] (tile: [1,D])
    partition_key = FlatPartition(
        graph=step_graph,
        input=load_k,
        control=reassemble_eager_merge,
        partition_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_key.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0,n_kv_head], [D1,n_kv_head], ... [D_{par_factor-1},n_kv_head] (tile: [1,D])
    partition_value = FlatPartition(
        graph=step_graph,
        input=load_v,
        control=reassemble_eager_merge,
        partition_rank=1,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_value.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

    # input stream shape:   [1, B] (tile: [1,1])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0], [D1], ... [D_{par_factor-1}] (tile: [1,1])
    partition_idx = FlatPartition(
        graph=step_graph,
        input=load_idx,
        control=reassemble_eager_merge,
        partition_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_idx.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

    # input stream shape:   [1, B] (tile: [1,1])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0], [D1], ... [D_{par_factor-1}] (tile: [1,1])
    partition_seq_len = FlatPartition(
        graph=step_graph,
        input=load_seq_len,
        control=reassemble_eager_merge,
        partition_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_seq_len.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

    # input stream shape:   [1, B] (tile: [1,1])
    # control stream shape: [1, B] (dtype: multihot)
    # output stream shape:  [D0], [D1], ... [D_{par_factor-1}] (tile: [1,1])
    partition_offset = FlatPartition(
        graph=step_graph,
        input=load_offset,
        control=reassemble_eager_merge,
        partition_rank=0,
        switch_cycles=[1] * par_factor,
        write_back_mu=False,
        num_consumers=par_factor,
    )
    for stream, dyn_dim in zip(partition_offset.stream_list, req_per_region):
        stream.shape = (dyn_dim,) + stream.shape[1:]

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

    k_cache_loader_list = []
    output_list = []
    for i in range(par_factor):
        k_cache_loader, store_output = build_flashattn_graph(
            par_region_idx=i,
            step_graph=step_graph,
            model_config=model_config,
            query=(partition_query, i),
            key=(partition_key, i),
            value=(partition_value, i),
            k_cache_underlying=k_cache,
            v_cache_underlying=v_cache,
            idx_metadata=broadcast_idx_list[i],
            seq_len_metadata=broadcast_seq_len_list[i],
            offset_metadata=broadcast_offset_list[i],
            cache_row_offset_tiled=cache_row_offset_tiled,
            cache_write_back_fifo_depth=cache_write_back_fifo_depth,
            tile_N=tile_N,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
            compute_bw=compute_bw,
            channel_dict=channel_dict,
        )
        k_cache_loader_list.append(k_cache_loader)
        output_list.append(store_output)

    k_cache_signal_list = [
        Accum(
            graph=step_graph,
            input=k_cache_loader,
            output_stream_dtype=Tile(tile_dtype=Uint64(), shape=(1, 1)),
            fn=accum_fn.SignalReqAllRead(),
            init_fn=init_fn.Zero(shape=(1, 1), dtype=Uint64()),
            accum_rank=2,
            write_back_mu=False,
            compute_bw=0,
        )
        for k_cache_loader in k_cache_loader_list
    ]
    eager_merge.replace_full_input(step_graph, k_cache_signal_list)

    return output_list, reassemble_eager_merge


def reshape_o_proj(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config: BaseModelConfig,
    sim_config,
    hidden_dim_tile: int,
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], Union[StepOps, Tuple[StepOps, int]]]:
    """
    4 x [Dyn,num_kv_heads] (tile: [query_per_kvhead, HEAD]
    (eager merge) => [64,num_kv_heads] (tile:  [query_per_kvhead, HEAD])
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
    # input:  4 x [Dyn,num_kv_heads] (tile: [query_per_kvhead, HEAD]
    # output:     [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
    eager_merge_inputs = EagerMerge(
        graph=step_graph,
        inputs=inputs,
        input_rank=1,
    )
    eager_merge_inputs.data_stream().shape = (64, model_config.num_kv_heads)

    # RetileStreamify
    # input:  [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
    # output: [64,num_kv_heads * query_per_kvhead] (tile: [1,HEAD])
    streamify_queries = RetileStreamify(
        graph=step_graph,
        input=eager_merge_inputs.data_tuple(),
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

    return final_o_proj, eager_merge_inputs.select_tuple()
