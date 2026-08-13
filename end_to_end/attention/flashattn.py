from types import NoneType
from networkx import MultiDiGraph
from typing import Dict, Union, Tuple, List
from itertools import count

from step_py.functions import accum_fn, map_accum_fn, map_fn, init_fn
from step_py.ops import *
from step_py.utility_ops import *


def build_flashattn_graph(
    par_region_idx: int,
    step_graph: MultiDiGraph,
    model_config,
    query: Union[
        StepOps, Tuple[StepOps, int]
    ],  # [DynB,num_kv_heads]  (tile: [query_per_kvhead,D])
    key: Union[StepOps, Tuple[StepOps, int]],  # [DynB,num_kv_heads]    (tile: [1,D])
    value: Union[StepOps, Tuple[StepOps, int]],  # [DynB,num_kv_heads]  (tile: [1,D])
    k_cache_underlying: torch.Tensor,  # [batch, maxN, num_kv_heads, head_dim]
    v_cache_underlying: torch.Tensor,  # [batch, maxN, num_kv_heads, head_dim]
    idx_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node (3 copies)
    seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node (3 copies)
    offset_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    cache_row_offset_tiled: int,
    tile_N: int,
    cache_write_back_fifo_depth: int,
    par_dispatch: int,
    mock_bf16: bool,
    compute_bw: Dict[str, int],
    channel_dict: Dict[int, int],
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], StepOps]:
    """
    Dimensions:
    - DynB: batch dimension (= dimension for requests routed to this region) (dynamic regular)
    - D: head dimension (static)
    - DynN: tiled sequence length dimension (dynamic ragged)


    Tile sizes:
    - D: tile size for the head dimension (static)
         (As it is a static dim, we use an integer for both the dimension and tile size)
    - tileN: tile size for the sequence length dimension (static)


    Inputs:
    - query:    [DynB,num_kv_heads]       (tile: [query_per_kvhead,D])
    - key:      [DynB,num_kv_heads]       (tile: [1,D])
    - value:    [DynB,num_kv_heads]       (tile: [1,D])

    - idx_metadata:     [DynB] (tile: [1,1])
        - contains the index of the incoming q,k,v
        - Broadcast node with 3 copies: 1 repeated by num_kv_heads and reused
          (via a further internal broadcast) for the K and V CacheReadAddrGen
          calls, and 2 consumed raw by the K and V cache write-back address
          computations.

    - seq_len_metadata: [DynB] (tile: [1,1])
        - contains the number of tiles for each request (the tile number considers having space for appending the new key, value)
        - Broadcast node with 3 copies: 1 repeated by num_kv_heads and reused
          (via a further internal broadcast) for the K/V CacheReadAddrGen and
          K/V FilterLastTile calls, and 2 consumed raw by the K and V cache
          write-back address computations.

    - offset_metadata:  [DynB] (tile: [1,1])
        - contains the offset of the incoming q,k,v
        - Used in two places (i.e., the length of the list should be 2)
            - Appending the new key and value to the last tile (2 - one each for K and V)


    Outputs:
    - output:   [DynB, 1] (tile: [num_kv_heads * query_per_kvhead,D])
    """

    idx_len_counter = count(start=0)
    seq_len_counter = count(start=0)
    offset_counter = count(start=0)
    # print(next(counter))  # 0
    # print(next(counter))  # 1

    # idx/seq_len each need a copy repeated by num_kv_heads for the K and V
    # CacheReadAddrGen calls; seq_len additionally needs it for the K and V
    # FilterLastTile calls. Repeat once and broadcast the result instead of
    # repeating separately per consumer.
    idx_repeated = Broadcast(
        graph=step_graph,
        input=RepeatStatic(
            step_graph,
            (idx_metadata, next(idx_len_counter)),
            repeat_factor=model_config.num_kv_heads,
        ),
        num_consumers=2,
    )
    seq_len_repeated = Broadcast(
        graph=step_graph,
        input=RepeatStatic(
            step_graph,
            (seq_len_metadata, next(seq_len_counter)),
            repeat_factor=model_config.num_kv_heads,
        ),
        num_consumers=4,
    )
    idx_repeated_counter = count(start=0)
    seq_len_repeated_counter = count(start=0)

    # ------------ Stage 1: Load K cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])

    # input shape (idx): [DynB, num_kv_heads] (tile: [1,1])
    # input shape (seq_len): [DynB,num_kv_heads] (tile: [1,1])

    # output shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    k_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=(idx_repeated, next(idx_repeated_counter)),
        seq_len=(seq_len_repeated, next(seq_len_repeated_counter)),
        row_offset=cache_row_offset_tiled,
    )

    # input shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    k_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=k_cache_underlying,
        raddr=k_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
    )

    # ------------ Stage 2: Append the new key to the last tile ------------
    # input shape: [DynB, num_kv_heads] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    control_for_partition_key = FilterLastTile(
        graph=step_graph,
        input=(seq_len_repeated, next(seq_len_repeated_counter)),
    )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_key.stream.shape = control_for_partition_key.stream.shape[
        :-1
    ] + (k_cache.stream.shape[-1],)

    # input shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB * num_kv_heads] (tile: [tileN,D])
    #               [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    partition_key = FlatPartition(
        graph=step_graph,
        input=k_cache,
        control=control_for_partition_key,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
    )

    # partition_key: [DynB * num_kv_heads] (tile: [tileN,D])
    # offset_metadata: [DynB * num_kv_heads] (tile: [1,1])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    set_offset_k = BinaryMap(
        graph=step_graph,
        in1=(partition_key, 0),
        in2=Flatten(
            step_graph,
            RepeatStatic(
                step_graph,
                (offset_metadata, next(offset_counter)),
                repeat_factor=model_config.num_kv_heads,
            ),
            min_rank=0,
            max_rank=1,
        ),
        fn=map_fn.SetOffset(),
        write_back_mu=False,
        compute_bw=0,
    )

    # key: [DynB,num_kv_heads]    (tile: [1,D])
    # set_offset_k: [DynB * num_kv_heads] (tile: [tileN,D])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    append_k = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_offset_k,
            in2=Flatten(
                graph=step_graph,
                input=key,
                min_rank=0,
                max_rank=1,
            ),
            fn=map_fn.RowWiseAppend(),
            write_back_mu=False,
            compute_bw=0,
        ),
        num_consumers=2,
    )

    # input 1: [DynB * num_kv_heads] (tile: [tileN,D])
    # input 2: [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB, num_kv_heads, DynN, new_dyn_dim] (tile: [tileN,D])
    appended_k_cache = FlatReassemble(
        graph=step_graph,
        inputs=[(append_k, 0), (partition_key, 1)],
        control=control_for_partition_key,
        reassemble_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
    )

    # Replace the dyn dim in the output of reassemble as we know all the elements
    # in the control stream is one hot.
    appended_k_cache.stream.shape = appended_k_cache.stream.shape[:-1] + (1,)

    # input shape: [DynB, num_kv_heads, DynN, 1] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    formatted_k_cache = Flatten(
        graph=step_graph,
        input=appended_k_cache,
        min_rank=0,
        max_rank=1,
    )

    # ------------ Stage 3: Wrte back the last tile with the new key and value appended to the KV cache ------------
    # input: [DynB] (tile: [1,1])
    # output: [DynB, num_kv_heads] (tile: [1,1])
    k_cache_write_back_addr = RepeatStatic(
        step_graph,
        BinaryMap(
            graph=step_graph,
            in1=(idx_metadata, next(idx_len_counter)),
            in2=(seq_len_metadata, next(seq_len_counter)),
            fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
            write_back_mu=False,
            compute_bw=0,
        ),
        repeat_factor=model_config.num_kv_heads,
    )

    # input: [DynB * num_kv_heads] (tile: [tileN,D])
    k_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_k, 1),
        num_consumers=1,
    )

    channel_dict[k_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

    # wdata: [DynB * num_kv_heads] (tile: [tileN,D])
    # waddr: [DynB * num_kv_heads] (tile: [1,1])
    k_cache_write_back = RandomOffChipStore(
        graph=step_graph,
        underlying=k_cache_underlying,
        waddr=k_cache_write_back_addr,
        wdata=(k_cache_to_write_back, 0),
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        buffer_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        has_done_stream=False,
    )

    # _sink_k_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=k_cache_write_back
    # )

    # ------------ Stage 4: Load V cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])

    # input shape (idx): [DynB, num_kv_heads] (tile: [1,1])
    # input shape (seq_len): [DynB,num_kv_heads] (tile: [1,1])

    # output shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    v_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=(idx_repeated, next(idx_repeated_counter)),
        seq_len=(seq_len_repeated, next(seq_len_repeated_counter)),
        row_offset=cache_row_offset_tiled,
    )
    v_cache_load_addr.stream.shape = k_cache_load_addr.stream.shape

    # input shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    v_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=v_cache_underlying,
        raddr=v_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
    )

    # ------------ Stage 5: Append the new value to the last tile ------------
    # input shape:  [DynB, num_kv_heads] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    control_for_partition_value = FilterLastTile(
        graph=step_graph,
        input=(seq_len_repeated, next(seq_len_repeated_counter)),
    )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_value.stream.shape = control_for_partition_value.stream.shape[
        :-1
    ] + (v_cache.stream.shape[-1],)

    # input shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB * num_kv_heads] (tile: [tileN,D])
    #               [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    partition_value = FlatPartition(
        graph=step_graph,
        input=v_cache,
        control=control_for_partition_value,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
    )

    # partition_key: [DynB * num_kv_heads] (tile: [tileN,D])
    # offset_metadata: [DynB * num_kv_heads] (tile: [1,1])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    set_offset_v = BinaryMap(
        graph=step_graph,
        in1=(partition_value, 0),
        in2=Flatten(
            step_graph,
            RepeatStatic(
                step_graph,
                (offset_metadata, next(offset_counter)),
                repeat_factor=model_config.num_kv_heads,
            ),
            min_rank=0,
            max_rank=1,
        ),
        fn=map_fn.SetOffset(),
        write_back_mu=False,
        compute_bw=0,
    )

    # key: [DynB,num_kv_heads]    (tile: [1,D])
    # set_offset_k: [DynB * num_kv_heads] (tile: [tileN,D])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    append_v = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_offset_v,
            in2=Flatten(
                graph=step_graph,
                input=value,
                min_rank=0,
                max_rank=1,
            ),
            fn=map_fn.RowWiseAppend(),
            write_back_mu=False,
            compute_bw=0,
        ),
        num_consumers=2,
    )

    # input 1: [DynB * num_kv_heads] (tile: [tileN,D])
    # input 2: [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB, num_kv_heads, DynN, new_dyn_dim] (tile: [tileN,D])
    appended_v_cache = FlatReassemble(
        graph=step_graph,
        inputs=[(append_v, 0), (partition_value, 1)],
        control=control_for_partition_value,
        reassemble_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
    )

    # Replace the dyn dim in the output of reassemble as we know all the elements
    # in the control stream is one hot.
    appended_v_cache.stream.shape = appended_v_cache.stream.shape[:-1] + (1,)

    # input shape: [DynB, num_kv_heads, DynN, 1] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    formatted_v_cache = Flatten(
        graph=step_graph,
        input=appended_v_cache,
        min_rank=0,
        max_rank=1,
    )

    # ------------ Stage 6: Wrte back the last tile with the new value appended to the KV cache ------------
    # input: [DynB] (tile: [1,1])
    # output: [DynB, num_kv_heads] (tile: [1,1])
    v_cache_write_back_addr = RepeatStatic(
        step_graph,
        BinaryMap(
            graph=step_graph,
            in1=(idx_metadata, next(idx_len_counter)),
            in2=(seq_len_metadata, next(seq_len_counter)),
            fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
            write_back_mu=False,
            compute_bw=0,
        ),
        repeat_factor=model_config.num_kv_heads,
    )

    # input: [DynB * num_kv_heads] (tile: [tileN,D])
    v_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_v, 1),
        num_consumers=1,
    )

    channel_dict[v_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

    # wdata: [DynB * num_kv_heads] (tile: [tileN,D])
    # waddr: [DynB * num_kv_heads] (tile: [1,1])
    v_cache_write_back = RandomOffChipStore(
        graph=step_graph,
        underlying=v_cache_underlying,
        waddr=v_cache_write_back_addr,
        wdata=(v_cache_to_write_back, 0),
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        buffer_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        has_done_stream=False,
    )

    # _sink_v_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=v_cache_write_back
    # )

    # ------------ Stage 7: Format query ------------
    # input shape:  [DynB, num_kv_heads]    (tile: [query_per_kvhead,D])
    # ref shape:    [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,D])
    expanded_query = RepeatRef(
        graph=step_graph,
        input=query,
        ref=formatted_k_cache,
    )

    # ------------ Stage 8: QKT ------------
    # input1 shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,tileN])
    qkt = BinaryMap(
        graph=step_graph,
        in1=expanded_query,
        in2=formatted_k_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["matmul"],
    )

    # ------------ Stage 9: Exp ------------
    # input shape:  [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,tileN])
    exp = UnaryMap(
        graph=step_graph,
        input=qkt,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
    )

    # ------------ Stage 10: x V ------------
    # input1 shape: [DynB, num_kv_heads, DynN]  (tile: [query_per_kvhead,tileN])
    # input2 shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,D])
    mult_v = BinaryMapAccum(
        graph=step_graph,
        in1=exp,
        in2=formatted_v_cache,
        fn=map_accum_fn.Matmul(),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, model_config.head_dim),
            dtype=Float32(),
        ),
        rank=1,
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
    )

    # ------------ Stage 11: Softmax ------------
    # input shape:  [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB, num_kv_heads]       (tile: [query_per_kvhead,tileN])
    tile_dtype_exp: Tile = exp.stream.stream_dtype
    tile_wise_rowsum = Accum(
        graph=step_graph,
        input=exp,
        output_stream_dtype=Tile(
            tile_dtype=tile_dtype_exp.tile_dtype, shape=tile_dtype_exp.shape
        ),
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(
            shape=tile_dtype_exp.shape, dtype=tile_dtype_exp.tile_dtype
        ),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
    )

    # input shape:  [DynB, num_kv_heads] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,1])
    intra_tile_rowsum = UnaryMap(
        graph=step_graph,
        input=tile_wise_rowsum,
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
    )

    # input1 shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,1])
    # output shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,D])
    softmax = BinaryMap(
        graph=step_graph,
        in1=mult_v,
        in2=intra_tile_rowsum,
        fn=map_fn.Div(),
        write_back_mu=True,
        compute_bw=compute_bw["softmax_div"],
    )

    return k_cache, softmax


def build_flashattn_graph_unpar(
    par_region_idx: int,
    step_graph: MultiDiGraph,
    model_config,
    query: Union[
        StepOps, Tuple[StepOps, int]
    ],  # [DynB,num_kv_heads]  (tile: [query_per_kvhead,D])
    key: Union[StepOps, Tuple[StepOps, int]],  # [DynB,num_kv_heads]    (tile: [1,D])
    value: Union[StepOps, Tuple[StepOps, int]],  # [DynB,num_kv_heads]  (tile: [1,D])
    k_cache_underlying: torch.Tensor,  # [batch, maxN, num_kv_heads, head_dim]
    v_cache_underlying: torch.Tensor,  # [batch, maxN, num_kv_heads, head_dim]
    idx_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    offset_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    cache_row_offset_tiled: int,
    tile_N: int,
    cache_write_back_fifo_depth: int,
    par_dispatch: int,
    mock_bf16: bool,
    compute_bw: Dict[str, int],
    channel_dict: Dict[int, int],
    group_id_load: int = 0,
    group_id_kcache: int = 0,
    group_id_vcache: int = 0,
    group_id_attn: int = 0,
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], StepOps]:
    """
    Dimensions:
    - DynB: batch dimension (= dimension for requests routed to this region) (dynamic regular)
    - D: head dimension (static)
    - DynN: tiled sequence length dimension (dynamic ragged)


    Tile sizes:
    - D: tile size for the head dimension (static)
         (As it is a static dim, we use an integer for both the dimension and tile size)
    - tileN: tile size for the sequence length dimension (static)


    Inputs:
    - query:    [DynB,num_kv_heads]       (tile: [query_per_kvhead,D])
    - key:      [DynB,num_kv_heads]       (tile: [1,D])
    - value:    [DynB,num_kv_heads]       (tile: [1,D])

    - idx_metadata:     [DynB] (tile: [1,1])
        - contains the index of the incoming q,k,v
        - Used in three places (i.e., the length of the list should be 3)
            - Address generation for writing back the tile with the new key and value appended to the KV cache (2 - one each for K and V)
            - Address generation for writing back the output (1)

    - seq_len_metadata: [DynB] (tile: [1,1])
        - contains the number of tiles for each request (the tile number considers having space for appending the new key, value)
        - Used in four places (i.e., the length of the list should be query_per_kvhead)
            - Selection stream for the partition used to append to the last tile (2 - one each for K and V)
            - Address generation for writing back the tile with the new key and value appended to the KV cache (2 - one each for K and V)

    - offset_metadata:  [DynB] (tile: [1,1])
        - contains the offset of the incoming q,k,v
        - Used in two places (i.e., the length of the list should be 2)
            - Appending the new key and value to the last tile (2 - one each for K and V)


    Outputs:
    - output:   [DynB, 1] (tile: [num_kv_heads * query_per_kvhead,D])
    """

    idx_len_counter = count(start=0)
    seq_len_counter = count(start=0)
    offset_counter = count(start=0)
    # print(next(counter))  # 0
    # print(next(counter))  # 1

    # idx/seq_len each need a copy repeated by num_kv_heads for the K and V
    # CacheReadAddrGen calls; seq_len additionally needs it for the K and V
    # FilterLastTile calls. Repeat once and reuse the result (infer_broadcast
    # will fan it out) instead of repeating separately per consumer.
    idx_repeated = RepeatStatic(
        step_graph,
        idx_metadata,
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_load,
    )
    seq_len_repeated = RepeatStatic(
        step_graph,
        seq_len_metadata,
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_load,
    )

    # ------------ Stage 1: Load K cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])

    # input shape (idx): [DynB, num_kv_heads] (tile: [1,1])
    # input shape (seq_len): [DynB,num_kv_heads] (tile: [1,1])

    # output shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    k_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=idx_repeated,
        seq_len=seq_len_repeated,
        row_offset=cache_row_offset_tiled,
        group_id=group_id_kcache,
    )

    # input shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    k_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=k_cache_underlying,
        raddr=k_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        group_id=group_id_kcache,
    )

    # ------------ Stage 2: Append the new key to the last tile ------------
    # input shape: [DynB, num_kv_heads] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    control_for_partition_key = FilterLastTile(
        graph=step_graph,
        input=seq_len_repeated,
        group_id=group_id_kcache,
    )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_key.stream.shape = control_for_partition_key.stream.shape[
        :-1
    ] + (k_cache.stream.shape[-1],)

    # input shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB * num_kv_heads] (tile: [tileN,D])
    #               [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    partition_key = FlatPartition(
        graph=step_graph,
        input=k_cache,
        control=control_for_partition_key,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
        group_id=group_id_kcache,
    )

    # partition_key: [DynB * num_kv_heads] (tile: [tileN,D])
    # offset_metadata: [DynB * num_kv_heads] (tile: [1,1])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    set_offset_k = BinaryMap(
        graph=step_graph,
        in1=(partition_key, 0),
        in2=Flatten(
            step_graph,
            RepeatStatic(
                step_graph,
                offset_metadata,
                repeat_factor=model_config.num_kv_heads,
                group_id=group_id_kcache,
            ),
            min_rank=0,
            max_rank=1,
            group_id=group_id_kcache,
        ),
        fn=map_fn.SetOffset(),
        write_back_mu=False,
        compute_bw=0,
        group_id=group_id_kcache,
    )

    # key: [DynB,num_kv_heads]    (tile: [1,D])
    # set_offset_k: [DynB * num_kv_heads] (tile: [tileN,D])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    append_k = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_offset_k,
            in2=Flatten(
                graph=step_graph,
                input=key,
                min_rank=0,
                max_rank=1,
                group_id=group_id_kcache,
            ),
            fn=map_fn.RowWiseAppend(),
            write_back_mu=False,
            compute_bw=0,
            group_id=group_id_kcache,
        ),
        num_consumers=2,
        group_id=group_id_kcache,
    )

    # input 1: [DynB * num_kv_heads] (tile: [tileN,D])
    # input 2: [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB, num_kv_heads, DynN, new_dyn_dim] (tile: [tileN,D])
    appended_k_cache = FlatReassemble(
        graph=step_graph,
        inputs=[(append_k, 0), (partition_key, 1)],
        control=control_for_partition_key,
        reassemble_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        group_id=group_id_kcache,
    )

    # Replace the dyn dim in the output of reassemble as we know all the elements
    # in the control stream is one hot.
    appended_k_cache.stream.shape = appended_k_cache.stream.shape[:-1] + (1,)

    # input shape: [DynB, num_kv_heads, DynN, 1] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    formatted_k_cache = Flatten(
        graph=step_graph,
        input=appended_k_cache,
        min_rank=0,
        max_rank=1,
        group_id=group_id_kcache,
    )

    # ------------ Stage 3: Wrte back the last tile with the new key and value appended to the KV cache ------------
    # input: [DynB] (tile: [1,1])
    # output: [DynB, num_kv_heads] (tile: [1,1])
    k_cache_write_back_addr = RepeatStatic(
        step_graph,
        BinaryMap(
            graph=step_graph,
            in1=idx_metadata,
            in2=seq_len_metadata,
            fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
            write_back_mu=False,
            compute_bw=0,
            group_id=group_id_kcache,
        ),
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_kcache,
    )

    # input: [DynB * num_kv_heads] (tile: [tileN,D])
    k_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_k, 1),
        num_consumers=1,
        group_id=group_id_kcache,
    )

    channel_dict[k_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

    # wdata: [DynB * num_kv_heads] (tile: [tileN,D])
    # waddr: [DynB * num_kv_heads] (tile: [1,1])
    k_cache_write_back = RandomOffChipStore(
        graph=step_graph,
        underlying=k_cache_underlying,
        waddr=k_cache_write_back_addr,
        wdata=(k_cache_to_write_back, 0),
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        buffer_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        has_done_stream=False,
        group_id=group_id_kcache,
    )

    # _sink_k_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=k_cache_write_back
    # )

    # ------------ Stage 4: Load V cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])

    # input shape (idx): [DynB, num_kv_heads] (tile: [1,1])
    # input shape (seq_len): [DynB,num_kv_heads] (tile: [1,1])

    # output shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    v_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=idx_repeated,
        seq_len=seq_len_repeated,
        row_offset=cache_row_offset_tiled,
        group_id=group_id_vcache,
    )
    v_cache_load_addr.stream.shape = k_cache_load_addr.stream.shape

    # input shape: [DynB, num_kv_heads, DynN] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [D,tileN])
    # transposed=True: the "x V" matmul (Stage 10) needs V natively as
    # [head_dim, tile_N] to be weight_transposed=True-compatible with the
    # target hardware (no non-transposed matmul hardware exists) - this
    # delivers the tile pre-swapped without touching v_cache_underlying's
    # addressing (tile_row/tile_col stay in their canonical roles).
    v_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=v_cache_underlying,
        raddr=v_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        transposed=True,
        group_id=group_id_vcache,
    )

    # ------------ Stage 5: Append the new value to the last tile ------------
    # input shape:  [DynB, num_kv_heads] (tile: [1,1])
    # output shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    control_for_partition_value = FilterLastTile(
        graph=step_graph,
        input=seq_len_repeated,
        group_id=group_id_vcache,
    )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_value.stream.shape = control_for_partition_value.stream.shape[
        :-1
    ] + (v_cache.stream.shape[-1],)

    # input shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB * num_kv_heads] (tile: [tileN,D])
    #               [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    partition_value = FlatPartition(
        graph=step_graph,
        input=v_cache,
        control=control_for_partition_value,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
        group_id=group_id_vcache,
    )

    # partition_key: [DynB * num_kv_heads] (tile: [tileN,D])
    # offset_metadata: [DynB * num_kv_heads] (tile: [1,1])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    set_offset_v = BinaryMap(
        graph=step_graph,
        in1=(partition_value, 0),
        in2=Flatten(
            step_graph,
            RepeatStatic(
                step_graph,
                offset_metadata,
                repeat_factor=model_config.num_kv_heads,
                group_id=group_id_vcache,
            ),
            min_rank=0,
            max_rank=1,
            group_id=group_id_vcache,
        ),
        fn=map_fn.SetOffset(),
        write_back_mu=False,
        compute_bw=0,
        group_id=group_id_vcache,
    )

    # key: [DynB,num_kv_heads]    (tile: [1,D])
    # set_offset_k: [DynB * num_kv_heads] (tile: [tileN,D])
    # output: [DynB * num_kv_heads] (tile: [tileN,D])
    append_v = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_offset_v,
            # ColWiseAppend expects this in the same natural (1,D) row shape
            # as RowWiseAppend's rhs - it transposes internally into the
            # (D,1) column needed for the now-transposed [D,tileN] V cache.
            in2=Flatten(
                graph=step_graph,
                input=value,
                min_rank=0,
                max_rank=1,
                group_id=group_id_vcache,
            ),
            fn=map_fn.ColWiseAppend(),
            write_back_mu=False,
            compute_bw=0,
            group_id=group_id_vcache,
        ),
        num_consumers=2,
        group_id=group_id_vcache,
    )

    # input 1: [DynB * num_kv_heads] (tile: [tileN,D])
    # input 2: [DynB * num_kv_heads * (DynN - 1)] (tile: [tileN,D])
    # control shape: [DynB, num_kv_heads, DynN] (dtype: multihot)
    # output shape: [DynB, num_kv_heads, DynN, new_dyn_dim] (tile: [tileN,D])
    appended_v_cache = FlatReassemble(
        graph=step_graph,
        inputs=[(append_v, 0), (partition_value, 1)],
        control=control_for_partition_value,
        reassemble_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        group_id=group_id_vcache,
    )

    # Replace the dyn dim in the output of reassemble as we know all the elements
    # in the control stream is one hot.
    appended_v_cache.stream.shape = appended_v_cache.stream.shape[:-1] + (1,)

    # input shape: [DynB, num_kv_heads, DynN, 1] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    formatted_v_cache = Flatten(
        graph=step_graph,
        input=appended_v_cache,
        min_rank=0,
        max_rank=1,
        group_id=group_id_vcache,
    )

    # ------------ Stage 6: Wrte back the last tile with the new value appended to the KV cache ------------
    # input: [DynB] (tile: [1,1])
    # output: [DynB, num_kv_heads] (tile: [1,1])
    v_cache_write_back_addr = RepeatStatic(
        step_graph,
        BinaryMap(
            graph=step_graph,
            in1=idx_metadata,
            in2=seq_len_metadata,
            fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
            write_back_mu=False,
            compute_bw=0,
            group_id=group_id_vcache,
        ),
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_vcache,
    )

    # input: [DynB * num_kv_heads] (tile: [tileN,D])
    v_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_v, 1),
        num_consumers=1,
        group_id=group_id_vcache,
    )

    channel_dict[v_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

    # wdata: [DynB * num_kv_heads] (tile: [D,tileN])
    # waddr: [DynB * num_kv_heads] (tile: [1,1])
    # transposed=True mirrors Stage 4's load: wdata arrives natively as
    # [D,tileN] (the ColWiseAppend output), and this transposes it back to
    # canonical [tileN,D] byte order before writing into v_cache_underlying.
    v_cache_write_back = RandomOffChipStore(
        graph=step_graph,
        underlying=v_cache_underlying,
        waddr=v_cache_write_back_addr,
        wdata=(v_cache_to_write_back, 0),
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        buffer_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        has_done_stream=False,
        transposed=True,
        group_id=group_id_vcache,
    )

    # _sink_v_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=v_cache_write_back
    # )

    # ------------ Stage 7: Format query ------------
    # input shape:  [DynB, num_kv_heads]    (tile: [query_per_kvhead,D])
    # ref shape:    [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,D])
    expanded_query = RepeatRef(
        graph=step_graph,
        input=query,
        ref=formatted_k_cache,
        group_id=group_id_attn,
    )

    # ------------ Stage 8: QKT ------------
    # input1 shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB, num_kv_heads, DynN] (tile: [tileN,D])
    # output shape: [DynB, num_kv_heads, DynN] (tile: [query_per_kvhead,tileN])
    qkt = BinaryMap(
        graph=step_graph,
        in1=expanded_query,
        in2=formatted_k_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["matmul"],
        group_id=group_id_attn,
    )

    # ------------ Stage 9-14: Numerically-stable streaming softmax cascade ------------
    # Real FlashAttention running-max/rescale recurrence over the DynN axis
    # (one Scan step per K/V-cache tile) -- replaces the previous
    # direct-exp-then-normalize approach (a plain UnaryMap(Exp) into
    # Accum/BinaryMapAccum, no max-subtraction), which is numerically
    # unstable for unbounded QK^T magnitudes. Validated end-to-end (real
    # STeP graph -> real BSV codegen -> Bluesim, real MMU-tile matmul, not
    # an elementwise stand-in) in
    # step_tl/tests/test_flash_attention_full_cascade.py and cross-checked
    # against hwsim's flash_attention_numeric_test.rs.
    #
    # That cascade's own `s` was one scalar K-position per Scan step, with
    # no intra-tile K axis at all. Here each DynN step's `qkt` tile packs
    # `tileN` distinct K positions (see Stage 8), so this function adds an
    # intra-tile row-reduction (`RowWiseMax`/`RowWiseSum`) in front of each
    # Scan to collapse a tile down to one value per query row before
    # folding it into the cross-tile running state -- the same two-level
    # split the replaced Accum/BinaryMapAccum pair used (their `rank=1`/
    # `accum_rank=1` was exactly this intra-tile reduction; the hardware
    # accumulator itself supplied the cross-tile running-sum half). Scan's
    # own `.stream.stream_dtype`/broadcast conventions mirror the cascade
    # test exactly (explicit `Broadcast` for every multi-consumer tap;
    # `build_flashattn_graph_unpar`'s own bare-reference-reuse convention,
    # used above for `seq_len_repeated`, relies on `infer_broadcast`'s
    # generic single-output-node path and does not correctly handle a
    # `Scan`'s two indexed output streams).
    tile_dtype_qkt: Tile = qkt.stream.stream_dtype
    row_tile_dtype = Tile(
        tile_dtype=tile_dtype_qkt.tile_dtype, shape=(model_config.query_per_kvhead, 1)
    )
    out_tile_dtype = Tile(
        tile_dtype=tile_dtype_qkt.tile_dtype,
        shape=(model_config.query_per_kvhead, model_config.head_dim),
    )

    qkt_bc = Broadcast(
        graph=step_graph, input=qkt, num_consumers=2, group_id=group_id_attn
    )

    # m_ij = rowmax(S_ij): row-max WITHIN this K-tile.
    tile_rowmax = UnaryMap(
        graph=step_graph,
        input=(qkt_bc, 0),
        fn=map_fn.RowWiseMax(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )

    # Scan A: running max ACROSS K-tiles, m_next = max(m_prior, tile_rowmax).
    scan_m = Scan(
        graph=step_graph,
        in1=tile_rowmax,
        ctr=seq_len_repeated,
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Max(),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, 1), dtype=tile_dtype_qkt.tile_dtype
        ),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        group_id=group_id_attn,
    )

    m_next_bc = Broadcast(
        graph=step_graph, input=(scan_m, 0), num_consumers=2, group_id=group_id_attn
    )

    # rescale_old = exp(m_prior - m_next): how much the running state
    # computed against the OLD max needs to shrink now that a new,
    # possibly-larger max has been seen.
    rescale_sub = BinaryMap(
        graph=step_graph,
        in1=(scan_m, 1),
        in2=(m_next_bc, 0),
        fn=map_fn.Sub(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
        group_id=group_id_attn,
    )
    rescale_old = UnaryMap(
        graph=step_graph,
        input=rescale_sub,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
        group_id=group_id_attn,
    )
    rescale_old_bc = Broadcast(
        graph=step_graph, input=rescale_old, num_consumers=2, group_id=group_id_attn
    )

    # exp_term = exp(qkt - m_next), broadcasting the per-row running max
    # back out across this tile's tileN columns (map_fn.Sub's broadcast
    # rules match Div's, already used this way at the old Stage 11).
    expterm_sub = BinaryMap(
        graph=step_graph,
        in1=(qkt_bc, 1),
        in2=(m_next_bc, 1),
        fn=map_fn.Sub(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
        group_id=group_id_attn,
    )
    exp_term = UnaryMap(
        graph=step_graph,
        input=expterm_sub,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
        group_id=group_id_attn,
    )
    exp_term_bc = Broadcast(
        graph=step_graph, input=exp_term, num_consumers=2, group_id=group_id_attn
    )

    # pv = exp_term @ V for this K/V-tile -- real tile matmul (contracts
    # over tileN), same weight_transposed=True convention as Stage 8 / the
    # old mult_v (formatted_v_cache is natively [D,tileN]).
    pv = BinaryMap(
        graph=step_graph,
        in1=(exp_term_bc, 0),
        in2=formatted_v_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["matmul"],
        group_id=group_id_attn,
    )

    # exp_term's own intra-tile row-sum, fed into Scan B below.
    tile_rowsum = UnaryMap(
        graph=step_graph,
        input=(exp_term_bc, 1),
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )

    # Scan B: running softmax denominator, l_next = l_prior*rescale_old + tile_rowsum.
    scan_l = Scan(
        graph=step_graph,
        in1=(rescale_old_bc, 0),
        ctr=seq_len_repeated,
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, 1), dtype=tile_dtype_qkt.tile_dtype
        ),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        in2=tile_rowsum,
        fn2=map_fn.Add(),
        group_id=group_id_attn,
    )

    # Scan C: running output accumulator, O_next = O_prior*rescale_old + pv.
    scan_o = Scan(
        graph=step_graph,
        in1=(rescale_old_bc, 1),
        ctr=seq_len_repeated,
        output_stream_dtype=out_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, model_config.head_dim),
            dtype=tile_dtype_qkt.tile_dtype,
        ),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
        in2=pv,
        fn2=map_fn.Add(),
        group_id=group_id_attn,
    )

    # Final normalization: attention_output = O_final / l_final, using
    # only the LAST value each Scan ever produces (TakeLast). Unlike
    # Accum/BinaryMapAccum (rank-reducing: they drop the DynN axis
    # entirely), TakeLast keeps the same rank and just collapses DynN to
    # extent 1 -- Flatten it away here so this cascade's final output
    # shape matches what the replaced Accum-based code produced (and what
    # every downstream consumer, e.g. reshape_o_proj, expects).
    l_final_raw = TakeLast(graph=step_graph, input=(scan_l, 0), group_id=group_id_attn)
    o_final_raw = TakeLast(graph=step_graph, input=(scan_o, 0), group_id=group_id_attn)
    l_final = Flatten(graph=step_graph, input=l_final_raw, min_rank=0, max_rank=1, group_id=group_id_attn)
    o_final = Flatten(graph=step_graph, input=o_final_raw, min_rank=0, max_rank=1, group_id=group_id_attn)

    softmax = BinaryMap(
        graph=step_graph,
        in1=o_final,
        in2=l_final,
        fn=map_fn.Div(),
        write_back_mu=True,
        compute_bw=compute_bw["softmax_div"],
        group_id=group_id_attn,
    )

    return k_cache, softmax
