from types import NoneType
from networkx import MultiDiGraph
from typing import Dict, Union, Tuple, List
from itertools import count

from step_py.functions import accum_fn, map_accum_fn, map_fn, init_fn
import os

from step_py.ops import *
from step_py.utility_ops import *



# ELASTICY_FLASH_DECODE_ST_FROM overrides `st_from_input` on the four merge
# epilogue zips. Default 0 preserves the verified session-1 choice (trust the
# TakeLast-derived finals side, which is what stopped BSV's strict st1==st2
# check from $fatal-ing). It is a knob because `st_from_input` decides which
# input's STOP TOKENS the zip re-emits, and therefore the end-token structure
# the whole o_proj tail downstream inherits -- and at C=2 that tail computes
# every invocation and then never terminates.

# ELASTICY_FLASH_DECODE_MERGE_ACCUM_RANK overrides `accum_rank` on the THREE
# merge-epilogue Accums (m_glob, l_glob, o_glob).
#
# Why it is a knob: at the default 1 the merge's reduction DOES NOT REDUCE.
# Measured on the L4 standalone region (scripts/flash_decode_drivers/l4.sh, C=2):
#     Sub#80: fast=12  slow=24  MISMATCH  out_End=NO
# `m_final` carries 12 tiles; `m_glob`'s Accum emits 12 (it must emit 6 = 12/C),
# and the re-expand still multiplies by C, so the zip's two inputs are 12 and 24.
# The 12 surplus tiles strand on the deep input, its End token sits behind them
# forever, the Sub therefore emits NO End, `put_done()` never fires,
# `resource_busy` never clears, and the fabric stalls -- that is the
# 20-of-256-invocations deadlock, seen from the graph.
#
# The right value is not obvious a priori because `st` counts the TWO EXTRA
# LEVELS the downtiler adds, so a logical "reduce the innermost axis" is not
# rank 1 after lowering. Sweep it and read the verdict line.
def _lmask_on() -> bool:
    """Route 3: analytic `l` correction instead of a per-step predicate.

    Pad rows are exactly zero in BOTH k_cache and v_cache here, so a pad
    position scores q.0 = 0 and contributes weight*0 = 0 to O -- the OUTPUT is
    already correct. Only the denominator is polluted, by exactly
    `n_invalid * exp(-m_final)`. Subtracting that in the EPILOGUE is exact and,
    unlike the per-step predicate (ELASTICY_RAGGED_MASK), it never feeds back
    into the cascade -- so it cannot create the reconvergent join at the
    exp_term multiply that wedges the fabric at ~11.4k cycles with 16/768
    discards.

    Assumption, stated plainly: pad cache rows must be exactly zero. True by
    construction in this harness (k_cache/v_cache are torch.zeros with only
    [:num_token_list[i]] filled); NOT true under KV-cache slot reuse.
    """
    return os.environ.get("ELASTICY_LMASK") == "1"


def _merge_accum_rank(default=1):
    import os as _os
    v = _os.environ.get("ELASTICY_FLASH_DECODE_MERGE_ACCUM_RANK")
    return default if v is None else int(v)


# ELASTICY_FLASH_DECODE_BUFFER_FINALS=1 buffers the merge epilogue's TRUE
# reconvergent fast paths: `l_final` and `o_final`.
#
# Why these and not just `m_final`: the merge is a diamond whose fork is the
# chunked SCAN (three sibling outputs m/l/o), not a Broadcast. Every
# reconvergence detector in the stack -- hwsim's `buffer_reconvergent_fast_paths`
# and the L3 fixture's `_buffer_fastpath` alike -- looks for a fan-out node, so
# all of them see the `m_final -> {m_glob, w_sub}` Broadcast and NONE of them see
# `l_final -> lw` / `o_final -> ow`. But those are fast paths of the same
# diamond: `lw` cannot fire until `w_bc` arrives, `w_bc` needs `m_glob`, and
# `m_glob` needs all C chunks. So chunk 0's `l_final`/`o_final` tiles must be
# held until chunk C-1 has been reduced.
#
# Nothing holds them, and on the fabric the C chunks are C Select CONTEXTS
# time-multiplexed on the same fabric groups: chunk 0's context only releases in
# `put_done()` once every output's end token is dequeued. `l_final`'s end token
# cannot be dequeued because `lw` is blocked on `m_glob`, which needs chunk C-1,
# which needs chunk 0's context to release. That is a closed cycle -- a genuine
# structural deadlock, not a capacity shortfall, which is exactly why buffering
# only the `m_final` fast path (`HWSIM_RECONV_CHUNKED_ONLY=1`) did not help.
#
# Evidence this is the live defect: `ELASTICY_FLASH_DECODE_SIMPLE_MERGE=1` sends
# `l_final`/`o_final` straight into rank-1 Accums (greedy consumers, no cycle)
# and the C=2 layer goes 20/256 -> 256/256 invocations with output reaching DRAM.
# `ELASTICY_FLASH_DECODE_MGLOB_FN=add` (Max->Add, chain intact) stays at 20, so
# the reduction FUNCTION is not implicated -- only the re-entrant structure is.
#
# passthrough=True is essential, not incidental: a STORING Bufferize gates chunk
# release on its token slot, which is the very thing that must not be gated here
# (measured elsewhere: C=1 no-mask went 5,460 loop closes -> 22 with a storing
# buffer). Same Bufferize + Streamify + Flatten idiom as qkv_gen.rms_norm's [T1]
# fix and the L3 fixture's `_buffer_fastpath`.
def _buffer_finals_fastpath(step_graph, tap, group_id, rank=1):
    _buf = Bufferize(graph=step_graph, input=tap, rank=rank,
                     group_id=group_id, passthrough=True)
    _stm = Streamify(graph=step_graph, input=_buf, repeat_factor=[1],
                     rank=rank, group_id=group_id)
    # Streamify appends `repeat_factor + buffer_shape`, so the stream comes back
    # one axis too deep; flatten the two innermost axes to restore the shape the
    # downstream zip expects.
    return Flatten(graph=step_graph, input=_stm, min_rank=0, max_rank=1,
                   group_id=group_id)


# ELASTICY_FLASH_DECODE_MERGE_STAGE staged bisect of the reconvergent epilogue.
# SIMPLE_MERGE showed that dropping the whole reconvergence takes the C=2 layer
# from 20/256 invocations to 256/256 with output reaching DRAM, so the defect is
# in this chain. These stages add it back one element at a time to find which:
#   0  no reconvergence at all           (== ELASTICY_FLASH_DECODE_SIMPLE_MERGE)
#   1  + m_glob Accum            (sunk)
#   2  + RepeatStatic(C) re-expand (sunk)
#   3  + w_sub zip  (the RECONVERGENCE point)  (sunk)
#   4  + Exp                      (sunk)
#   5  full epilogue (default)
# Stages 0-4 are NUMERICALLY WRONG by construction; they exist only to localise
# the structural defect. Each stage still returns the shape-correct simple tail so
# o_proj's contract holds and the graph terminates.
def _merge_stage():
    import os as _os
    v = _os.environ.get("ELASTICY_FLASH_DECODE_MERGE_STAGE")
    if v is None:
        return 0 if _os.environ.get("ELASTICY_FLASH_DECODE_SIMPLE_MERGE") == "1" else 5
    return int(v)

def _merge_st_from():
    import os as _os
    return int(_os.environ.get("ELASTICY_FLASH_DECODE_ST_FROM", "0"))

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
    # GH#3 [T5]: placement color for the ragged-mask METADATA arithmetic.
    # 0 = fall back to the attention color (which overflows it by one PMU;
    # see RAGGED_MASK_META in dynamic_combined_elasticy.py).
    group_id_mask: int = 0,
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
    chunk_factor: int = 1,
    chunk_ctr_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    group_id_merge: Union[int, None] = None,
    offset_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    group_id_mask: int = 0,
    valid_tokens_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    mask_steps_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    n_invalid_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    # GH#3 [T5]: FEED-FORWARD per-KV-step global column positions,
    # [DynB, num_kv_heads, DynN] tile [1, tileN] float32: step n carries
    # n*tileN + [1..tileN]. Built in the caller as a table-backed twin of the
    # K-cache read, so it fuses to a KvCacheRead and walks in `qkt`'s order.
    # When present and ELASTICY_MASK_PRESCAN=1, the ragged mask is applied to
    # the SCORES before scan_m instead of to exp_term -- entirely outside the
    # scan ring, so Select's index port has no consumer and is un-wired.
    step_index_ff: Union[StepOps, Tuple[StepOps, int], None] = None,
) -> StepOps:
    print(f"[L3-DBG] tail entered: chunk_factor={chunk_factor} lmask={_lmask_on()}", flush=True)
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

    FLASH-DECODING (`chunk_factor=C > 1`): the KV axis is split into C
    independent online-softmax recurrences via strided dealing (chunk `c`
    owns KV tiles `j = c mod C`), which the fabric runs as C interleaved
    `Select` contexts -- the C-fold parallelism that hides the ring's
    loop-carried latency. Requirements wired by the caller:
      - every DynN walk upstream is PADDED to a multiple of C KV tiles
        (the seq_len metadata tensor is padded at the source), so each
        chunk gets exactly `padded/C` steps;
      - `chunk_ctr_metadata` carries that per-chunk count (`padded/C`),
        replacing `seq_len_metadata` as the scans' trip count.
    Each scan's `TakeLast` then yields C per-chunk finals, merged here by
    the standard flash-decoding epilogue:
        m_glob = max_c m_c;  w_c = exp(m_c - m_glob)
        out = (sum_c w_c * O_c) / (sum_c w_c * l_c)
    The merge reduces the chunk axis, so the C>1 path returns the already-
    reduced [DynB, num_kv_heads] shape directly (no trailing Flatten).

    Padding correctness note: pad KV tiles read junk cache rows, the same
    junk class as today's intra-tile ragged padding -- both are neutralized
    by the same masking predicate once GH#3/T5 lands. Until then numerics
    under ragged lengths are as-approximate as the existing cascade; with
    uniform lengths divisible by C, padding is empty and numerics match the
    unchunked graph exactly.
    """
    rows = model_config.query_per_kvhead
    head_dim = model_config.head_dim
    assert chunk_factor >= 1
    if chunk_factor > 1:
        assert chunk_ctr_metadata is not None, (
            "chunk_factor > 1 requires a chunk_ctr_metadata stream carrying "
            "the per-chunk trip count (ceil(seq_len_tiled / C))"
        )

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
    # With chunking the scans consume the per-chunk count instead; the
    # KV walks upstream still consume the (padded) full count.
    ctr_source = chunk_ctr_metadata if chunk_factor > 1 else seq_len_metadata
    ctr_per_head = RepeatStatic(
        step_graph,
        ctr_source,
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
    # ---- GH#3 [T5]: the REAL ragged-padding predicate ----
    # Opt-in while it is being validated. When on, the mask is applied to
    # `exp_term` rather than to `qkt`, and the inert chain below is skipped.
    #
    # Why exp_term and not qkt: the predicate needs the per-KV-step index,
    # whose only coupled source is scan_m's own `Select`. Feeding scan_m's
    # INPUT from scan_m's output closes the cycle
    #     scan_m -> mask -> RowWiseMax -> scan_m
    # which a STeP graph cannot express. `exp_term` is downstream of scan_m,
    # so the same index reaches it acyclically -- and a WEIGHT only needs
    # zeroing, so it is one multiply instead of the four-node
    # `qkt*mask + (mask-1)*BIG` chain.
    #
    # The running max is then left inflated by the unmasked pad zeros. That is
    # harmless for CORRECTNESS -- `O` and `l` scale identically with `m`, so
    # `out = O/l` is invariant (MASKING_EVALUATION.md 3.1a) -- and is verified
    # in hwsim's `flash_decoding_expterm_mask_agrees_with_score_mask`. It does
    # cost float RANGE: if every real score is strongly negative, `m` is pulled
    # up to 0 and `exp(s - m)` shrinks. Bounded by |m_real| and fine in fp32;
    # worth watching in bf16.
    ragged_mask = os.environ.get("ELASTICY_RAGGED_MASK") == "1"
    if _lmask_on() and n_invalid_metadata is None:
        raise ValueError(
            "ELASTICY_LMASK=1 needs `n_invalid_metadata` (per-request count of "
            "padded-but-invalid KV slots). Plumb it like valid_tokens_metadata."
        )
    if ragged_mask and valid_tokens_metadata is None:
        raise ValueError(
            "ELASTICY_RAGGED_MASK=1 needs `valid_tokens_metadata` (per-request "
            "num_tokens+1). It is carried as its own sidecar rather than "
            "derived from seq_len/offset because at C>1 `seq_len` is the "
            "C-PADDED tile count -- the derived value would overshoot, MaskCol "
            "would clamp to all-ones, and the mask would silently do nothing."
        )

    MASK_BIG = 1.0e30
    # GH#3 [T5] PRE-SCAN RAGGED MASK (ELASTICY_MASK_PRESCAN=1, default).
    #
    # Applies the ragged-padding mask to the SCORES, before scan_m, using the
    # feed-forward step index -- so the mask chain shares NO edge with the
    # scan ring. The ring topology becomes identical to the mask-off control,
    # which completes; every post-scan variant deadlocked because the chain
    # hung off Select's index port inside a slack-free loop. With no consumer
    # left on that port, the T5 pass un-wires it and Select never lockstep-
    # stalls on it.
    #
    # The predicate is CHUNK-INVARIANT here: `step_index_ff` walks the
    # request's full padded KV axis (0..N-1, same order as the K-cache reads
    # and therefore as `qkt`), and `valid_tokens_metadata` is the request-
    # global valid count, so `iota + n*tileN <= total_valid` needs no
    # per-chunk arithmetic at any C.
    #
    # Masking scores (not exp_term) is also the numerically cleaner form: the
    # running max is no longer inflated by pad columns.
    # ELASTICY_MASK_PRESCAN_CTR=1: get the per-KV-step index from the fabric's
    # ragged index counter instead of from an off-chip position table.
    #
    # Configs.bsv documents `Tag_FlatMapCounter` as EXACTLY this, for EXACTLY
    # this mask: "scalar N -> 0 1 .. N-1, one run per input tile ... a *ragged*
    # index source: fed a per-request extent it emits exactly that many
    # indices, which a static CounterConfig.max cannot express. The index side
    # of a ragged-padding mask (GH #3): pos = FlatMapCounter(per-request padded
    # extent)". It is implemented (ReconfigurableMetaUnit.bsv, HwSimCounter.bsv)
    # and codegen'd (packed_codegen.rs:158).
    #
    # The comment ~line 807 of this file claiming `Tag_FlatMapCounter` is
    # "absent from Configs.bsv" is STALE -- the hardware side landed after it
    # was written. The `step_index_ff` position table exists only to route
    # around that no-longer-real limitation, and it is expensive in the way
    # that matters: contract_kv_cache fuses it into a THIRD KvCacheRead (the
    # mask-off control has two, K and V), which is the last structural
    # difference between every wedging arm and the passing control. It is also
    # indefensible on its own terms -- it goes off-chip to read loop-index
    # arithmetic, and shows up as a spurious read stream in exactly the
    # bandwidth numbers this sweep exists to report.
    _use_ctr = os.environ.get("ELASTICY_MASK_PRESCAN_CTR", "0") == "1"
    _prescan = (
        ragged_mask
        and (step_index_ff is not None or _use_ctr)
        and os.environ.get("ELASTICY_MASK_PRESCAN", "1") == "1"
    )
    if _prescan:
        _g_mask_pre = group_id_mask if group_id_mask else group_id_attn
        _use_col = os.environ.get("ELASTICY_MASK_PRESCAN_COL", "1") == "1"
        if _use_ctr:
            # Its own RepeatStatic off `ctr_source` rather than a 4th leg on
            # `ctr_bc`: that Broadcast is all-dequeue with no per-consumer
            # buffering, so hanging the mask off it would make the counter
            # advance at the rate of the slowest Scan AND couple the mask into
            # the ring barrier -- the exact coupling the pre-scan design exists
            # to avoid. One extra RepeatStatic is cheap next to deleting a
            # whole KvCacheRead.
            # `seq_len_metadata`, NOT `ctr_source`. ctr_source is
            # `chunk_ctr_metadata` at C>1 -- the PER-CHUNK tile count -- so the
            # counter would restart every chunk and `base = pos*tileN` would be
            # a within-chunk offset, masking the wrong columns in every chunk
            # but the first. `seq_len_metadata` is the request's FULL padded
            # KV-tile count at every C, which is what makes the predicate
            # chunk-invariant -- the same property the off-chip position table
            # provided by walking the whole padded axis.
            #
            # NOTE at C>1 with STRIDED dealing (chunk c owns steps j = c mod C)
            # a plain 0..N-1 counter is still not the per-chunk global index;
            # that needs `pos*C + c`. Correct as written for C=1 and for
            # sequential dealing; see MASK_HANDOFF_3 before trusting C>1.
            # INDEPENDENT source, not a tap on `seq_len_metadata`: that stream
            # feeds the Scans' trip count through an all-dequeue Broadcast, so
            # sharing it couples the mask chain into the ring (measured: a
            # sink-terminated partial chain -> 0 invocations, worse than the
            # full mask's 12). `mask_steps_metadata` is its own MetadataGen on
            # the attention colour carrying the same per-request padded tile
            # count, so it costs no boundary crossing and no shared consumer.
            # MEASURED WORSE, default OFF. Arm I1 (independent MetadataGen on
            # the attention colour) got 0 invocations vs F1's 12 with the plain
            # seq_len_metadata tap -- so the shared-stream coupling theory is
            # REFUTED. Opt in with ELASTICY_MASK_OWN_STEPS=1 to reproduce.
            _steps_src = (mask_steps_metadata
                          if (mask_steps_metadata is not None
                              and os.environ.get("ELASTICY_MASK_OWN_STEPS") == "1")
                          else seq_len_metadata)
            _ctr_for_mask = RepeatStatic(
                step_graph, _steps_src,
                repeat_factor=model_config.num_kv_heads,
                group_id=group_id_attn,
            )
            _step_pos = FlatmapCounter(
                graph=step_graph, input=_ctr_for_mask, group_id=group_id_attn,
            )
            # base column of step n = n * tileN.
            _pos_src = UnaryMap(
                graph=step_graph, input=_step_pos,
                # int, NOT float: sim/__init__.py branches on the Python
                # type -- an int sets the proto's `constant` field, a float
                # sets `constant_float`. The parser's UInt arm reads
                # `mul_constant.constant.unwrap()` and the counter stream is
                # UInt, so a float here panics with "called Option::unwrap()
                # on a None value" at simple_step_perf_parser.rs:589.
                fn=map_fn.MulImmediate(int(tile_dtype_qkt.shape[1])),
                write_back_mu=False,
                compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
            )
        else:
            _pos_src = step_index_ff
        # BISECT (ELASTICY_MASK_BISECT=N): build the chain only N deep, sink
        # the partial result, and leave qkt UNMASKED. Every stage runs on the
        # SAME pinned + ballast-free base that drains (P2, 28,655), so the
        # first N that wedges names the culprit node exactly.
        #   1 pos source only            (index stream exists, nothing else)
        #   2 + total_valid RepeatStatic (the per-request metadata tap)
        #   3 + RepeatRef                (the per-step re-expansion)
        #   4 + Sub                      (valid_cols)
        #   5 + MaskCol                  (the predicate tile)
        #   6 + AddImm/MulImm            (the penalty, still not applied)
        #   0 full mask, applied (default)
        _bisect = int(os.environ.get("ELASTICY_MASK_BISECT", "0"))
        if _bisect == 1:
            ConsumerContext(graph=step_graph, input=_pos_src, group_id=group_id_attn)
            qkt_masked = qkt
            _bisect_done = True
        else:
            _bisect_done = False
        _pos_bc = Broadcast(
            graph=step_graph, input=_pos_src, num_consumers=2,
            group_id=group_id_attn,
        )
        _total_valid = RepeatStatic(
            step_graph, valid_tokens_metadata,
            repeat_factor=model_config.num_kv_heads, group_id=_g_mask_pre,
        )
        if _bisect == 2:
            # Both Broadcast legs need a consumer (it is all-dequeue), plus the
            # metadata tap itself.
            ConsumerContext(graph=step_graph, input=(_pos_bc, 0), group_id=group_id_attn)
            ConsumerContext(graph=step_graph, input=(_pos_bc, 1), group_id=group_id_attn)
            ConsumerContext(graph=step_graph, input=_total_valid, group_id=group_id_attn)
            qkt_masked = qkt
            _bisect_done = True
        # At stage 2 the Broadcast legs are already sunk, so RepeatRef must NOT
        # be built -- referencing a sunk leg leaves ChannelID with no producer
        # and the parser panics ("consumed by node ... but has no producer").
        _total_valid_per_step = None if _bisect == 2 else RepeatRef(
            graph=step_graph, input=_total_valid, ref=(_pos_bc, 0),
            group_id=group_id_attn,
        )
        if _bisect == 3:
            ConsumerContext(graph=step_graph, input=_total_valid_per_step, group_id=group_id_attn)
            ConsumerContext(graph=step_graph, input=(_pos_bc, 1), group_id=group_id_attn)
            qkt_masked = qkt
            _bisect_done = True
        # Stages 4-6 and the apply: skipped entirely once a bisect stage has
        # sunk its partial chain. NOT building them is the point -- G0 showed
        # that building the full chain and merely not applying it is itself a
        # failing config (0 invocations), so 'build all, apply none' cannot
        # localise anything.
        if not _bisect_done:
            if _use_col:
                # PRESCAN v2 (COL): `step_index_ff` carries the [1,1] SCALAR base
                # column of each KV step (n*tileN, table-backed KvCacheRead twin).
                # valid_cols = total_valid - base is a scalar Sub, and MaskCol
                # expands it to the [1, tileN] predicate tile.
                #
                # Why scalar->MaskCol instead of the [1,tileN] positions + Leq the
                # first prescan arm used: the Leq's tiled operand enters the
                # DOWNTILED attention context from the cache context, and the
                # NOMASK91B/PRE91C flit diff showed its group structure never
                # matches the fold-split cascade (the healthy zip sees identical
                # st on all ports; the Leq arm's mask port disagreed on every
                # tile and under-delivered). A SCALAR operand takes the
                # downtiler's dedicated MaskCol fan-out adapter (Flatten +
                # RepeatStatic per sub-tile -- added for exactly this op), which
                # regenerates the cardinality inside the downtiled context
                # instead of importing it. MASK_COL has no fabric opcode (falls
                # back to Add) -- irrelevant for Bluesim, whose ALU is a stub;
                # dfsim, the numeric authority, runs the un-downtiled graph where
                # MaskCol is implemented and exact.
                # [T1] BUFFER THE SHORT LEG OF THE POSITION DIAMOND
                # (ELASTICY_MASK_POS_T1=1, default ON).
                #
                #   _pos_bc --leg0--> RepeatRef --+
                #           \--leg1---------------> Sub      (reconverge)
                #
                # RepeatRef consumes the REF leg to establish per-group
                # cardinality before it emits, so the DIRECT leg has to be held
                # meanwhile -- and Broadcast.bsv sets `accept_wire <= all_dequeued`
                # with no per-consumer buffering. This is the [T1]
                # reduce-and-re-expand shape, but `buffer_reconvergent_fast_paths`
                # only pattern-matches `Accum -> RepeatStatic N`, so it never fires
                # on a RepeatRef and the leg goes unbuffered.
                #
                # Measured on arm CTR (uniform-91, counter index): the two legs of
                # this Broadcast delivered 40 vs 21 into the SAME group, and the
                # scan ring completed ZERO invocations -- every Select parked at
                # step 1 of 3 waiting for a feedback tile that never came.
                #
                # NOTE this is a DIFFERENT diamond from ELASTICY_MASK_PRESCAN_T1,
                # which buffers the qkt edge into the apply zip. That one measured
                # as noise (10,201 -> 10,321) because it was never the blocked leg.
                # A single PASSTHROUGH Bufferize, NOT the Bufferize+Streamify+
                # Flatten idiom used on the qkt fast path. Those are different
                # things: Streamify appends `repeat_factor + buffer_shape` and the
                # Flatten then has to undo it, which is shape surgery this stream
                # does not need -- it is a [1,1] scalar, already the right shape.
                # What is missing here is pure SLACK on the leg, and a passthrough
                # Bufferize is exactly that. `passthrough=True` also matters on its
                # own: a STORING Bufferize gates release on the token slot, which
                # the exp_term note in this file records as measuring strictly
                # worse.
                _pos_direct = (_pos_bc, 1)
                # Default OFF: a bare Bufferize changes the STeP stream type
                # ("Both inputs to Sub must be of type Tile"), and wrapping it in
                # Streamify+Flatten to restore the type is shape surgery a [1,1]
                # scalar does not need. The right object is a passthrough PMU on
                # the EDGE, which is expressible at the hwsim level instead --
                # see HWSIM_RECONV_REPEATREF in phased_pnr.rs.
                if os.environ.get("ELASTICY_MASK_POS_T1", "0") == "1":
                    _pos_direct = Bufferize(
                        graph=step_graph, input=(_pos_bc, 1), rank=1,
                        group_id=group_id_attn, passthrough=True,
                    )
                valid_cols_pre = BinaryMap(
                    graph=step_graph, in1=_total_valid_per_step, in2=_pos_direct,
                    fn=map_fn.Sub(),
                    write_back_mu=False,
                    compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn, st_from_input=0,
                )
                if _bisect == 4:
                    ConsumerContext(graph=step_graph, input=valid_cols_pre, group_id=group_id_attn)
                    _bisect_done = True
                    mask_pre = None
                else:
                    mask_pre = UnaryMap(
                        graph=step_graph, input=valid_cols_pre,
                        fn=map_fn.MaskCol(tile_dtype_qkt),
                        write_back_mu=False,
                        compute_bw=compute_bw["intra_tile_rowsum"],
                        group_id=group_id_attn,
                    )
                    if _bisect == 5:
                        ConsumerContext(graph=step_graph, input=mask_pre, group_id=group_id_attn)
                        _bisect_done = True
            else:
                # PRESCAN v1 (Leq on [1,tileN] positions). KNOWN BAD on hardware:
                # see the COL comment above. Kept for A/B only.
                mask_pre = BinaryMap(
                    graph=step_graph, in1=(_pos_bc, 1), in2=_total_valid_per_step,
                    fn=map_fn.Leq(),
                    write_back_mu=False,
                    compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn, st_from_input=0,
                )
            # qkt' = qkt*mask + (mask-1)*BIG -- same decomposition as the inert
            # chain below, minus its qkt broadcast: the predicate no longer
            # derives from qkt, so `masked_prod` is qkt's only mask-path consumer.
            # st_from_input=0 on both zips: the mask side's stop-token numbering
            # comes from the CacheReadAddrGen chain, not this cascade (same
            # reasoning as the `pv` zip, which $fatal'd without it).
            # ADDITIVE-ONLY APPLY (ELASTICY_MASK_APPLY_ADD=1).
            #
            #     qkt' = qkt + (mask - 1)*BIG
            #
            # instead of the multiplicative-plus-penalty form below. Same result:
            # valid columns get +0 and are bit-EXACT (they are not multiplied at
            # all); pad columns get -BIG, which dominates any finite garbage the
            # pad slots hold, exactly as `qkt*0 + (0-1)*BIG` did.
            #
            # Why it matters structurally -- this is a graph fix, not a tweak:
            #   * 3 nodes instead of 5. The attention color is AT the fabric's
            #     capacity, and `plan_phases` is a greedy sliding window: the two
            #     extra nodes are part of what stops color 9 (o_proj) from packing
            #     into attention's phase, which is what turns the attention->o_proj
            #     crossing into a real release-on-end-token phase barrier.
            #   * NO Broadcast. The two-term form fans `mask_pre` out to a SHORT
            #     leg (-> Mul -> Add) and a LONG leg (-> AddImm -> MulImm -> Add)
            #     that reconverge at the apply zip. Broadcast.bsv sets
            #     `accept_wire <= all_dequeued` with no per-consumer buffering, so
            #     that fan-out is exactly the [T1] reduce-and-re-expand shape the
            #     codebase already documents as a wedge source. Additive-only has
            #     one consumer, so the diamond does not exist.
            # Stages 4-5 set _bisect_done INSIDE the outer guard, so the apply
            # needs its own check: mask_pre is None (stage 4) or already sunk
            # (stage 5), and qkt must pass through unmasked.
            if _bisect_done:
                qkt_masked = qkt
            else:
                _apply_add = os.environ.get("ELASTICY_MASK_APPLY_ADD", "0") == "1"
                mask_pre_bc = mask_pre if _apply_add else Broadcast(
                    graph=step_graph, input=mask_pre, num_consumers=2,
                    group_id=group_id_attn,
                )
                # T1 buffer on the qkt edge into the apply join (default ON). The
                # PREAZ/PRE91k autopsy showed the scan ring wedging at ctr_bc with the
                # mask chain fully outside the ring, so the chain was never the wedge;
                # the one structural delta from every completing config is that
                # ragged arms shortened the qkt->scan_m path. The inert chain's
                # HISTORY note documents the same failure when it was deleted, and
                # names this idiom (Bufferize+Streamify+Flatten) as the fix for the
                # reconvergent fast path.
                _qkt_in = qkt
                if os.environ.get("ELASTICY_MASK_PRESCAN_T1", "1") == "1":
                    _qkt_in = _buffer_finals_fastpath(
                        step_graph, qkt, group_id_attn, rank=1
                    )
                masked_prod = None if _apply_add else BinaryMap(
                    graph=step_graph, in1=_qkt_in, in2=(mask_pre_bc, 0),
                    fn=map_fn.Mul(),
                    write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn, st_from_input=0,
                )
                mask_pre_inv = UnaryMap(
                    graph=step_graph,
                    input=mask_pre_bc if _apply_add else (mask_pre_bc, 1),
                    fn=map_fn.AddImmediate(-1.0),
                    write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn,
                )
                # STAGED ABLATION (ELASTICY_MASK_STAGE):
                #   2 (default) full mask
                #   1           IDENTICAL graph, inert penalty (MulImmediate(0.0)):
                #               every node, edge, context and cardinality is the same,
                #               only the constant changes -- and on Bluesim the ALU is
                #               a stub (compute_binary = x+y regardless of opcode) so
                #               stage 1 and stage 2 are the SAME HARDWARE BEHAVIOUR.
                #               If 1 drains and 2 does not, the difference cannot be
                #               structural and something is very wrong with that claim.
                #   0           chain built but NOT applied: qkt_masked = qkt, mask
                #               sunk into a Printer. Separates "the chain exists and
                #               costs resources" from "the chain feeds the ring".
                #
                # This redoes the NO_APPLY ablation properly. The original
                # (MASK_HANDOFF_2) was confounded: sp_Mnoapply compiled to 11 colours
                # with no colour_13 at all, so it never built the metadata chain, and
                # it deadlocked at 187,584 rather than completing as reported.
                _stage_mask = int(os.environ.get("ELASTICY_MASK_STAGE", "2"))
                mask_pre_penalty = UnaryMap(
                    graph=step_graph, input=mask_pre_inv,
                    fn=map_fn.MulImmediate(MASK_BIG if _stage_mask >= 2 else 0.0),
                    write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn,
                )
                if _stage_mask == 0:
                    ConsumerContext(graph=step_graph, input=mask_pre_penalty, group_id=group_id_attn)
                # Additive-only zips qkt itself against the penalty (valid -> +0);
                # the two-term form zips the already-multiplied product instead.
                qkt_masked = qkt if _stage_mask == 0 else BinaryMap(
                    graph=step_graph,
                    in1=_qkt_in if _apply_add else masked_prod,
                    in2=mask_pre_penalty,
                    fn=map_fn.Add(),
                    write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                    group_id=group_id_attn, st_from_input=0,
                )
    elif os.environ.get("ELASTICY_NO_MASK") == "1" or ragged_mask:
        # The mask chain is numerically INERT (predicate is all-ones, so
        # mask == 1 and penalty == 0): it masks nothing and leaves numerics
        # byte-identical. Bypassing it deletes 8 nodes -- 6 ElementWise and 2
        # Meta -- and with them a T1 reconvergence:
        #     Broadcast(qkt, 2) -> [4-node mask chain] -> BinaryMap <- fast path
        # Those freed ElementWise tiles are what let the flash-decode merge
        # share the attention color: in-phase the merge needs CU 17 against
        # the fabric's 16, and the fabric size is fixed.
        #
        # HISTORY: bf59198 deleted this outright and ecbf257 reverted it,
        # because the deletion ALSO removes nodes that were incidentally
        # holding tiles on that path (FA then deadlocked at CC 24,705). Hence
        # opt-in. If that stall reappears, the companion fix is the [T1] idiom
        # (Bufferize + Streamify + Flatten on the reconvergent fast path), the
        # same shape as qkv_gen.rms_norm.
        qkt_masked = qkt
        # PROBE (ELASTICY_QKT_DELAY=N): insert N numerically INERT
        # AddImmediate(0.0) nodes between qkt and scan_m, with NO mask chain
        # and no Broadcast anywhere.
        #
        # This separates the two explanations that every mask arm confounds:
        # (a) something about the MASK (its data, its tokens, its fan-out), vs
        # (b) simply lengthening the qkt -> scan_m path inside the scan ring.
        # ELASTICY_MASK_CONST=1 (an all-ones mask, numerically inert but
        # structurally full) already deadlocks, which points at (b) -- but it
        # still carries the whole chain, a Broadcast and a foreign-context
        # operand. This probe carries NONE of that: one extra unary Map per
        # count, same context, single consumer, no new inputs to the cascade.
        # If N=1 wedges the ring, the mask is a bystander.
        _qkt_delay = int(os.environ.get("ELASTICY_QKT_DELAY", "0"))
        for _i in range(_qkt_delay):
            qkt_masked = UnaryMap(
                graph=step_graph, input=qkt_masked,
                fn=map_fn.AddImmediate(0.0),
                write_back_mu=False,
                compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
            )
    else:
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
        chunk_factor=chunk_factor,
        emit_index=ragged_mask and os.environ.get("ELASTICY_MASK_FAKE_INDEX") != "1",
        group_id=group_id_attn,
    )
    # The flash-decoding merge needs each chunk's final running max, which
    # the unchunked graph never taps -- hence the third consumer.
    # ELASTICY_MASK_BUFFER_SELOUT=1 -- decouple the Select's two outputs OUTSIDE
    # the unit. Select commits a step only when BOTH out0 and out2 are taken, so
    # the m_next side is held hostage to the (much deeper) mask side. A
    # passthrough Bufferize on EACH output always accepts, so the Select can
    # always commit and the buffers absorb the rate difference.
    #
    # This is INSIDE the ring (scan_m -> mask -> Mul -> rowsum -> scan_l ->
    # ctr_bc -> scan_m), which is the point: every previous buffer attempt sat
    # outside it and could not add slack where the cycle needed it. Pair with
    # HWSIM_MIN_STORAGE_LIMIT, or the RMU input gate refuses tiles regardless of
    # passthrough (ReconfigurableMemoryUnit.bsv ~229 has no passthrough
    # exemption).
    # =2 -> BARE passthrough Bufferize, no Streamify/Flatten wrapper.
    # BufferizeConfig: in passthrough mode "stop-token/rank/repeat/parallel/
    # accum are all ignored; only end-token semantics are preserved". So the
    # rank round-trip that the Bufferize+Streamify+Flatten idiom exists to undo
    # NEVER HAPPENS here -- the wrapper adds two token-manipulating nodes for
    # nothing, and reintroduces exactly the perturbation passthrough avoids.
    # =1 keeps the wrapper so the two can be compared.
    _selout_mode = os.environ.get("ELASTICY_MASK_BUFFER_SELOUT", "0")
    _sel_out0 = (scan_m, 0)
    if _selout_mode in ("1", "2"):
        _b0 = Bufferize(graph=step_graph, input=(scan_m, 0), rank=1,
                        group_id=group_id_attn, passthrough=True)
        if _selout_mode == "2":
            _sel_out0 = _b0
        else:
            _s0 = Streamify(graph=step_graph, input=_b0, repeat_factor=[1], rank=1,
                            group_id=group_id_attn)
            _sel_out0 = Flatten(graph=step_graph, input=_s0, min_rank=0, max_rank=1,
                                group_id=group_id_attn)

    m_next_bc = Broadcast(
        graph=step_graph,
        input=_sel_out0,
        # +1 when the FAKE_INDEX probe taps m_next as a stand-in for the
        # Select index port. Sizing these broadcasts exactly is load-bearing:
        # an unallocated tap has no producer and PnR panics 300 lines later.
        num_consumers=(3 if chunk_factor > 1 else 2)
        + (1 if os.environ.get("ELASTICY_MASK_FAKE_INDEX") == "1" else 0)
        # ELASTICY_LMASK (route 3) needs m_final at C=1, where the unchunked
        # graph otherwise never taps it. At C>1 tap 2 already exists.
        # NOT widened for route 3: `m_next_bc`'s packer group already spends
        # all 4 of its out-ports, so a third tap panics port_assignment with
        # "group N out-degree 5 exceeds usable_ports=4". Route 3 instead hangs
        # a SECOND Broadcast off tap 1 (see `_m_src_bc` below), which leaves
        # this node's fan-out -- and therefore its group's port count -- alone.
        ,
        group_id=group_id_attn,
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
    # [T1] `qkt_bc` is a reconvergent fan-out: one tap drives the running-max
    # scan, the other is this zip's FAST operand -- and this zip needs
    # `m_next` back OUT of that scan's ring. So the qkt tile must be held for
    # the ring's whole latency (~23 cycles), and nothing holds it once the
    # inert mask chain is bypassed: the mask's 4-node chain was incidentally
    # providing that storage, which is exactly why ecbf257 had to revert
    # bf59198's removal (FA deadlocked at CC 24,705 without it).
    #
    # ELASTICY_BUFFER_QKT_FASTPATH=1 supplies it explicitly, using the same
    # Bufferize + Streamify + Flatten idiom as qkv_gen.rms_norm's [T1] fix.
    #
    # GH#3 [T5]: `ragged_mask` ALSO bypasses the inert chain, and its own nodes
    # sit on the `exp_term` path -- downstream of the scan -- so they do NOT
    # restore this storage. Measured: DEADLOCK DETECTED at cycle 18,170, all
    # four schedulers unfinished, which is the same failure mode and the same
    # neighbourhood as the CC 24,705 one above. So the explicit buffer defaults
    # ON whenever the chain is bypassed for ANY reason; set
    # ELASTICY_BUFFER_QKT_FASTPATH=0 to force it off.
    _qkt_fast = (qkt_bc, 1)
    _buf_env = os.environ.get("ELASTICY_BUFFER_QKT_FASTPATH")
    if _buf_env == "1" or (_buf_env != "0" and ragged_mask):
        # passthrough=True is essential, not incidental: a STORING Bufferize
        # gates chunk release on the token slot, and that round trip made this
        # strictly worse (C=1 no-mask went from 5,460 loop closes to 22).
        # Passthrough stores without ever gating on the token slot.
        _qkt_buf = Bufferize(
            graph=step_graph, input=(qkt_bc, 1), rank=1, group_id=group_id_attn,
            passthrough=True,
        )
        _qkt_stm = Streamify(
            graph=step_graph, input=_qkt_buf, repeat_factor=[1], rank=1,
            group_id=group_id_attn,
        )
        # Streamify appends `repeat_factor + buffer_shape`, so the stream comes
        # back one axis too deep; flatten the two innermost axes to restore the
        # shape this zip expects.
        _qkt_fast = Flatten(
            graph=step_graph, input=_qkt_stm, min_rank=0, max_rank=1,
            group_id=group_id_attn,
        )

    # Route 3 needs `m_final`, but `m_next_bc` has no spare port. Relay: put a
    # 2-way Broadcast on tap 1, feed `expterm_sub` from one side and the
    # route-3 TakeLast from the other. Same total fan-out, but the extra
    # crossing is charged to THIS node's group instead of the saturated one.
    _m_src = (m_next_bc, 1)
    _m_relay = None
    if _lmask_on() and chunk_factor == 1:
        _m_src_bc = Broadcast(
            graph=step_graph, input=(m_next_bc, 1), num_consumers=2,
            group_id=group_id_attn,
        )
        _m_src, _m_relay = (_m_src_bc, 0), (_m_src_bc, 1)

    expterm_sub = BinaryMap(
        graph=step_graph,
        in1=_qkt_fast,
        in2=_m_src,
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
    # When the PRE-SCAN mask is active the predicate was already applied to
    # the scores; this whole post-scan chain (and its Select index-port tap)
    # is skipped, which is the point: no mask edge remains inside the ring.
    if ragged_mask and not _prescan:
        tile_n = tile_dtype_qkt.shape[1]
        # The metadata half runs once per request, so it gets its own color
        # (RAGGED_MASK_META): the attention color is at the fabric's capacity
        # and overflows by one PMU if this lands in it.
        _g_mask = group_id_mask if group_id_mask else group_id_attn
        # PER-REQUEST and constant along the KV axis, so it never enters the
        # recurrence: the sidecar already carries num_tokens+1, and this only
        # lifts it [DynB] -> [DynB, num_kv_heads], the same RepeatStatic idiom
        # `ctr_per_head` uses. Replaces a five-node in-graph derivation from
        # seq_len/offset that was both larger and wrong at C>1.
        _st_count = int(os.environ.get("ELASTICY_RAGGED_MASK_ST_COUNT", "1"))
        _st_apply = int(os.environ.get("ELASTICY_RAGGED_MASK_ST_APPLY", "0"))
        total_valid = RepeatStatic(
            step_graph, valid_tokens_metadata,
            repeat_factor=model_config.num_kv_heads, group_id=_g_mask,
        )

        # PER-STEP: count = total_valid - index * tile_n.
        # `MaskCol` clamps counts >= tile_n to all-ones and <= 0 to all-zeros,
        # so this one expression covers all three cases -- fully-valid tiles,
        # the ragged tile, and whole pad tiles -- with no "is this the last
        # tile?" select. That clamp is why `offset` alone was never enough:
        # applied uniformly it would mask valid columns in every earlier tile.
        # DIAGNOSTIC (ELASTICY_MASK_FAKE_INDEX=1): drive the mask chain from a
        # per-step stream that is NOT the Select index port -- m_next * 0.
        # Identical node count, shapes and cardinality; the only difference is
        # that Select emits no second output.
        #
        # This isolates the one thing dfsim structurally cannot test. In
        # hardware Select retires its data and index ports in LOCKSTEP (neither
        # commits until both are taken), so a mask chain that backpressures
        # stalls the m-recurrence itself. Unbounded dfsim channels never
        # backpressure, which is why the same graph completes there while
        # Bluesim deadlocks -- and why every buffer added to the chain makes
        # the deadlock EARLIER (17.5k -> 11.8k) rather than later.
        #
        # Numerically meaningless (count becomes total_valid, so MaskCol clamps
        # to all-ones); it is a structural probe only.
        if os.environ.get("ELASTICY_MASK_FAKE_INDEX") == "1":
            idx_scaled = UnaryMap(
                # tap 2 at C=1 (0=rescale, 1=expterm); the broadcast is
                # widened by one above when this probe is enabled.
                graph=step_graph, input=(m_next_bc, 3 if chunk_factor > 1 else 2),
                fn=map_fn.MulImmediate(0.0),
                write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
            )
        else:
            # DECOUPLE THE INDEX PORT FROM THE RING.
            #
            # `Select` retires its data and index ports in LOCKSTEP -- neither
            # commits until both are taken (Select.bsv `commit_emission`). So a
            # mask chain that is slow to accept stalls the DATA port too, and
            # with it the m-recurrence. That is invisible to dfsim, whose
            # channels are unbounded and never backpressure, which is why the
            # same graph completes there and deadlocks on the fabric.
            #
            # A passthrough Bufferize on the index output always accepts, so
            # Select never waits on that port; the chain then drains at its own
            # pace. This absorbs a LATENCY difference (the chain is ~5 nodes
            # deeper) not a throughput one -- both sides produce exactly one
            # tile per step -- so modest depth is enough. If instead the chain
            # were persistently slower, this would only DELAY the deadlock,
            # which is the signature to watch for.
            #
            # Note this is NOT the same as the qkt/exp_term buffers, which sat
            # inside the coupled path and made things monotonically worse
            # (17.5k -> 11.8k): those added length without breaking the
            # coupling. Passthrough for the recorded reason -- a STORING
            # Bufferize gates release on the token slot.
            _idx_src = (scan_m, 2)
            _idx_mode = os.environ.get("ELASTICY_MASK_BUFFER_INDEX", "1")
            if _idx_mode == "2":
                # bare passthrough, no wrapper -- see `_selout_mode` above
                _idx_src = Bufferize(
                    graph=step_graph, input=(scan_m, 2), rank=1,
                    group_id=group_id_attn, passthrough=True,
                )
            elif _idx_mode == "1":
                _ib = Bufferize(
                    graph=step_graph, input=(scan_m, 2), rank=1,
                    group_id=group_id_attn, passthrough=True,
                )
                _is = Streamify(
                    graph=step_graph, input=_ib, repeat_factor=[1], rank=1,
                    group_id=group_id_attn,
                )
                _idx_src = Flatten(
                    graph=step_graph, input=_is, min_rank=0, max_rank=1,
                    group_id=group_id_attn,
                )
            idx_scaled = UnaryMap(
                graph=step_graph, input=_idx_src, fn=map_fn.MulImmediate(tile_n),
                write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
            )
        # ELASTICY_MASK_LT=1 (default): build the predicate as
        # `Leq(iota, count)` -- a BinaryMap against a constant [1..tileN] row
        # -- instead of MaskCol's scalar->tile expansion. MaskCol/MaskRow have
        # no fabric opcode (fabric_builder.rs maps MASK_ROW_BF16 to AddBf16)
        # and their downtiled form needs a per-sub-tile offset that was never
        # implemented. The Leq form has the offset IN THE DATA: the iota tile
        # physically carries 1..tileN, so after the downtiler splits it the
        # sub-tiles carry 1..16 / 17..32 and the same scalar count compares
        # correctly against both. Leq itself and the generic scalar-broadcast
        # adapter are both exercised by the working baseline.
        _use_lt = os.environ.get("ELASTICY_MASK_LT", "1") == "1"
        idx_bc = Broadcast(
            graph=step_graph, input=idx_scaled,
            num_consumers=3 if _use_lt else 2,
            group_id=group_id_attn,
        )
        # RepeatRef lifts the per-request constant onto the per-step axis. This
        # is the ONE job RepeatRef is right for here: mask_wip found it
        # "over-masks every earlier tile" when used for the whole predicate,
        # because it cannot vary per tile -- but the varying half now comes
        # from the index, and the constant half is exactly what it provides.
        total_valid_per_step = RepeatRef(
            graph=step_graph, input=total_valid, ref=(idx_bc, 0),
            group_id=group_id_attn,
        )
        # Inherit from the INDEX side (input 1): that is the per-step stream
        # the mask must stay aligned with. `total_valid_per_step` is a
        # RepeatRef-lifted per-request constant and carries the metadata
        # path's ranks, not the KV walk's.
        valid_cols = BinaryMap(
            graph=step_graph, in1=total_valid_per_step, in2=(idx_bc, 1),
            fn=map_fn.Sub(),
            write_back_mu=False, compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=group_id_attn, st_from_input=_st_count,
        )
        if _use_lt:
            import torch as _torch
            # Column positions 1..tileN so `iota <= count` means "column index
            # (0-based) < count". Constant across the whole sweep: seq length
            # only changes the number of steps (lives in `idx`), C only
            # changes the per-chunk counts (lives in `total_valid`); the tile
            # width is the single thing this depends on, and it is read off
            # tile_dtype_qkt at build time.
            _iota_row = _torch.arange(
                1, tile_n + 1, dtype=_torch.float32
            ).reshape(1, tile_n)
            _iota_load = LinearOffChipLoadRef(
                graph=step_graph, ref=(idx_bc, 2), underlying=_iota_row,
                stride=(1, 1), out_shape_tiled=(1, 1),
                tile_row=1, tile_col=tile_n, par_dispatch=1,
                group_id=group_id_attn,
            )
            # LoadRef appends its (1, 1) out_shape to the ref's stream shape;
            # merge those unit dims back so the iota is shape-compatible with
            # the per-step scalar stream it zips against.
            _iota_step = Flatten(
                graph=step_graph, input=_iota_load, min_rank=0, max_rank=2,
                group_id=group_id_attn,
            )
            mask = BinaryMap(
                graph=step_graph, in1=_iota_step, in2=valid_cols,
                fn=map_fn.Leq(),
                write_back_mu=False,
                compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
                # Stop tokens from the count side: that is the stream carrying
                # the KV walk's structure; the iota side carries the LoadRef's
                # replay ranks.
                st_from_input=1,
            )
        else:
            # ABLATION (ELASTICY_MASK_CONST=1): same node, same
            # [1,1]->[1,tileN] scalar-to-tile expansion, but an all-ones tile
            # instead of a real prefix mask. Isolates MaskCol itself --
            # including the sub-tile fan-out the downtiler now inserts for
            # scalar-input ops -- from the rest of the predicate.
            _mask_fn = (map_fn.MaskRow(tile_dtype_qkt)
                        if os.environ.get("ELASTICY_MASK_CONST") == "1"
                        else map_fn.MaskCol(tile_dtype_qkt))
            mask = UnaryMap(
                graph=step_graph, input=valid_cols,
                fn=_mask_fn,
                write_back_mu=False,
                compute_bw=compute_bw["intra_tile_rowsum"],
                group_id=group_id_attn,
            )
        # Zeroing the WEIGHT removes the pad step's contribution from both
        # `l` (via RowWiseSum) and `O` (via P@V) in a single multiply.
        # The mask creates a SECOND reconvergent diamond off scan_m:
        #     scan_m -index-> MulImm -> Broadcast -> RepeatRef -> Sub -> MaskCol -+
        #     scan_m -m_next-> expterm_sub -> Exp -----------------------------+--> Mul
        # Five nodes against two. The short leg produces faster and its FIFO
        # fills waiting for the mask, which stalls the whole cascade -- the
        # [T1] reconvergence bug class.
        #
        # Evidence this is capacity and not cardinality: dfsim (unbounded
        # channels) runs the SAME graph to completion, while Bluesim deadlocks
        # at ~17.4k cycles with and without the qkt buffer. Unbounded channels
        # hide a capacity stall but cannot hide a cardinality error or a true
        # cycle, so the defect has to be depth on the short leg.
        #
        # Same Bufferize+Streamify+Flatten idiom as the qkt fast path, and
        # passthrough for the same reason: a STORING Bufferize gates release on
        # the token slot, which measured strictly worse there.
        _mask_in = exp_term
        if os.environ.get("ELASTICY_MASK_BUFFER_EXPTERM", "1") == "1":
            _eb = Bufferize(
                graph=step_graph, input=exp_term, rank=1,
                group_id=group_id_attn, passthrough=True,
            )
            _es = Streamify(
                graph=step_graph, input=_eb, repeat_factor=[1], rank=1,
                group_id=group_id_attn,
            )
            _mask_in = Flatten(
                graph=step_graph, input=_es, min_rank=0, max_rank=1,
                group_id=group_id_attn,
            )
        # Inherit from `exp_term` (input 0): it is the authoritative cascade
        # stream, and everything downstream (rowsum -> l, pv -> O) already
        # expects its stop-token structure.
        # ABLATION (ELASTICY_MASK_NO_APPLY=1): construct the entire predicate
        # -- index port, RepeatRef, Sub, MaskCol -- but do NOT multiply it into
        # exp_term. The mask then terminates in a Printer, so the chain still
        # runs and still backpressures the index port, but the cascade is
        # numerically untouched. Separates "the chain's presence" from "the
        # chain feeding the recurrence".
        # ELASTICY_MASK_L_ONLY=1: do NOT apply here. Pad V rows are exactly
        # zero, so a pad position contributes weight*0 = 0 to O -- the OUTPUT is
        # already correct and never needed masking. Only the DENOMINATOR does.
        # Applying at exp_term (pre-broadcast) therefore masks the pv path for
        # no reason and couples it into the join. Deferring to the rowsum tap
        # removes N16 from the pv/scan_o path entirely.
        if os.environ.get("ELASTICY_MASK_L_ONLY") == "1":
            _mask_for_l = mask
            exp_term = _mask_in
        elif os.environ.get("ELASTICY_MASK_NO_APPLY") == "1":
            Printer(graph=step_graph, input=mask, group_id=group_id_attn)
            exp_term = _mask_in
        else:
            exp_term = BinaryMap(
                graph=step_graph, in1=_mask_in, in2=mask, fn=map_fn.Mul(),
                write_back_mu=False, compute_bw=compute_bw["exp"],
                group_id=group_id_attn, st_from_input=_st_apply,
            )

    exp_term_bc = Broadcast(
        graph=step_graph, input=exp_term, num_consumers=2, group_id=group_id_attn
    )

    # ---- P_j @ V_j, one KV tile per step (no accumulation: the Scan carries it) ----
    # weight_transposed=True matches the single-shot path's operand pairing, and
    # is required once the state spans more than one hardware tile: the
    # downtiler can tile MatmulT but panics on a plain Matmul.
    # st_from_input=0 declares `exp_term` (input 0) the canonical stream. This
    # is REQUIRED, not cosmetic: `formatted_v_cache`'s stop-token numbering comes
    # from its own AddressReader and has nothing to do with this cascade's
    # per-step index -- the same reasoning the reference dfsim graph records for
    # this exact node (prepack_df_sim_graph_examples.rs ~1975, "v's own st
    # numbering ... has nothing to do with this cascade's canonical per-step
    # index"). Every other glue zip in this file already sets it; `pv` was the
    # sole omission.
    #
    # Without it the emitted BinaryMapConfig carries skip_stop_token_check:False
    # and the MMU ENFORCES equality. The unmasked cascade survives only because
    # exp_term and V happen to agree; inserting the ragged mask shifts exp_term's
    # numbering by the extra Maps, they diverge, and the fabric halts with
    #   ERROR: BinaryMap received inputs with different stop tokens
    #   Input 1: <..., 3, 2>  Input 2: <..., 4, 1>
    # at ~cycle 5,000 -- a hard $fatal with no DEADLOCK line, which is why this
    # read as a "mask deadlock" for so long.
    pv = BinaryMap(
        graph=step_graph,
        in1=(exp_term_bc, 0),
        in2=formatted_v_cache,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
        group_id=group_id_attn,
        st_from_input=0,
    )
    # L_ONLY: the mask lands HERE, on the denominator leg only.
    _rowsum_in = (exp_term_bc, 1)
    if ragged_mask and os.environ.get("ELASTICY_MASK_L_ONLY") == "1":
        _rowsum_in = BinaryMap(
            graph=step_graph, in1=(exp_term_bc, 1), in2=_mask_for_l,
            fn=map_fn.Mul(), write_back_mu=False,
            compute_bw=compute_bw["exp"], group_id=group_id_attn,
            st_from_input=0,
        )
    tile_rowsum = UnaryMap(
        graph=step_graph,
        input=_rowsum_in,
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        group_id=group_id_attn,
    )

    # ---- COUNTER SLACK (ELASTICY_MASK_CTR_SLACK=1) ----
    # `ctr_bc` is a Broadcast, and Broadcast.bsv sets `accept_wire <=
    # all_dequeued`: it will not accept a new input tile until EVERY active
    # output port has dequeued the current one, with no per-consumer buffering.
    # All three Scans hang off it, so the counter advances at the rate of the
    # SLOWEST Scan and `scan_m` can never run ahead of the consumers of its own
    # index-derived output. With the ragged mask on, that closes a cycle:
    #
    #   scan_m -> index -> mask -> exp_term -> pv/rowsum -> scan_l, scan_o
    #      ^                                                      |
    #      +--------------- ctr_bc all-dequeue barrier -----------+
    #
    # Measured: cutting the single `mask -> exp_term` edge
    # (ELASTICY_MASK_NO_APPLY=1) takes the layer from a deadlock at ~11.4k to
    # past 41k and still running, while an all-ones mask (MASK_CONST) and
    # buffers on either leg all still die at ~10.8-11.8k. So the defect is this
    # cycle, not MaskCol, not the index port, and not raw capacity.
    #
    # The slack has to go on the CONSUMER legs (scan_l / scan_o), not on
    # scan_m's: scan_m is the blocked party, not the blocker. Giving l/o's
    # counter legs depth lets ctr_bc retire a tile before they are ready, so
    # scan_m can run ahead and drain the mask chain.
    def _rescale_slack(tap, which=0):
        """Slack on the rescale legs feeding scan_l / scan_o.

        This is a LATENCY gap, not a rate gap: both sides carry one tile per
        step, but the mask side is ~13 steps deeper than the m_next side. With
        no slack here, scan_m cannot lead scan_l, so the mask chain can never
        get ahead far enough to cover its own latency.

        Applied to BOTH taps deliberately: `rescale_bc` is itself all-dequeue,
        so a jammed scan_o leg (whose in2=pv is also downstream of the apply
        Mul via exp_term_bc) would re-bind the barrier in exactly the same way.

        Pair with HWSIM_MIN_STORAGE_LIMIT -- the RMU input gate
        (ReconfigurableMemoryUnit.bsv ~229) admits tiles only while
        `rank_count_r <= storage_limit` and has NO passthrough exemption, so a
        default limit of 5 makes this buffer refuse tiles regardless of the
        passthrough flag.
        """
        # "1" = both taps (6 nodes -- does NOT place: phase color_8_color_13
        #        goes 48 -> 50 native and port assignment fails)
        # "2" = bare, no wrapper (2 nodes -- does NOT build: the FRONTEND still
        #        models Bufferize as rank-consuming even in passthrough mode, so
        #        o_proj's ReshapePadStream gets a negative rank)
        # "l" = scan_l's tap only (3 nodes) -- the middle option
        _m = os.environ.get("ELASTICY_MASK_RESCALE_SLACK", "0")
        if _m == "l" and which != 0:
            return tap
        if _m == "tl" and which != 0:      # transparent, scan_l tap only
            return tap
        if _m == "to" and which != 1:      # transparent, scan_o tap only
            return tap
        if _m in ("tl", "to"):
            _m = "t"
        if _m not in ("1", "2", "l", "t"):
            return tap
        if _m == "t":
            # THE 2-NODE FORM: one transparent passthrough Bufferize per tap.
            # No Streamify/Flatten, because transparent=True makes the frontend
            # model it as the identity on the stream (see ops.py) -- which is
            # what the hardware already does in passthrough mode.
            return Bufferize(graph=step_graph, input=tap, rank=1,
                             group_id=group_id_attn, passthrough=True,
                             transparent=True)
        _b = Bufferize(graph=step_graph, input=tap, rank=1,
                       group_id=group_id_attn, passthrough=True)
        if _m == "2":
            return _b
        _s = Streamify(graph=step_graph, input=_b, repeat_factor=[1], rank=1,
                       group_id=group_id_attn)
        return Flatten(graph=step_graph, input=_s, min_rank=0, max_rank=1,
                       group_id=group_id_attn)

    def _ctr_slack(tap):
        if os.environ.get("ELASTICY_MASK_CTR_SLACK") != "1":
            return tap
        _b = Bufferize(graph=step_graph, input=tap, rank=1,
                       group_id=group_id_attn, passthrough=True)
        _s = Streamify(graph=step_graph, input=_b, repeat_factor=[1], rank=1,
                       group_id=group_id_attn)
        return Flatten(graph=step_graph, input=_s, min_rank=0, max_rank=1,
                       group_id=group_id_attn)

    # ---- running denominator and running output ----
    scan_l = Scan(
        graph=step_graph,
        in1=_rescale_slack((rescale_bc, 0), which=0),
        ctr=_ctr_slack((ctr_bc, 1)),
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["tile_wise_rowsum"],
        in2=tile_rowsum,
        fn2=map_fn.Add(),
        chunk_factor=chunk_factor,
        group_id=group_id_attn,
    )
    scan_o = Scan(
        graph=step_graph,
        in1=_rescale_slack((rescale_bc, 1), which=1),
        ctr=_ctr_slack((ctr_bc, 2)),
        output_stream_dtype=out_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(rows, head_dim), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=compute_bw["multv"],
        in2=pv,
        fn2=map_fn.Add(),
        chunk_factor=chunk_factor,
        group_id=group_id_attn,
    )

    # ---- finals: one tile per chunk recurrence ----
    l_final = TakeLast(
        step_graph, (scan_l, 0), keep_last=chunk_factor, group_id=group_id_attn
    )
    o_final = TakeLast(
        step_graph, (scan_o, 0), keep_last=chunk_factor, group_id=group_id_attn
    )

    if chunk_factor > 1:
        # ---- flash-decoding merge over the C per-chunk finals ----
        # All three finals streams are [DynB, num_kv_heads, C]:
        #   m_glob = max_c m_c;  w_c = exp(m_c - m_glob)
        #   out = (sum_c w_c * O_c) / (sum_c w_c * l_c)
        # Accum(rank=1) reduces the chunk axis, so this path lands on
        # [DynB, num_kv_heads] directly -- no trailing Flatten needed.
        #
        # The merge runs in its own group (phase) when the caller supplies
        # one: the attention color is at the fabric's CU capacity already,
        # and the merge is a post-loop, low-rate epilogue whose inputs are
        # the tiny C-finals streams -- a natural (and cheap) phase
        # boundary. The TakeLast taps stay in the attention group so only
        # those finals cross it, not the per-step loop streams.
        gid_merge = group_id_merge if group_id_merge is not None else group_id_attn
        # [FLASH-DECODE SPLIT MERGE] ELASTICY_FLASH_DECODE_SPLIT_MERGE=1 puts
        # every merge op that CONSUMES A FINALS STREAM into the ATTENTION
        # group, leaving only the final Div in the late group.
        #
        # Why: `m_next_bc` is a 3-consumer Broadcast, and a Broadcast cannot
        # advance until ALL consumers accept. Its third tap is the new
        # `m_final` TakeLast. With the merge in a LATER phase, that tap can
        # never drain (the later phase cannot start until attention finishes),
        # so the broadcast wedges, the scan ring wedges behind it, and Select
        # stalls mid-invocation -- attention never completes and the late
        # phase's groups never activate. Measured: Selects stall at i=1 with
        # 24/512 loop closes and 19 late configs never activated.
        #
        # The Div is the ONLY merge op that consumes no finals: its inputs are
        # the two Accum outputs, which are PMU-held, so that edge is a
        # `CrossingKind::ForwardBuffered` boundary (reservation, no splice) and
        # is safe to leave late. Keeping it late also matters for capacity --
        # folding the WHOLE merge into the attention color needs CU 17 vs the
        # fabric's 16; holding back the Div sheds exactly the one tile.
        gid_finals = (
            group_id_attn
            if os.environ.get("ELASTICY_FLASH_DECODE_SPLIT_MERGE") == "1"
            else gid_merge
        )
        m_final = TakeLast(
            step_graph, (m_next_bc, 2), keep_last=chunk_factor, group_id=group_id_attn
        )
        # BISECT KNOB: ELASTICY_FLASH_DECODE_SIMPLE_MERGE=1 keeps the three
        # per-chunk finals taps and the chunk-axis REDUCTION (so the shape
        # contract with o_proj still holds) but drops the RECONVERGENT part of
        # the epilogue: no m_glob Accum(Max), no RepeatStatic(C) re-expansion,
        # no Sub/Exp/Mul weighting. Just `Div(Accum(o_final), Accum(l_final))`.
        #
        # NUMERICALLY WRONG on purpose -- this is a structural bisect, not a
        # kernel. It separates two candidates that no existing configuration
        # separates, for the C=2 layer stalling at ~20 of 256 invocations with
        # nothing full and no credit starvation:
        #   (a) the finals TAPS themselves (a 3rd consumer on m_next_bc, which
        #       a Broadcast cannot advance past until all consumers accept), or
        #   (b) the reduce-and-re-expand RECONVERGENCE zipped against the
        #       unbuffered fast path -- the [T1] bug class.
        # This keeps (a) and removes (b). Drains => the reconvergence is the
        # defect. Still stalls at ~20 => the taps throttle the ring and the
        # merge structure is a red herring.
        #
        # The fixture's FD_SCANS=6 is the same experiment one level down
        # (reduce+re-expand, no zip) and it DRAINS there.
        _stage = _merge_stage()
        print(f"[L3-DBG] merge stage={_stage} cf={chunk_factor}", flush=True)

        def _simple_tail():
            """Shape-correct, numerically-wrong tail: Div(Accum(o), Accum(l))."""
            _l_glob = Accum(
                graph=step_graph, input=l_final,
                output_stream_dtype=row_tile_dtype, fn=accum_fn.Add(),
                init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
                accum_rank=1, write_back_mu=False,
                compute_bw=compute_bw["tile_wise_rowsum"], group_id=gid_finals,
            )
            _o_glob = Accum(
                graph=step_graph, input=o_final,
                output_stream_dtype=out_tile_dtype, fn=accum_fn.Add(),
                init_fn=init_fn.Zero(shape=(rows, head_dim), dtype=Float32()),
                accum_rank=1, write_back_mu=False,
                compute_bw=compute_bw["multv"], group_id=gid_finals,
            )
            return BinaryMap(
                graph=step_graph, in1=_o_glob, in2=_l_glob, fn=map_fn.Div(),
                write_back_mu=True, compute_bw=compute_bw["softmax_div"],
                group_id=gid_merge, st_from_input=_merge_st_from(),
            )

        # ELASTICY_FLASH_DECODE_EXPW_MERGE=1: the SHIFT-FREE merge.
        #
        # In the standard epilogue
        #     out = sum_c exp(m_c - m*) O_c  /  sum_c exp(m_c - m*) l_c
        # the shift m* CANCELS EXACTLY -- it is only there for numerical range.
        # The usual choice m* = max_c m_c is what forces the whole reconvergent
        # structure: a reduction over the chunk axis followed by a re-expand and a
        # zip against the un-reduced per-chunk finals.
        #
        # Choosing m* = 0 is algebraically identical and removes all of it:
        #     w_c = exp(m_c);  out = sum_c w_c O_c / sum_c w_c l_c
        # No global max, no RepeatStatic, no reconvergent zip -- just a UnaryMap
        # and the same two weighted Accums that ELASTICY_FLASH_DECODE_SIMPLE_MERGE
        # already uses. That matters because SIMPLE_MERGE reaches 256/256
        # invocations on the full layer with output reaching DRAM, so this
        # topology is known to drain; SIMPLE_MERGE's problem is only that it
        # DROPS the weights and is therefore wrong. This form keeps them.
        #
        # NUMERICAL LIMITATION, stated plainly: with m* = 0, exp(m_c) can overflow
        # for large logits, where m* = max_c m_c would not. The per-chunk maxima
        # are already applied INSIDE each chunk's own online softmax, so m_c here
        # is a residual rather than a raw logit, which makes the range far better
        # than exp(raw score) -- but this is not unconditionally safe. It is exact
        # arithmetic with a reduced dynamic range, NOT an approximation.
        # DEFAULT ON for chunk_factor > 1, following this tree's own convention
        # (qkv_gen.py: "A checkout must build something that RUNS, so the working
        # path is now the default"). The stock max-shift merge DEADLOCKS the C=2
        # decode layer -- measured, same tree and seed, only this flag differing:
        #     stock : DEADLOCK DETECTED at cycle 10,546   act=131
        #     this  : Test complete at cycle 73,457       act=142, inv=256
        # It cannot affect the unchunked path: this whole branch is inside
        # `chunk_factor > 1`, and C=1 builds no merge at all.
        #
        # Opt out with ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE=1 to get the textbook
        # max-shift epilogue back (better exponent headroom, but it does not run
        # on the fabric -- see FLASH_DECODE_PROGRESS.md).
        if os.environ.get("ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE") != "1" and \
                os.environ.get("ELASTICY_FLASH_DECODE_SIMPLE_MERGE") != "1" and \
                _merge_stage() >= 5:
            _w = UnaryMap(
                graph=step_graph, input=m_final, fn=map_fn.Exp(),
                write_back_mu=False, compute_bw=compute_bw["exp"],
                group_id=gid_finals,
            )
            _w_bc = Broadcast(
                graph=step_graph, input=_w, num_consumers=2, group_id=gid_finals
            )
            _lw = BinaryMap(
                graph=step_graph, in1=l_final, in2=(_w_bc, 0), fn=map_fn.Mul(),
                write_back_mu=False, compute_bw=compute_bw["tile_wise_rowsum"],
                group_id=gid_finals, st_from_input=_merge_st_from(),
            )
            _ow = BinaryMap(
                graph=step_graph, in1=o_final, in2=(_w_bc, 1), fn=map_fn.Mul(),
                write_back_mu=False, compute_bw=compute_bw["multv"],
                group_id=gid_finals, st_from_input=_merge_st_from(),
            )
            _lg = Accum(
                graph=step_graph, input=_lw, output_stream_dtype=row_tile_dtype,
                fn=accum_fn.Add(),
                init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
                accum_rank=1, write_back_mu=False,
                compute_bw=compute_bw["tile_wise_rowsum"], group_id=gid_finals,
            )
            _og = Accum(
                graph=step_graph, input=_ow, output_stream_dtype=out_tile_dtype,
                fn=accum_fn.Add(),
                init_fn=init_fn.Zero(shape=(rows, head_dim), dtype=Float32()),
                accum_rank=1, write_back_mu=False,
                compute_bw=compute_bw["multv"], group_id=gid_finals,
            )
            # ROUTE 3 in the SHIFT-FREE merge. This is the live C>1 path
            # (the m_glob variant below is unreachable at default settings).
            #
            # Here the exponentials cancel exactly. Chunk c's denominator is
            # normalised to m_c, so its pad pollution is n_invalid_c*exp(-m_c);
            # the merge then weights it by exp(m_c):
            #     sum_c n_invalid_c * exp(-m_c) * exp(m_c) = sum_c n_invalid_c
            # So the total pollution in `_lg` is just the per-request TOTAL
            # count of invalid slots -- a constant. No Exp, no multiply, no tap
            # on any Broadcast, and no dependence on m at all.
            _lg_denom = _lg
            if _lmask_on() and n_invalid_metadata is not None:
                _n_inv_ph = RepeatStatic(
                    step_graph, n_invalid_metadata,
                    repeat_factor=model_config.num_kv_heads, group_id=gid_finals,
                )
                _lg_denom = BinaryMap(
                    graph=step_graph, in1=_lg, in2=_n_inv_ph,
                    fn=map_fn.Sub(), write_back_mu=False,
                    compute_bw=compute_bw["tile_wise_rowsum"],
                    group_id=gid_finals, st_from_input=0,
                )
            return BinaryMap(
                graph=step_graph, in1=_og, in2=_lg_denom, fn=map_fn.Div(),
                write_back_mu=True, compute_bw=compute_bw["softmax_div"],
                group_id=gid_merge, st_from_input=_merge_st_from(),
            )

        print("[L3-DBG] before stage<=0 check", flush=True)
        if _stage <= 0:
            ConsumerContext(graph=step_graph, input=m_final)
            return _simple_tail()

        print("[L3-DBG] building m_final_bc", flush=True)
        m_final_bc = Broadcast(
            graph=step_graph, input=m_final, num_consumers=2, group_id=gid_finals
        )
        # ELASTICY_FLASH_DECODE_MGLOB_FN=add swaps m_glob's reduction from Max to
        # Add. NUMERICALLY WRONG -- a bisect only.
        #
        # Why: PMU accumulate is ADD-ONLY by design; `BufferizeConfig` has no
        # accumulate-function field at all (and `nodes.rs:1167`'s comment claiming
        # it maps to `BufferizeConfig.accum_fn` is wrong -- no such BSV field, and
        # codegen never emits it). The layer emits exactly ONE
        # `AccumulateConfig{opc: MAX_BF16}`, on a CU slot, which DOES carry an
        # opcode. If placement or packing ever puts this reduction on a PMU
        # accumulator instead, it silently computes ADD, and a Max-shaped
        # reduction lowered onto Add-only hardware is a plausible source of the
        # reconvergence failure that SIMPLE_MERGE showed is the real defect.
        _mglob_fn = (accum_fn.Add()
                     if os.environ.get("ELASTICY_FLASH_DECODE_MGLOB_FN") == "add"
                     else accum_fn.Max())
        m_glob = Accum(
            graph=step_graph,
            input=(m_final_bc, 0),
            output_stream_dtype=row_tile_dtype,
            fn=_mglob_fn,
            init_fn=init_fn.Empty(shape=(rows, 1), dtype=Float32()),
            accum_rank=_merge_accum_rank(),
            write_back_mu=False,
            compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=gid_finals,
        )
        print("[L3-DBG] before stage==1 check", flush=True)
        if _stage == 1:
            ConsumerContext(graph=step_graph, input=m_glob)
            ConsumerContext(graph=step_graph, input=(m_final_bc, 1))
            return _simple_tail()

        # ROUTE 3 at C>1 reuses `m_glob` -- the merge already computes it, so
        # unlike C=1 this needs NO extra tap on `m_next_bc` (whose group is at
        # the fabric's 4-port limit; a third tap there panics port_assignment).
        # One Broadcast in the merge colour is all it costs.
        _mg_for_rep = m_glob
        _mg_for_l3 = None
        print(f"[L3-DBG] merge path reached: lmask={_lmask_on()} C={chunk_factor}", flush=True)
        if _lmask_on():
            _mg_bc = Broadcast(
                graph=step_graph, input=m_glob, num_consumers=2,
                group_id=gid_finals,
            )
            _mg_for_rep, _mg_for_l3 = (_mg_bc, 0), (_mg_bc, 1)

        # Repeat m_glob C times to zip against the [.., C] finals streams.
        m_glob_rep = RepeatStatic(
            step_graph, _mg_for_rep, repeat_factor=chunk_factor, group_id=gid_finals
        )
        # st_from_input on every merge zip mirrors the verified
        # flash_decoding_numeric_test choices: the finals streams
        # (TakeLast-derived) carry the true per-chunk stop-token structure,
        # while the Accum-then-Repeat global re-derives its own -- the two
        # legitimately differ, and BSV's strict st1==st2 check would $fatal
        # (seen live: SUB_BF16 with st=3 vs st=2 at C=2).
        # ELASTICY_FLASH_DECODE_SUB_WB=1 sets write_back_mu on the Sub. That
        # makes its consumer a bufferize, so the Sub's packed group acquires a
        # PMU node and lands on a PMU_3META_COMPUTE tile's ElementWise slot
        # instead of a fresh COMPUTE_DIRECT (CU) tile. Folding the merge into
        # the attention color needs CU 17 against the fabric's 16, and this is
        # the one tile of relief -- the Sub is already chained
        # Accum -> Flatten -> Flatten -> RepeatStatic -> Sub, exactly the
        # PMU_3META_COMPUTE shape, with that group's cu1 sitting EMPTY
        # (measured: PMU sid=37 cu1 empty while CU sid=27 held only this Sub).
        if _stage == 2:
            ConsumerContext(graph=step_graph, input=m_glob_rep)
            ConsumerContext(graph=step_graph, input=(m_final_bc, 1))
            return _simple_tail()

        w_sub = BinaryMap(
            graph=step_graph,
            in1=(m_final_bc, 1),
            in2=m_glob_rep,
            fn=map_fn.Sub(),
            write_back_mu=(os.environ.get("ELASTICY_FLASH_DECODE_SUB_WB") == "1"),
            compute_bw=compute_bw["intra_tile_rowsum"],
            group_id=gid_finals,
            st_from_input=_merge_st_from(),
        )
        if _stage == 3:
            ConsumerContext(graph=step_graph, input=w_sub)
            return _simple_tail()

        w = UnaryMap(
            graph=step_graph,
            input=w_sub,
            fn=map_fn.Exp(),
            write_back_mu=False,
            compute_bw=compute_bw["exp"],
            group_id=gid_finals,
        )
        if _stage == 4:
            ConsumerContext(graph=step_graph, input=w)
            return _simple_tail()

        w_bc = Broadcast(
            graph=step_graph, input=w, num_consumers=2, group_id=gid_finals
        )
        # See _buffer_finals_fastpath: l_final/o_final are the unrecognised
        # reconvergent fast paths of this diamond.
        _l_fast, _o_fast = l_final, o_final
        if os.environ.get("ELASTICY_FLASH_DECODE_BUFFER_FINALS") == "1":
            _rank = int(os.environ.get("ELASTICY_FLASH_DECODE_FINALS_BUF_RANK", "1"))
            _l_fast = _buffer_finals_fastpath(step_graph, l_final, gid_finals, _rank)
            _o_fast = _buffer_finals_fastpath(step_graph, o_final, gid_finals, _rank)
        lw = BinaryMap(
            graph=step_graph,
            in1=_l_fast,
            in2=(w_bc, 0),
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=compute_bw["tile_wise_rowsum"],
            group_id=gid_finals,
            st_from_input=_merge_st_from(),
        )
        l_glob = Accum(
            graph=step_graph,
            input=lw,
            output_stream_dtype=row_tile_dtype,
            fn=accum_fn.Add(),
            init_fn=init_fn.Zero(shape=(rows, 1), dtype=Float32()),
            accum_rank=_merge_accum_rank(),
            write_back_mu=False,
            compute_bw=compute_bw["tile_wise_rowsum"],
            group_id=gid_finals,
        )
        # Under the shift-free merge every pad slot's weight is rescaled to
        # m_glob, so the TOTAL pollution across all C chunks is exactly
        # n_invalid * exp(-m_glob) -- one per-request value, the same metadata
        # C=1 uses. Everything here is rank-2 (the Accums already reduced the
        # chunk axis), so no Flatten/Promote dance is needed.
        l_glob_denom = l_glob
        print(f"[L3-DBG] correction gate: lmask={_lmask_on()} n_invalid={n_invalid_metadata is not None}", flush=True)
        if _lmask_on() and n_invalid_metadata is not None:
            _neg_mg = UnaryMap(
                graph=step_graph, input=_mg_for_l3,
                fn=map_fn.MulImmediate(-1.0), write_back_mu=False,
                compute_bw=compute_bw["exp"], group_id=gid_finals,
            )
            _exp_neg_mg = UnaryMap(
                graph=step_graph, input=_neg_mg, fn=map_fn.Exp(),
                write_back_mu=False, compute_bw=compute_bw["exp"],
                group_id=gid_finals,
            )
            _n_inv_ph = RepeatStatic(
                step_graph, n_invalid_metadata,
                repeat_factor=model_config.num_kv_heads, group_id=gid_finals,
            )
            _pad_glob = BinaryMap(
                graph=step_graph, in1=_exp_neg_mg, in2=_n_inv_ph,
                fn=map_fn.Mul(), write_back_mu=False,
                compute_bw=compute_bw["exp"], group_id=gid_finals,
                st_from_input=0,
            )
            l_glob_denom = BinaryMap(
                graph=step_graph, in1=l_glob, in2=_pad_glob,
                fn=map_fn.Sub(), write_back_mu=False,
                compute_bw=compute_bw["exp"], group_id=gid_finals,
                st_from_input=0,
            )

        # [rows, head_dim] x [rows, 1]: same implicit column broadcast the
        # unchunked path's final O/l division already relies on.
        ow = BinaryMap(
            graph=step_graph,
            in1=_o_fast,
            in2=(w_bc, 1),
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=compute_bw["multv"],
            group_id=gid_finals,
            st_from_input=_merge_st_from(),
        )
        o_glob = Accum(
            graph=step_graph,
            input=ow,
            output_stream_dtype=out_tile_dtype,
            fn=accum_fn.Add(),
            init_fn=init_fn.Zero(shape=(rows, head_dim), dtype=Float32()),
            accum_rank=_merge_accum_rank(),
            write_back_mu=False,
            compute_bw=compute_bw["multv"],
            group_id=gid_finals,
        )
        # The Div stays in the LATE group: its inputs are the two Accum
        # outputs (PMU-held), so this is a ForwardBuffered crossing, and
        # holding it back is what keeps the attention color at CU 16.
        return BinaryMap(
            graph=step_graph,
            in1=o_glob,
            in2=l_glob_denom,
            fn=map_fn.Div(),
            write_back_mu=True,
            compute_bw=compute_bw["softmax_div"],
            group_id=gid_merge,
            st_from_input=_merge_st_from(),
        )

    # ---- ROUTE 3: analytic ragged-padding correction on `l` -------------
    # l_polluted = l_true + n_invalid * exp(-m_final)
    #
    # Pad rows are exactly zero in k_cache AND v_cache, so each pad position
    # contributes weight*v = weight*0 = 0 to O (already correct) and exp(0-m)
    # to l (wrong by a computable amount). `n_invalid` is known per request on
    # the host. Everything here is EPILOGUE -- downstream of TakeLast, with no
    # edge back into the scans -- which is the whole point: the per-step
    # predicate route creates a reconvergent join at the exp_term multiply and
    # wedges the fabric; this cannot, because nothing feeds back.
    l_denominator = l_final
    if _lmask_on() and chunk_factor == 1:
        # exp(-m_final): the running max the pad weights were measured against.
        # At C=1 the MERGE colour is entirely unused (the flash-decoding merge
        # only exists at C>1), so the whole chain lands there for free.
        # Keeping EVERY node of the chain on one colour matters: the fabric
        # allows 4 ports per group, and a chain split across colours pays a
        # crossing at each hop -- which is what tripped
        # "in-degree/out-degree 5 exceeds usable_ports=4".
        # EVERYTHING stays on the attention colour, including the metadata
        # source. Port budget is per GROUP (4), and it is boundary CROSSINGS
        # that are scarce, not nodes: `m_next_bc` already spends 3 of its
        # group's 4 out-ports, so routing any part of this chain off-colour
        # adds a 5th crossing and port_assignment panics. Keeping the whole
        # chain in-colour adds ZERO crossings.
        _g_l3 = group_id_attn
        _m_final = TakeLast(
            step_graph, _m_relay, keep_last=1, group_id=_g_l3
        )
        # Do the arithmetic at [DynB, num_kv_heads] and promote the RESULT.
        # Dtype arms in step-perf constrain the order: Promote is F32-only
        # (proto_driver ~2364), so the U64 metadata can never be promoted, but
        # the (F32, U64, F32) BinaryMap arm lets the multiply consume it
        # directly at the lower rank.
        # The attention colour is already at the fabric's in-degree limit
        # (NUM_PORTS=4); adding this chain there panics port_assignment with
        # "group N in-degree 5 exceeds usable_ports=4". The mask metadata
        # colour is the right home: this IS metadata arithmetic, and it is
        # epilogue-rate, so the extra crossing is cheap.
        _m_flat = Flatten(
            graph=step_graph, input=_m_final, min_rank=0, max_rank=1,
            group_id=_g_l3,
        )
        _neg_m = UnaryMap(
            graph=step_graph, input=_m_flat, fn=map_fn.MulImmediate(-1.0),
            write_back_mu=False, compute_bw=compute_bw["exp"],
            group_id=_g_l3,
        )
        _exp_neg_m = UnaryMap(
            graph=step_graph, input=_neg_m, fn=map_fn.Exp(),
            write_back_mu=False, compute_bw=compute_bw["exp"],
            group_id=_g_l3,
        )
        # n_invalid is [DynB]; lift to [DynB, num_kv_heads] exactly as
        # ctr_per_head lifts the trip count.
        _n_invalid_per_head = RepeatStatic(
            step_graph, n_invalid_metadata,
            repeat_factor=model_config.num_kv_heads,
            group_id=_g_l3,
        )
        _pad_mass = BinaryMap(
            graph=step_graph, in1=_exp_neg_m, in2=_n_invalid_per_head,
            fn=map_fn.Mul(), write_back_mu=False,
            compute_bw=compute_bw["exp"], group_id=_g_l3,
            st_from_input=0,
        )
        # back up to l_final's [DynB, num_kv_heads, 1]
        _pad_lifted = Promote(
            graph=step_graph, input=_pad_mass, promote_rank=0,
            group_id=_g_l3,
        )
        l_denominator = BinaryMap(
            graph=step_graph, in1=l_final, in2=_pad_lifted,
            fn=map_fn.Sub(), write_back_mu=False,
            compute_bw=compute_bw["exp"], group_id=_g_l3,
            st_from_input=0,
        )

    # ---- normalize the final accumulator by the final denominator ----
    normalized = BinaryMap(
        graph=step_graph,
        in1=o_final,
        in2=l_denominator,
        fn=map_fn.Div(),
        write_back_mu=True,
        compute_bw=compute_bw["softmax_div"],
        group_id=group_id_attn,
        # `o_final` (input 0) is canonical. Only needed once the route-3
        # correction is in the denominator path: `l_denominator` then arrives
        # via TakeLast -> Flatten -> Exp -> Mul -> Promote -> Sub, whose stop
        # numbering diverges from `o_final`'s (measured st=4 vs st=3), and this
        # zip would otherwise take the unguarded arm and $fatal on the fabric.
        # Left unset when l_denominator IS l_final, so the validated baseline
        # config stays byte-identical.
        **({"st_from_input": 0} if l_denominator is not l_final else {}),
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
    chunk_factor: int = 1,
    chunk_ctr_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    group_id_merge: Union[int, None] = None,
    # GH#3 [T5]: placement color for the ragged-mask metadata arithmetic.
    # 0 falls back to the attention color, which it overflows by one PMU --
    # see RAGGED_MASK_META in dynamic_combined_elasticy.py.
    group_id_mask: int = 0,
    # GH#3 [T5]: per-request count of valid KV positions (num_tokens + 1).
    valid_tokens_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    mask_steps_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
    n_invalid_metadata: Union[StepOps, Tuple[StepOps, int], None] = None,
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
    # GH#3 [T5]: feed-forward per-KV-step POSITION TILES for the pre-scan
    # ragged mask, built as an exact structural twin of the K-cache read:
    # `CacheReadAddrGen -> RandomOffChipLoad`. contract_kv_cache fuses that
    # pair into a KvCacheRead IO node -- the same fully-supported lowering the
    # K/V reads use -- so no new node type reaches the downtiler or codegen.
    # (A STANDALONE CacheReadAddrGen has no nodetype/codegen arm and panics.)
    #
    # The read address is `idx*row_offset + n` for step n = 0..DynN-1, so a
    # table whose row `a` holds the [1, tileN] float row
    #     (a mod row_offset)*tileN + [1..tileN]
    # returns, at every step, the GLOBAL column positions of that KV tile --
    # trace-independent, since the mod erases the per-request base. Walk
    # order matches `qkt` by construction (same generator as the K reads).
    # mock_bf16=False is load-bearing: positions reach thousands, and bf16's
    # 8-bit mantissa would round them, corrupting the Leq at the boundary.
    # PROBE (ELASTICY_DECOY_POS_READ=1): build the position-table read -- the
    # THIRD KvCacheRead -- with the mask entirely OFF, and sink it into a
    # Printer. The IO-dimension analogue of ELASTICY_QKT_DELAY.
    #
    # Everything else about the ragged mask is now eliminated as a cause:
    # path length (QD3: +3 inert nodes in qkt->scan_m completes at 22,120),
    # Broadcast fan-out and reconvergence (the PASSING control has both),
    # the phase partition and color_13 (K8T0A fixed both, wedged anyway),
    # the apply zip's token config (input_idx=[1,0] verified correct, and the
    # st distributions on its two ports match 30/20/9/1 vs 30/20/8/1), and
    # chain throughput (the chain runs 3-5x ahead of the ring).
    #
    # What is left is that `contract_kv_cache` fuses this pair into a third
    # KvCacheRead: the mask-off control has 2 (K and V), every ragged arm has
    # 3. If THIS alone wedges the layer, the mask is a bystander and the fix
    # belongs in the cache/IO path, not in the graph.
    _decoy_pos = os.environ.get("ELASTICY_DECOY_POS_READ") == "1"
    # ELASTICY_MASK_PRESCAN_CTR=1 derives the per-step index from
    # Tag_FlatMapCounter inside the tail, so the position table must not be
    # BUILT at all -- not merely left unconsumed. A dangling
    # CacheReadAddrGen -> RandomOffChipLoad still gets contracted into a
    # KvCacheRead and still placed, so it would keep costing an IO tile and a
    # read stream while computing nothing.
    _ctr_index = os.environ.get("ELASTICY_MASK_PRESCAN_CTR", "0") == "1"
    step_index_ff = None
    if (
        online_softmax
        and not _ctr_index
        and (_decoy_pos or (
            os.environ.get("ELASTICY_RAGGED_MASK") == "1"
            and os.environ.get("ELASTICY_MASK_PRESCAN", "1") == "1"
        ))
    ):
        _pos_addr = CacheReadAddrGen(
            graph=step_graph,
            idx=idx_repeated,
            seq_len=seq_len_repeated,
            row_offset=cache_row_offset_tiled,
            group_id=group_id_kcache,
        )
        _n_addr_tiles = k_cache_underlying.numel() // (
            tile_N * model_config.head_dim
        )
        _step_base = (
            (torch.arange(_n_addr_tiles) % cache_row_offset_tiled)
            .to(torch.float32)
            .reshape(-1, 1)
            * tile_N
        )
        if os.environ.get("ELASTICY_MASK_PRESCAN_COL", "1") == "1":
            # PRESCAN v2 (COL): one [1,1] SCALAR per step -- the step's base
            # column n*tileN. The tail derives valid_cols = total_valid - base
            # and lets MaskCol (whose downtiler fan-out adapter regenerates
            # sub-tile cardinality in-context) expand it to the tile.
            # U64, not F32: the sidecar count it is subtracted from is U64 and
            # the parser rejects mixed-dtype Sub; MaskCol's count is UInt too.
            _pos_table = _step_base.to(torch.uint64)
            _pos_tile_col = 1
        else:
            # PRESCAN v1 (Leq): [1, tileN] global positions per step. KNOWN
            # BAD on hardware -- the tiled operand's group structure never
            # matches the downtiled cascade (see the tail's COL comment).
            _pos_table = _step_base + torch.arange(
                1, tile_N + 1, dtype=torch.float32
            ).reshape(1, -1)
            _pos_tile_col = tile_N
        step_index_ff = RandomOffChipLoad(
            graph=step_graph,
            underlying=_pos_table,
            raddr=_pos_addr,
            tile_row=1,
            tile_col=_pos_tile_col,
            base_addr_byte=0,
            par_dispatch=par_dispatch,
            mock_bf16=False,
            group_id=group_id_kcache,
        )

    if _decoy_pos and step_index_ff is not None:
        ConsumerContext(graph=step_graph, input=step_index_ff)
        step_index_ff = None   # keep it out of the mask tail entirely

    if online_softmax:
        return k_cache, _online_softmax_tail(
            step_graph=step_graph,
            model_config=model_config,
            qkt=qkt,
            formatted_v_cache=formatted_v_cache,
            seq_len_metadata=seq_len_metadata,
            compute_bw=compute_bw,
            group_id_attn=group_id_attn,
            chunk_factor=chunk_factor,
            chunk_ctr_metadata=chunk_ctr_metadata,
            group_id_merge=group_id_merge,
            offset_metadata=offset_metadata,
            group_id_mask=group_id_mask,
            valid_tokens_metadata=valid_tokens_metadata,
            mask_steps_metadata=mask_steps_metadata,
            n_invalid_metadata=n_invalid_metadata,
            step_index_ff=step_index_ff,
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
