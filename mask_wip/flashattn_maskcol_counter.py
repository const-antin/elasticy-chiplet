import torch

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
    offset_metadata: Union[StepOps, Tuple[StepOps, int]],
    compute_bw: Dict[str, int],
    group_id_attn: int,
    group_id_mask: int,
    par_dispatch: int,
    mock_bf16: bool,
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
        group_id=group_id_mask,
    )
    ctr_bc = Broadcast(
        graph=step_graph, input=ctr_per_head, num_consumers=3, group_id=group_id_mask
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
    #   mask = (col <= limit)          limit = tileN-1, or `offset` on the last tile
    #   qkt' = qkt*mask + (mask - 1)*BIG
    #
    # One node per real operation, never fused, so the cycle count reflects the
    # true op count (hwsim's `decomposed_mask_chain_matches_the_fused_form`
    # pins the decomposition against the fused algebra).
    #
    # The predicate is real, and it is built from genuinely independent index
    # and metadata streams rather than derived from `qkt` -- so the transport
    # and stream-synchronization cost of a mask is in the measurement, which is
    # the whole point of doing this in hardware. Its correctness rests on the
    # two metadata conventions the caller establishes:
    #
    #   seq_len_tiled = ceil((num_tokens + 1) / tileN)   (+1 = the new token)
    #   offset        = num_tokens % tileN
    #
    # so KV length is `num_tokens + 1` and `offset` is exactly the 0-based
    # column of the last valid token inside the last tile. Hence `col <= offset`
    # there, and `offset in [0, tileN-1]` means the count `offset + 1` is never
    # zero -- a full last tile lands on offset == tileN-1, not on 0, so there is
    # no degenerate case to special-case.
    #
    # `tile_idx` is the index source. `FlatmapCounter` is the only operator that
    # yields a per-step index over a *ragged* axis (`Counter.max` is static, and
    # `RepeatRef` gives a value constant across steps), and unlike `Counter2D`
    # it is plumbed all the way to BSV.
    # 1e4, not 1e30. BIG only has to drive a masked score far enough below any
    # real one that exp() underflows it to zero, and exp(-1e4) is already 0 in
    # f32. Keeping BIG small is what makes the single-use form below numerically
    # sound: at 1e30, `qkt + BIG` == BIG exactly and every valid score would be
    # destroyed; at 1e4, f32 holds qkt to ~6e-4 absolute, which is nothing next
    # to an attention score.
    MASK_BIG = 1.0e4
    tile_N = tile_dtype_qkt.shape[1]

    # The index/metadata half of this chain is U64, which hwsim lowers as
    # *unsigned*: a negative intermediate wraps rather than subtracting. Every
    # value below is non-negative by construction, and every immediate is a
    # Python `int` -- `sim/__init__.py` emits the integer `constant` field for an
    # int and `constant_float` for a float, and the U64 arms read only the
    # former, so a float literal here lowers to garbage.
    #
    # The mask is ONE `MaskCol` node. `MaskCol` takes a valid-column count and
    # emits a [1, tileN] tile, and a count >= tileN clamps to all-ones. So the
    # entire predicate reduces to computing, per KV tile, how many of its columns
    # are real:
    #
    #     count(n) = (offset + 1) + (n_tiles - 1 - n) * tileN
    #
    # On the ragged last tile n == n_tiles-1, so the second term vanishes and
    # count == offset+1 -- exactly right, since `offset = num_tokens % tileN` is
    # the 0-based column of the last valid token (and `seq_len_tiled` is
    # ceil((num_tokens+1)/tileN), the +1 being the newly generated token). On any
    # earlier tile the second term is at least tileN, so count clamps to
    # all-valid. `n_tiles-1-n >= 0` always, so nothing underflows.
    #
    # This replaces an earlier form that built a [0..tileN-1] column ramp from a
    # two-entry constant table addressed by an is_last predicate, then compared
    # with `Leq`. That was six more nodes and, worse, a second memory *source*
    # whose stream had to stay in step with `qkt` across the join. `MaskCol` is
    # the primitive that was actually wanted.
    #
    # `MaskRow` cannot be used: it emits a [rows,1] row selector, and padding
    # runs along the KV axis, which is dimension 1 of a `qkt` tile. Neither op
    # has a fabric opcode (`MASK_ROW_BF16` falls back to `AddBf16`), which is
    # irrelevant here -- `mkALU` is a stub, so no Bluesim value is real. What
    # must be right is the node's dataflow, latency and stop-token behaviour.
    #
    # A SEPARATE lift of `seq_len_metadata`, not a tap off `ctr_bc`: `ctr_bc`
    # feeds the three Scans, which are *downstream* of the mask join, and one
    # Broadcast spanning both sides of a join cannot hand a copy to the mask
    # until the Scans take theirs while the Scans wait on the mask.
    ctr_for_mask = RepeatStatic(
        step_graph,
        seq_len_metadata,
        repeat_factor=model_config.num_kv_heads,
        group_id=group_id_mask,
    )
    ctr_for_mask_bc = Broadcast(
        graph=step_graph, input=ctr_for_mask, num_consumers=2, group_id=group_id_mask
    )
    # Everything that does not vary per KV tile is computed ONCE per
    # (request, head), so only a single value has to be lifted across the ragged
    # axis. Rearranging
    #     count(n) = (offset+1) + (n_tiles-1-n)*tileN
    # as
    #     count(n) = [ (offset+1) + (n_tiles-1)*tileN ] - n*tileN
    #                 \_______________ base ________/
    # leaves `base` per-request and needs ONE `RepeatRef` instead of two. That
    # matters: the per-tile lifts are PMU meta units and this phase is one PMU
    # short, whereas the arithmetic below lands on CUs, which have slack.
    base = BinaryMap(
        graph=step_graph,
        in1=UnaryMap(
            graph=step_graph,
            input=UnaryMap(
                graph=step_graph,
                input=(ctr_for_mask_bc, 0),
                fn=map_fn.SubImmediate(1),
                write_back_mu=False,
                compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_mask,
            ),
            fn=map_fn.MulImmediate(int(tile_N)),
            write_back_mu=False,
            compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=group_id_mask,
        ),
        in2=UnaryMap(
            graph=step_graph,
            input=RepeatStatic(
                step_graph,
                offset_metadata,
                repeat_factor=model_config.num_kv_heads,
                group_id=group_id_mask,
            ),
            fn=map_fn.AddImmediate(1),
            write_back_mu=False,
            compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=group_id_mask,
        ),
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_mask,
    )
    # 0, 1, ... n_tiles-1: one scalar per KV logical tile, zipping 1:1 with
    # `qkt` over the ragged DynN axis.
    tile_idx = FlatmapCounter(
        graph=step_graph, input=(ctr_for_mask_bc, 1), group_id=group_id_mask
    )
    # Adopt `qkt`'s ragged DynDim instead of the fresh one `FlatmapCounter`
    # mints. Both axes count the same thing -- KV tiles for this (request, head)
    # -- but symbolically they were unrelated: `qkt`'s is `CacheReadAddrGen_N`,
    # the counter's is `FlatmapCounter_N`, and `.expr.equals()` between them is
    # False. `BinaryMap` only compares *static* dims, so the mismatch passes
    # every Python check and then two independent dynamic axes reach the fabric,
    # where the join at `masked_prod` has nothing forcing the two sides to
    # advance together.
    #
    # Same idiom stage 2 already uses on `control_for_partition_key`
    # ("replace the dyn dim in the control stream based on the info we already
    # know"). Assigning it here propagates: `RepeatRef` takes its shape from its
    # ref, and `valid_cols`/`mask` inherit from that.
    tile_idx.stream.shape = (
        tile_idx.stream.shape[:-1] + (get_stream(qkt).shape[-1],)
    )
    tile_idx_bc = Broadcast(
        graph=step_graph, input=tile_idx, num_consumers=2, group_id=group_id_mask
    )
    valid_cols = BinaryMap(
        graph=step_graph,
        in1=RepeatRef(
            graph=step_graph,
            input=base,
            ref=(tile_idx_bc, 0),
            group_id=group_id_mask,
        ),
        in2=UnaryMap(
            graph=step_graph,
            input=(tile_idx_bc, 1),
            fn=map_fn.MulImmediate(int(tile_N)),
            write_back_mu=False,
            compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=group_id_mask,
        ),
        fn=map_fn.Sub(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_mask,
    )
    mask = UnaryMap(
        graph=step_graph,
        input=valid_cols,
        fn=map_fn.MaskCol(tile_dtype_qkt),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_mask,
    )
    # qkt' = mask*(qkt + BIG) - BIG
    #
    # Algebraically identical to the earlier qkt*mask + (mask-1)*BIG, but uses
    # `mask` ONCE instead of twice, which removes its Broadcast -- a PMU meta
    # unit, and this phase is exactly one PMU over. Still one node per real
    # operation, so the op count the timing reflects is unchanged (in fact one
    # fewer: 3 nodes instead of 4).
    #
    # mask=1 -> (qkt + BIG) - BIG = qkt.  mask=0 -> 0 - BIG = -BIG.
    qkt_biased = UnaryMap(
        graph=step_graph,
        input=qkt,
        fn=map_fn.AddImmediate(MASK_BIG),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    masked_biased = BinaryMap(
        graph=step_graph,
        in1=qkt_biased,
        in2=mask,
        fn=map_fn.Mul(),
        write_back_mu=False,
        compute_bw=compute_bw["intra_tile_rowsum"],
        group_id=group_id_attn,
    )
    qkt_masked = UnaryMap(
        graph=step_graph,
        input=masked_biased,
        fn=map_fn.AddImmediate(-MASK_BIG),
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
    group_id_mask: int = 0,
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
            offset_metadata=offset_metadata,
            compute_bw=compute_bw,
            group_id_attn=group_id_attn,
            group_id_mask=group_id_mask,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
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
