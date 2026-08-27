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


def _online_softmax_tail(
    step_graph: MultiDiGraph,
    model_config,
    qkt: Union[StepOps, Tuple[StepOps, int]],
    formatted_v_cache: Union[StepOps, Tuple[StepOps, int]],
    seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],
    compute_bw: Dict[str, int],
    group_id_attn: int,
) -> StepOps:
    """FlashAttention's online-softmax tail: replaces stages 9-11.

    Consumes the same two streams the single-shot path does -- `qkt`
    ([DynB, num_kv_heads, DynN], tile [query_per_kvhead, tileN]) and
    `formatted_v_cache` (same shape, the V tile for each KV step) -- and
    returns the same [DynB, num_kv_heads] (tile [query_per_kvhead, head_dim])
    normalized output, so it drops in without touching anything downstream.

    The recurrence, scanned over the ragged `DynN` KV-tile axis:

        m_j = max(m_{j-1}, rowmax(S_j))              running row max
        r_j = exp(m_{j-1} - m_j)                     rescale for the old state
        P_j = exp(S_j - m_j)                         stabilized scores
        l_j = l_{j-1} * r_j + rowsum(P_j)            running denominator
        O_j = O_{j-1} * r_j + P_j @ V_j              running output
        out = TakeLast(O) / TakeLast(l)

    Ported from `tests/test_elasticy_full_decoder.py`'s
    `build_flashattn_prefill_attention`, which is the wiring the S=1 and S=8
    numeric oracles in hwsim cover. Two conventions there are load-bearing and
    easy to get backwards:

    - A `Scan` exposes two position-aligned output streams: index 0 is "next"
      (after folding this step) and index 1 is "prior" (before). `r_j` needs
      both, which is why `scan_m` is tapped twice.
    - No `Flatten` after `TakeLast`. It keeps a trailing extent-1 axis, and the
      consumer downstream expects exactly that -- the shape the single-shot
      `BinaryMapAccum` produced. Adding one is what made an earlier port of
      this cascade wrong.

    `V` needs no per-head_dim special-casing: `formatted_v_cache` already zips
    1:1 with `qkt` over `DynN` (the single-shot path's `BinaryMapAccum` relies
    on the same alignment), so a head_dim spanning several hardware tiles just
    makes each tile bigger rather than changing the stream's structure.
    """
    rows = model_config.query_per_kvhead
    head_dim = model_config.head_dim

    tile_dtype_qkt: Tile = qkt.stream.stream_dtype
    row_tile_dtype = Tile(tile_dtype=tile_dtype_qkt.tile_dtype, shape=(rows, 1))
    out_tile_dtype = Tile(tile_dtype=tile_dtype_qkt.tile_dtype, shape=(rows, head_dim))

    # ---- trip counts ----
    # Each `Scan` consumes one `ctr` tile per invocation, carrying that
    # invocation's KV-tile count. `seq_len_metadata` is [DynB] (tile [1,1]) and
    # already holds exactly that number per request; the scan runs once per
    # (request, head), so repeat it across heads -- the same idiom stages 3 and
    # 6 use to lift a [DynB] metadata stream to [DynB, num_kv_heads].
    #
    # Ragged lengths are safe here only because each Scan gets a single control
    # context: `Select` shares its step counter and trip count across
    # concurrently-active contexts, so with S > 1 the contexts in one round
    # would all have to agree on the count. That holds while
    # `query_per_kvhead * head_dim` fits one hardware tile.
    ctr_per_head = RepeatStatic(
        step_graph,
        seq_len_metadata,
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_attn,
    )
    ctr_bc = Broadcast(
        graph=step_graph, input=ctr_per_head, num_consumers=3, group_id=group_id_attn
    )

    # ---- ragged-padding mask (GH #3) ----
    # Decode processes KV in `tileN` chunks against ragged request lengths, so
    # the last tile of each request is partly padding: 847 tiles x 32 = 27,104
    # slots for 26,594 real tokens across this workload, i.e. ~510 junk slots
    # whose scores otherwise reach `exp` and `rowsum` and inflate the
    # denominator. The mask has to reach `qkt` BEFORE `RowWiseMax`, not just
    # `exp_term`: masking only the latter leaves an inflated running max, and
    # `exp(s - m)` then underflows every real term to zero (0/0).
    #
    #   mask = <predicate>
    #   qkt' = qkt*mask + (mask - 1)*BIG
    #
    # One node per real operation, never fused, so the cycle count reflects the
    # true op count (hwsim's `decomposed_mask_chain_matches_the_fused_form`
    # pins the decomposition against the fused algebra).
    #
    # LIMITATION -- the predicate is currently inert (all-ones), so this masks
    # nothing and leaves numerics exactly as before. A correct predicate is
    #   valid(n, c) = (n*tileN + c) < total_tokens
    # which needs the per-KV-step index `n` over the ragged `DynN` axis. No
    # BSV-supported operator provides one: `Counter.max` is static while tile
    # counts are per-request ragged, `RepeatRef` gives a value that is constant
    # across steps, and `FlatmapCounter`/`Counter2D` have no BSV tag
    # (`Tag_FlatMapCounter` and `Tag_Counter2D` are both absent from
    # `Configs.bsv`). Supplying `n` means either a third `Scan` output exposing
    # its loop counter, or BSV support for one of those two -- see CHECKLIST
    # [T5]. Applying the per-request `offset` uniformly instead would be worse
    # than inert: it would mask *valid* columns in every earlier tile.
    #
    # The structure is what a real mask needs, so this timing is representative
    # and swapping the predicate later does not change it. `Leq` is already
    # plumbed end to end (proto f30 -> parser -> LEQ_BF16 -> Opcode::LeqBf16)
    # for when `n` exists.
    MASK_BIG = 1.0e30
    qkt_src_bc = Broadcast(
        graph=step_graph, input=qkt, num_consumers=2, group_id=group_id_attn
    )
    # Derived from `qkt` so the mask tile is [query_per_kvhead, tileN] and
    # aligned with it by construction -- no metadata plumbing to get the shape
    # wrong, and it is exactly where a `Leq` against a limit would sit.
    mask_zero = UnaryMap(
        graph=step_graph,
        input=(qkt_src_bc, 0),
        fn=map_fn.MulImmediate(0.0),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    mask = UnaryMap(
        graph=step_graph,
        input=mask_zero,
        fn=map_fn.AddImmediate(1.0),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    mask_bc = Broadcast(
        graph=step_graph, input=mask, num_consumers=2, group_id=group_id_attn
    )
    # qkt * mask
    masked_prod = BinaryMap(
        graph=step_graph,
        in1=(qkt_src_bc, 1),
        in2=(mask_bc, 0),
        fn=map_fn.Mul(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    # (mask - 1) * BIG  -- drives a masked score below any real one, so it
    # cannot win the running max.
    mask_inv = UnaryMap(
        graph=step_graph,
        input=(mask_bc, 1),
        # AddImmediate(-1), not SubImmediate(1): the hwsim parser supports
        # MulConstant and AddConstant as unary ops but not SubConstant
        # (simple_step_perf_parser.rs:519 panics on it). Same arithmetic.
        fn=map_fn.AddImmediate(-1.0),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    mask_penalty = UnaryMap(
        graph=step_graph,
        input=mask_inv,
        fn=map_fn.MulImmediate(MASK_BIG),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    qkt_masked = BinaryMap(
        graph=step_graph,
        in1=masked_prod,
        in2=mask_penalty,
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )

    qkt_bc = Broadcast(
        graph=step_graph, input=qkt_masked, num_consumers=2, group_id=group_id_attn
    )

    # ---- running row max ----
    tile_rowmax = UnaryMap(
        graph=step_graph,
        input=(qkt_bc, 0),
        fn=map_fn.RowWiseMax(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    scan_m = Scan(
        graph=step_graph,
        in1=tile_rowmax,
        ctr=(ctr_bc, 0),
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Max(),
        init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    m_next_bc = Broadcast(
        graph=step_graph, input=(scan_m, 0), num_consumers=2, group_id=group_id_attn
    )

    # ---- rescale factor for the carried state: exp(m_prior - m_next) ----
    rescale_sub = BinaryMap(
        graph=step_graph,
        in1=(scan_m, 1),
        in2=(m_next_bc, 0),
        fn=map_fn.Sub(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    rescale = UnaryMap(
        graph=step_graph,
        input=rescale_sub,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=compute_bw["exp"],
        group_id=group_id_attn,
    )
    rescale_bc = Broadcast(
        graph=step_graph, input=rescale, num_consumers=2, group_id=group_id_attn
    )

    # ---- stabilized scores: exp(S - m_next) ----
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

    # ---- P_j @ V_j, one KV tile per step (no accumulation: the Scan carries it) ----
    # weight_transposed=True matches the single-shot path's operand pairing, and
    # is required once the state spans more than one hardware tile: the
    # downtiler can tile MatmulT but panics on a plain Matmul.
    pv = BinaryMap(
        graph=step_graph,
        in1=(exp_term_bc, 0),
        in2=formatted_v_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
        group_id=group_id_attn,
    )
    tile_rowsum = UnaryMap(
        graph=step_graph,
        input=(exp_term_bc, 1),
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        group_id=group_id_attn,
    )

    # ---- running denominator and running output ----
    scan_l = Scan(
        graph=step_graph,
        in1=(rescale_bc, 0),
        ctr=(ctr_bc, 1),
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        in2=tile_rowsum,
        fn2=map_fn.Add(),
        group_id=group_id_attn,
    )
    scan_o = Scan(
        graph=step_graph,
        in1=(rescale_bc, 1),
        ctr=(ctr_bc, 2),
        output_stream_dtype=out_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(rows, head_dim), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
        in2=pv,
        fn2=map_fn.Add(),
        group_id=group_id_attn,
    )

    # ---- normalize the final accumulator by the final denominator ----
    l_final = TakeLast(step_graph, (scan_l, 0), group_id=group_id_attn)
    o_final = TakeLast(step_graph, (scan_o, 0), group_id=group_id_attn)

    normalized = BinaryMap(
        graph=step_graph,
        in1=o_final,
        in2=l_final,
        fn=map_fn.Div(),
        write_back_mu=True,
        compute_bw=compute_bw["softmax_div"],
        group_id=group_id_attn,
    )

    # Drop the scanned axis, which `TakeLast` collapsed to extent 1 but kept:
    # [DynB, num_kv_heads, 1] -> [DynB, num_kv_heads]. The single-shot path gets
    # there for free because its `BinaryMapAccum(rank=1)` REDUCES that axis
    # instead of narrowing it, and `reshape_o_proj` downstream requires the
    # reduced rank ("Input streams must have the same shape for the static dims:
    # (32, 8, 1) != (32, 8)" without this).
    #
    # Note this is the opposite of the dense prefill cascade in
    # tests/test_elasticy_full_decoder.py, which deliberately does NOT flatten
    # because the op IT replaces also left a trailing extent-1 axis. Whether the
    # flatten is required is a property of the surrounding pipeline, not of
    # TakeLast.
    return Flatten(
        graph=step_graph,
        input=normalized,
        min_rank=0,
        max_rank=1,
        group_id=group_id_attn,
    )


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
    online_softmax: bool = False,
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], StepOps]:
    """
    Dimensions:
    - DynB: batch dimension (= dimension for requests routed to this region) (dynamic regular)
    - D: head dimension (static)
    - DynN: tiled sequence length dimension (dynamic ragged)

    `online_softmax` selects how stages 9-11 turn the score blocks into the
    attention output:

    - False (default): the original single-shot softmax -- Exp, accumulate
      exp @ V over the KV tiles, sum the exponentials, divide once at the end.
      Algebraically the unstabilized `sum(exp(qk))` form, so it can overflow on
      large scores.
    - True: the FlashAttention online-softmax cascade -- a running row max, a
      rescale factor, a running denominator and a running output accumulator,
      each carried by a `Scan`, finished with `TakeLast`. Numerically stable
      because every exponent is taken relative to the running max.

    Note the accumulators move from a PMU into fabric-round-trip `Scan` loops.
    A `Scan` carries its state through Select -> fold -> Select, so its
    throughput is ~1/L for L = that round trip, unless the state tile spans
    several hardware tiles and the downtiler can give it that many independent
    contexts to interleave. With `query_per_kvhead * head_dim` inside one
    16x16 tile (e.g. SmallerQwen1_5b's [1,16]) there is exactly one context and
    the loop is serial; head_dim=128 folds to 8 and fills the pipeline.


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

    # Stages 9-11 have two implementations. The default is the original
    # single-shot softmax below; `online_softmax=True` swaps in the numerically
    # stable FlashAttention cascade instead. Both consume exactly `qkt` and
    # `formatted_v_cache` and return the same shape, so the two are
    # interchangeable from Stage 8's point of view and from the caller's.
    if online_softmax:
        return k_cache, _online_softmax_tail(
            step_graph=step_graph,
            model_config=model_config,
            qkt=qkt,
            formatted_v_cache=formatted_v_cache,
            seq_len_metadata=seq_len_metadata,
            compute_bw=compute_bw,
            group_id_attn=group_id_attn,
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
        group_id=group_id_attn,
    )

    # ------------ Stage 10: x V ------------
    # input1 shape: [DynB, num_kv_heads, DynN]  (tile: [query_per_kvhead,tileN])
    # input2 shape: [DynB, num_kv_heads, DynN] (tile: [D,tileN])
    # output shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,D])
    # weight_transposed=True: formatted_v_cache is natively [D,tileN] (see
    # Stage 4/5), matching what the target hardware's weight-stationary
    # matmul (MatmulT-only) requires - same convention as Stage 8's Q@K^T.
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
        group_id=group_id_attn,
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
        group_id=group_id_attn,
    )

    # input shape:  [DynB, num_kv_heads] (tile: [query_per_kvhead,tileN])
    # output shape: [DynB, num_kv_heads] (tile: [query_per_kvhead,1])
    intra_tile_rowsum = UnaryMap(
        graph=step_graph,
        input=tile_wise_rowsum,
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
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
        group_id=group_id_attn,
    )

    return k_cache, softmax
