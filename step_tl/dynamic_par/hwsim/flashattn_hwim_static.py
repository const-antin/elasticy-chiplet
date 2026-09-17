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
    ],  # [DynB,1]  (tile: [query_per_kvhead,D])
    key: Union[StepOps, Tuple[StepOps, int]],  # [DynB,1]    (tile: [D,1])
    value: Union[StepOps, Tuple[StepOps, int]],  # [DynB,1]  (tile: [D,1])
    k_cache_underlying: torch.Tensor,  # [B * N, D]
    v_cache_underlying: torch.Tensor,  # [B * N, D]
    output_underlying: torch.Tensor,  # [B*query_per_kvhead, D]
    idx_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    static_seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    offset_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    cache_row_offset_tiled: int,
    tile_N: int,
    cache_write_back_fifo_depth: int,
    par_dispatch: int,
    mock_bf16: bool,
    compute_bw: Dict[str, int],
    channel_dict: Dict[int, int],
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], Dict[int, int], StepOps]:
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
    - query:    [DynB]       (tile: [query_per_kvhead,D])
    - key:      [DynB, 1]    (tile: [D,1])
    - value:    [DynB, 1]    (tile: [D,1])
    - K cache:  tensor shape ([B * N, D]), address is calculated based on a [tileN,D] tile
    - v cache:  tensor shape ([B * N, D]), address is calculated based on a [tileN,D] tile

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
    - output:   [DynB, DynN] (tile: [query_per_kvhead,D])
    """

    idx_len_counter = count(start=0)
    seq_len_counter = count(start=0)
    static_seq_len_counter = count(start=0)
    offset_counter = count(start=0)
    # print(next(counter))  # 0
    # print(next(counter))  # 1

    # ------------ Stage 1: Load K cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (static_seq_len): [DynB] (tile: [1,1])
    # output shape: [DynB, SEQ] (tile: [1,1])

    # k_cache_load_addr = CacheReadAddrGen(
    #     graph=step_graph,
    #     idx=(idx_metadata, next(idx_len_counter)),
    #     seq_len=(seq_len_metadata, next(seq_len_counter)),
    #     row_offset=cache_row_offset_tiled,
    # )
    k_cache_load_couter = FlatmapCounter(
        graph=step_graph,
        input=(static_seq_len_metadata, next(static_seq_len_counter)),
    )
    # k_cache_addr_repeat = ExpandRef(
    #     graph=step_graph,
    #     input=ReshapePadStream(
    #         graph=step_graph,
    #         input=k_cache_load_mul_offset,
    #         chunk_size=1,
    #         reshape_rank=0,
    #         write_back_mu=False,
    #         pad_fn=None,
    #         have_pad_stream=False,
    #     ),
    #     ref=k_cache_load_couter,
    #     expand_rank=1,
    # )
    k_cache_load_mul_offset = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=cache_row_offset_tiled),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    k_cache_addr_repeat = RepeatRef(
        graph=step_graph,
        input=k_cache_load_mul_offset,
        ref=k_cache_load_couter,
    )
    k_cache_load_addr = BinaryMap(
        graph=step_graph,
        in1=k_cache_addr_repeat,
        in2=k_cache_load_couter,
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    # input shape: [DynB, SEQ] (tile: [1,1])
    # output shape: [DynB, SEQ] (tile: [tileN,D])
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
    # input shape:  [DynB,] (tile: [1,1])
    # output shape: [DynB, SEQ] (dtype: tile[1,1])
    counter_for_partition_key = FlatmapCounter(
        graph=step_graph,
        input=(static_seq_len_metadata, next(static_seq_len_counter)),
    )
    # seq_len_expaned_for_partition_key = ExpandRef(
    #     graph=step_graph,
    #     input=ReshapePadStream(
    #         graph=step_graph,
    #         input=(seq_len_metadata, next(seq_len_counter)),
    #         chunk_size=1,
    #         reshape_rank=0,
    #         write_back_mu=False,
    #         pad_fn=None,
    #         have_pad_stream=False,
    #     ),
    #     ref=counter_for_partition_key,
    #     expand_rank=1,
    # )

    # input shape:  [DynB,] (tile: [1,1])
    # output shape: [DynB, SEQ] (dtype: tile[1,1])
    seq_len_expaned_for_partition_key = RepeatRef(
        graph=step_graph,
        input=(seq_len_metadata, next(seq_len_counter)),
        ref=counter_for_partition_key,
    )
    get_last_tile_idx_for_partition_key = UnaryMap(
        graph=step_graph,
        input=seq_len_expaned_for_partition_key,
        fn=map_fn.SubImmediate(constant=1),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    # get_last_tile_idx_for_partition_key shape: [DynB, SEQ] (dtype: tile[1,1])
    # counter_for_partition_key shape: [DynB, SEQ] (dtype: tile[1,1])
    # otput shape: [DynB, SEQ] (dtype: tile[1,1] - will be casted to MultiHot)
    control_for_partition_key = BinaryMap(
        graph=step_graph,
        in1=get_last_tile_idx_for_partition_key,
        in2=counter_for_partition_key,
        fn=map_fn.IsEqual(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    # control_for_partition_key = FilterLastTile(
    #     graph=step_graph,
    #     input=(seq_len_metadata, next(seq_len_counter)),
    # )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_key.stream.shape = control_for_partition_key.stream.shape[
        :-1
    ] + (k_cache.stream.shape[-1],)

    # input shape: [DynB, SEQ] (tile: [tileN,D])
    # control shape: [DynB, SEQ] (dtype: multihot)
    # output shape: [DynB] (tile: [tileN,D])
    #               [DynB * (SEQ - 1)] (tile: [tileN,D])
    partition_key = FlatPartition(
        graph=step_graph,
        input=k_cache,
        control=control_for_partition_key,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
    )

    # input shape:  [DynB] (tile: [1,1])
    # output shape: [DynB] (tile: [tileN,1])
    partition_key.stream_list[0].shape = offset_metadata.stream_list[0].shape
    gen_mask = UnaryMap(
        graph=step_graph,
        input=(offset_metadata, next(offset_counter)),
        fn=map_fn.MaskRow(partition_key.stream_list[0].stream_dtype),
        write_back_mu=False,
        compute_bw=0,
    )

    # input1 (gen_mask) shape:  [DynB] (tile: [tileN,1])
    # input2 (key) shape:  [DynB, 1] (tile: [D,1])
    # output shape:  [DynB] (tile: [tileN,D])
    set_position = BinaryMap(
        graph=step_graph,
        in1=gen_mask,
        in2=Flatten(
            graph=step_graph,
            input=key,  # [DynB, 1] (tile: [D,1])
            min_rank=0,
            max_rank=1,
        ),
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    # input1 shape:  [DynB] (tile: [tileN,D])
    # input2 shape:  [DynB] (tile: [tileN,D])
    # output shape:  [DynB] (tile: [tileN,D])
    append_k = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_position,
            in2=(partition_key, 0),
            fn=map_fn.Add(),
            write_back_mu=False,
            compute_bw=compute_bw["intra_tile_rowsum"],
        ),
        num_consumers=2,
    )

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

    # input shape: [DynB, SEQ, 1] (tile: [tileN,D])
    # output shape: [DynB, SEQ] (tile: [tileN,D])
    formatted_k_cache = Flatten(
        graph=step_graph,
        input=appended_k_cache,
        min_rank=0,
        max_rank=1,
    )

    # ------------ Stage 3: Wrte back the last tile with the new key and value appended to the KV cache ------------
    # k_cache_write_back_addr = BinaryMap(
    #     graph=step_graph,
    #     in1=(idx_metadata, next(idx_len_counter)),
    #     in2=(seq_len_metadata, next(seq_len_counter)),
    #     fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
    #     write_back_mu=False,
    #     compute_bw=0,
    # )
    k_cache_write_back_base_addr = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=cache_row_offset_tiled),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    k_cache_write_back_addr = BinaryMap(
        graph=step_graph,
        in1=k_cache_write_back_base_addr,
        in2=(seq_len_metadata, next(seq_len_counter)),
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    k_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_k, 1),
        num_consumers=1,
    )

    channel_dict[k_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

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
    )

    # _sink_k_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=k_cache_write_back
    # )

    # ------------ Stage 4: Load V cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])
    # output shape: [DynB, SEQ] (tile: [1,1])
    # v_cache_load_addr = CacheReadAddrGen(
    #     graph=step_graph,
    #     idx=(idx_metadata, next(idx_len_counter)),
    #     seq_len=(seq_len_metadata, next(seq_len_counter)),
    #     row_offset=cache_row_offset_tiled,
    # )
    v_cache_load_couter = FlatmapCounter(
        graph=step_graph,
        input=(static_seq_len_metadata, next(static_seq_len_counter)),
    )
    # v_cache_addr_repeat = ExpandRef(
    #     graph=step_graph,
    #     input=ReshapePadStream(
    #         graph=step_graph,
    #         input=v_cache_load_mul_offset,
    #         chunk_size=1,
    #         reshape_rank=0,
    #         write_back_mu=False,
    #         pad_fn=None,
    #         have_pad_stream=False,
    #     ),
    #     ref=v_cache_load_couter,
    #     expand_rank=1,
    # )
    v_cache_load_mul_offset = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=cache_row_offset_tiled),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    v_cache_addr_repeat = RepeatRef(
        graph=step_graph,
        input=v_cache_load_mul_offset,
        ref=v_cache_load_couter,
    )
    v_cache_load_addr = BinaryMap(
        graph=step_graph,
        in1=v_cache_addr_repeat,
        in2=v_cache_load_couter,
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    v_cache_load_addr.stream.shape = k_cache_load_addr.stream.shape

    # input shape (ref): [DynB, SEQ] (tile: [1,1])
    # output shape: [DynB, SEQ] (tile: [D, tileN])
    v_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=v_cache_underlying,  # tensor shape: []
        raddr=v_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        transposed=True,
    )

    # ------------ Stage 5: Append the new value to the last tile ------------
    # input shape:  [DynB,] (tile: [1,1])
    # output shape: [DynB, SEQ] (dtype: multihot)
    counter_for_partition_value = FlatmapCounter(
        graph=step_graph,
        input=(static_seq_len_metadata, next(static_seq_len_counter)),
    )
    # seq_len_expaned_for_partition_value = ExpandRef(
    #     graph=step_graph,
    #     input=ReshapePadStream(
    #         graph=step_graph,
    #         input=(seq_len_metadata, next(seq_len_counter)),
    #         chunk_size=1,
    #         reshape_rank=0,
    #         write_back_mu=False,
    #         pad_fn=None,
    #         have_pad_stream=False,
    #     ),
    #     ref=counter_for_partition_value,
    #     expand_rank=1,
    # )
    seq_len_expaned_for_partition_value = RepeatRef(
        graph=step_graph,
        input=(seq_len_metadata, next(seq_len_counter)),
        ref=counter_for_partition_value,
    )
    get_last_tile_idx_for_partition_value = UnaryMap(
        graph=step_graph,
        input=seq_len_expaned_for_partition_value,
        fn=map_fn.SubImmediate(constant=1),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    control_for_partition_value = BinaryMap(
        graph=step_graph,
        in1=get_last_tile_idx_for_partition_value,
        in2=counter_for_partition_value,
        fn=map_fn.IsEqual(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    # control_for_partition_value = FilterLastTile(
    #     graph=step_graph,
    #     input=(seq_len_metadata, next(seq_len_counter)),
    # )

    # replace the dyn dim in the control stream based on the info we already know
    control_for_partition_value.stream.shape = control_for_partition_value.stream.shape[
        :-1
    ] + (v_cache.stream.shape[-1],)

    # input shape: [DynB, SEQ] (tile: [D, tileN])
    # control shape: [DynB, SEQ] (dtype: multihot)
    # output shape: [DynB] (tile: [D, tileN])
    #               [DynB * (SEQ - 1)] (tile: [D, tileN])
    partition_value = FlatPartition(
        graph=step_graph,
        input=v_cache,
        control=control_for_partition_value,
        partition_rank=0,
        switch_cycles=[1] * 2,
        write_back_mu=False,
        num_consumers=2,
    )
    partition_value.stream_list[0].shape = offset_metadata.stream_list[0].shape

    # -------- Decomposed version (start) --------
    # input shape:  [DynB] (tile: [1,1])
    # output shape: [DynB] (tile: [tileN,1])
    gen_mask_val = UnaryMap(
        graph=step_graph,
        input=(offset_metadata, next(offset_counter)),
        fn=map_fn.MaskRow(Tile(tile_dtype=Float32(), shape=(tile_N, 1))),
        write_back_mu=False,
        compute_bw=0,
    )

    # input1 (value) shape:  [DynB, 1] (tile: [D,1])
    # input2 (gen_mask_val) shape:  [DynB] (tile: [tileN,1])
    # output shape:  [DynB] (tile: [D, tileN])
    print(f"value: {value.stream.stream_dtype.shape}")
    print(f"gen_mask_val: {gen_mask_val.stream.stream_dtype.shape}")
    set_position_val = BinaryMap(
        graph=step_graph,
        in1=Flatten(
            graph=step_graph,
            input=value,  # [DynB, 1] (tile: [D, 1])
            min_rank=0,
            max_rank=1,
        ),
        in2=gen_mask_val,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    # input1 (set_position) shape:  [DynB] (tile: [D, tileN])
    # input2 (partition_value) shape:  [DynB] (tile: [D, tileN])
    # output shape:  [DynB] (tile: [D, tileN])
    append_v = Broadcast(
        graph=step_graph,
        input=BinaryMap(
            graph=step_graph,
            in1=set_position_val,
            in2=(partition_value, 0),
            fn=map_fn.Add(),
            write_back_mu=False,
            compute_bw=compute_bw["decompose"],
        ),
        num_consumers=2,
    )
    # -------- Decomposed version (end) --------

    # -------- Original version (start) --------
    # set_offset_v = BinaryMap(
    #     graph=step_graph,
    #     in1=(partition_value, 0),
    #     in2=(offset_metadata, next(offset_counter)),
    #     fn=map_fn.SetOffset(),
    #     write_back_mu=False,
    #     compute_bw=0,
    # )

    # append_v = Broadcast(
    #     graph=step_graph,
    #     input=BinaryMap(
    #         graph=step_graph,
    #         in1=set_offset_v,
    #         in2=Flatten(
    #             graph=step_graph,
    #             input=value,
    #             min_rank=0,
    #             max_rank=1,
    #         ),
    #         fn=map_fn.RowWiseAppend(),
    #         write_back_mu=False,
    #         compute_bw=0,
    #     ),
    #     num_consumers=2,
    # )
    # -------- Original version (end) --------

    # input (append_v): [DynB] (tile: [D, tileN])
    # input (partition_value): [DynB * (SEQ - 1)] (tile: [D, tileN])
    # control shape: [DynB, SEQ] (dtype: multihot)
    # output: [DynB, SEQ, 1] (tile: [D, tileN])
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

    # input shape: [DynB, SEQ, 1] (tile: [D, tileN])
    # output shape: [DynB, SEQ] (tile: [D, tileN])
    formatted_v_cache = Flatten(
        graph=step_graph,
        input=appended_v_cache,
        min_rank=0,
        max_rank=1,
    )

    # ------------ Stage 6: Wrte back the last tile with the new value appended to the KV cache ------------
    # v_cache_write_back_addr = BinaryMap(
    #     graph=step_graph,
    #     in1=(idx_metadata, next(idx_len_counter)),
    #     in2=(seq_len_metadata, next(seq_len_counter)),
    #     fn=map_fn.CacheWriteAddrGen(row_offset=cache_row_offset_tiled),
    #     write_back_mu=False,
    #     compute_bw=0,
    # )
    v_cache_write_back_base_addr = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=cache_row_offset_tiled),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )
    v_cache_write_back_addr = BinaryMap(
        graph=step_graph,
        in1=v_cache_write_back_base_addr,
        in2=(seq_len_metadata, next(seq_len_counter)),
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["decompose"],
    )

    v_cache_to_write_back = Broadcast(
        graph=step_graph,
        input=(append_v, 1),
        num_consumers=1,
    )

    channel_dict[v_cache_to_write_back.instance_id] = cache_write_back_fifo_depth

    # tile: [D, tileN]
    v_cache_write_back = RandomOffChipStore(
        graph=step_graph,
        underlying=v_cache_underlying,
        waddr=v_cache_write_back_addr,
        wdata=(v_cache_to_write_back, 0),
        tile_row=model_config.head_dim,
        tile_col=tile_N,
        base_addr_byte=0,
        buffer_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
    )

    # _sink_v_cache_write_done = ConsumerContext(
    #     graph=step_graph, input=v_cache_write_back
    # )

    # ------------ Stage 7: Format query ------------
    # input shape:  [DynB, 1]    (tile: [query_per_kvhead,D])
    # input shape:  [DynB]    (tile: [query_per_kvhead,D])
    # ref shape: [DynB, SEQ]
    # output shape: [DynB, SEQ] (tile: [query_per_kvhead,D])
    expanded_query = RepeatRef(
        graph=step_graph,
        input=Flatten(
            graph=step_graph,
            input=query,  # [DynB, 1] (tile: [query_per_kvhead,D])
            min_rank=0,
            max_rank=1,
        ),
        ref=formatted_k_cache,
    )

    # ------------ Stage 8: QKT ------------
    # input1 shape: [DynB, SEQ] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB, SEQ] (tile: [tileN,D])
    # output shape: [DynB, SEQ] (tile: [query_per_kvhead,tileN])
    qkt = BinaryMap(
        graph=step_graph,
        in1=expanded_query,
        in2=formatted_k_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["qkt"],
    )

    # ------------ Stage 9: Exp ------------
    # input shape:  [DynB, SEQ] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB, SEQ] (tile: [query_per_kvhead,tileN])
    exp = UnaryMap(
        graph=step_graph,
        input=qkt,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
    )

    # ------------ Stage 10: x V ------------
    # input1 shape: [DynB, SEQ] (tile: [query_per_kvhead,tileN])
    # input2 shape: [DynB, SEQ] (tile: [D, tileN])
    # output shape: [DynB, ] (tile: [query_per_kvhead,D])
    mult_v = BinaryMapAccum(
        graph=step_graph,
        in1=exp,
        in2=formatted_v_cache,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, model_config.head_dim),
            dtype=Float32(),
        ),
        rank=1,
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
    )

    # ------------ Stage 11: Softmax ------------
    # input shape:  [DynB, SEQ] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB,]      (tile: [query_per_kvhead,tileN])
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

    # input shape:  [DynB,] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB,] (tile: [query_per_kvhead,1])
    intra_tile_rowsum = UnaryMap(
        graph=step_graph,
        input=tile_wise_rowsum,
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
    )

    # input1 shape: [DynB,] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB,] (tile: [query_per_kvhead,1])
    # output shape: [DynB,] (tile: [query_per_kvhead,D])
    softmax = BinaryMap(
        graph=step_graph,
        in1=mult_v,
        in2=intra_tile_rowsum,
        fn=map_fn.Div(),
        write_back_mu=True,
        compute_bw=compute_bw["softmax_div"],
    )

    store_output = RandomOffChipStore(
        graph=step_graph,
        underlying=output_underlying,  # [B * query_per_kvhead, D]
        waddr=(idx_metadata, next(idx_len_counter)),
        wdata=softmax,
        tile_row=model_config.query_per_kvhead,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
    )

    # _sink_store_done_signal = ConsumerContext(
    #     graph=step_graph,
    #     input=store_output,
    # )
    # store_output = NoneType
    return k_cache, channel_dict, store_output
