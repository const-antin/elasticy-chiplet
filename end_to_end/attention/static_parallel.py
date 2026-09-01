from typing import Dict, Optional
from networkx import MultiDiGraph

import os

from end_to_end.attention.flashattn import (
    build_flashattn_graph,
    build_flashattn_graph_unpar,
)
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
    channel_dict[partition_query.instance_id] = 1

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
    channel_dict[partition_key.instance_id] = 1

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

    channel_dict[partition_value.instance_id] = 1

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
        Broadcast(graph=step_graph, input=(partition_idx, i), num_consumers=3)
        for i in range(par_factor)
    ]
    # GH#3 [T5]: these broadcasts are sized EXACTLY to their consumers, and a
    # consumer that takes an unallocated tap ends up with no producer -- which
    # surfaces ~300 lines later as `port missing` in codegen, not as a wiring
    # error here. The ragged-padding mask adds one consumer to each
    # (`total_valid = (seq_len-1)*tile_N + (offset+1)`), so both grow by one
    # when it is enabled, and are left untouched otherwise.
    _ragged_mask = os.environ.get("ELASTICY_RAGGED_MASK") == "1"
    broadcast_seq_len_list = [
        Broadcast(graph=step_graph, input=(partition_seq_len, i), num_consumers=3)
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


def build_static(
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
    metadata_fifo_depth: int,
    cache_write_back_fifo_depth: int,
    cache_row_offset_tiled: int,  # N
    tile_N: int,
    compute_bw: Dict[str, int],
    mock_bf16: bool = False,
    par_dispatch: int = 1,
    channel_dict: Dict[int, int] = {},
    group_id_load: int = 0,
    group_id_kcache: int = 0,
    group_id_vcache: int = 0,
    group_id_attn: int = 0,
    online_softmax: bool = False,
    chunk_factor: int = 1,
    chunk_ctr: Optional[torch.Tensor] = None,
    group_id_merge: Optional[int] = None,
    # GH#3 [T5]: placement color for the ragged-mask metadata arithmetic.
    group_id_mask: int = 0,
    # GH#3 [T5]: per-request count of VALID KV positions (num_tokens + 1, the
    # graph's own convention). Only supplied when the ragged mask is on.
    valid_tokens: Optional[torch.Tensor] = None,
    # Route 3 (ELASTICY_LMASK): per-request count of padded-but-INVALID KV
    # slots. Used only in the epilogue, to subtract n_invalid*exp(-m) from l.
    n_invalid: Optional[torch.Tensor] = None,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """`online_softmax` forwards to `build_flashattn_graph_unpar`: False keeps
    the single-shot softmax, True swaps in the FlashAttention online-softmax
    cascade. See that function's docstring for the tradeoff.

    Flash-decoding (`chunk_factor=C > 1`, requires `online_softmax=True`):
    `chunk_ctr` is the per-request PER-CHUNK KV-tile count tensor
    (`seq_len / C`; the caller pads `seq_len` to a multiple of C first so
    the division is exact). It rides the same MetadataGen/Flatten path as
    `seq_len` and becomes the scans' trip count inside the online-softmax
    tail; `seq_len` itself keeps driving the (padded) KV cache walks."""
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
        group_id=group_id_load,
    )

    # output shape: [1, B] (tile: [1,1])
    load_seq_len = MetadataGen(
        tensor=seq_len,
        group_id=group_id_load,
    )

    # output shape: [1, B] (tile: [1,1])
    load_offset = MetadataGen(
        tensor=offset,
        group_id=group_id_load,
    )

    # ------------ Stage 2: Generate control data for parallelization ------------
    # Don't need it for static parallelization

    # ------------ Stage 3: Partition data to parallelize ------------
    # input stream shape:   [1, B, n_kv_head] (tile: [query_per_kvhead, D])
    #                  =>   [B, n_kv_head] (tile: [query_per_kvhead, D])
    partition_query = Flatten(step_graph, load_q, 1, 2, group_id=group_id_load)

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    #                  =>   [B, n_kv_head] (tile: [1, D])
    partition_key = Flatten(step_graph, load_k, 1, 2, group_id=group_id_load)

    # input stream shape:   [1, B, n_kv_head] (tile: [1, D])
    #       (after flatten) [B, n_kv_head]    (tile: [1, D])
    partition_value = Flatten(step_graph, load_v, 1, 2, group_id=group_id_load)

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    partition_idx = Flatten(
        graph=step_graph, input=load_idx, min_rank=0, max_rank=1, group_id=group_id_load
    )

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    partition_seq_len = Flatten(
        graph=step_graph,
        input=load_seq_len,
        min_rank=0,
        max_rank=1,
        group_id=group_id_load,
    )

    # input stream shape:   [1, B] (tile: [1, 1])
    #       (after flatten) [B]    (tile: [1, 1])
    partition_offset = Flatten(
        graph=step_graph,
        input=load_offset,
        min_rank=0,
        max_rank=1,
        group_id=group_id_load,
    )

    # GH#3 [T5]: the mask's valid-token count rides the same MetadataGen/
    # Flatten path as seq_len and chunk_ctr.
    #
    # Carried DIRECTLY rather than derived in-graph from `seq_len`/`offset`.
    # Two reasons, the first decisive: at C>1 `seq_len` is the C-PADDED tile
    # count (the harness pads it in place), so `(seq_len-1)*tile_N + offset+1`
    # overshoots, MaskCol clamps to all-ones and the mask silently does
    # NOTHING. Second, carrying it removes five arithmetic nodes from the
    # attention colour, which is at the fabric's capacity.
    # GH#3 [T5]: an INDEPENDENT per-request padded tile count for the mask's
    # step counter, generated on the ATTENTION colour.
    #
    # Same reasoning as `n_invalid` above ("generating it directly on the
    # consuming colour keeps the crossing count unchanged"), but here the
    # motivation is stronger than port budget: the mask's FlatMapCounter must
    # NOT tap `seq_len_metadata`, because that stream also feeds the Scans'
    # trip count through an all-dequeue Broadcast. Sharing it couples the mask
    # chain to the scan ring -- measured: a partial mask chain terminated in a
    # sink drops the layer to ZERO invocations (worse than the full mask's 12),
    # because the stalled sink backpressures the shared metadata and starves
    # the Scans of trip counts.
    partition_mask_steps = None
    if valid_tokens is not None and seq_len is not None:
        load_mask_steps = MetadataGen(
            tensor=seq_len,
            group_id=group_id_attn,
        )
        partition_mask_steps = Flatten(
            graph=step_graph,
            input=load_mask_steps,
            min_rank=0,
            max_rank=1,
            group_id=group_id_attn,
        )

    partition_valid_tokens = None
    if valid_tokens is not None:
        load_valid_tokens = MetadataGen(
            tensor=valid_tokens,
            group_id=group_id_load,
        )
        partition_valid_tokens = Flatten(
            graph=step_graph,
            input=load_valid_tokens,
            min_rank=0,
            max_rank=1,
            group_id=group_id_load,
        )

    partition_n_invalid = None
    if n_invalid is not None:
        # NOT group_id_load: the route-3 correction consumes this on the merge
        # colour, and sourcing it from the load colour costs that group another
        # boundary crossing -- which pushed it past the fabric's 4 ports
        # ("group N out-degree 5 exceeds usable_ports=4"). Generating it
        # directly on the consuming colour keeps the crossing count unchanged.
        # Same colour the route-3 chain runs on, so this metadata
        # costs no boundary crossing (see flashattn.py `_g_l3`).
        _g_meta = group_id_attn
        load_n_invalid = MetadataGen(
            tensor=n_invalid,
            group_id=_g_meta,
        )
        partition_n_invalid = Flatten(
            graph=step_graph,
            input=load_n_invalid,
            min_rank=0,
            max_rank=1,
            group_id=_g_meta,
        )

    # Flash-decoding per-chunk trip counts ride the same
    # MetadataGen/Flatten path as seq_len.
    partition_chunk_ctr = None
    if chunk_factor > 1:
        assert online_softmax, "chunk_factor > 1 requires online_softmax=True"
        assert chunk_ctr is not None, (
            "chunk_factor > 1 requires the per-chunk trip-count tensor "
            "(seq_len / chunk_factor, exact after padding)"
        )
        load_chunk_ctr = MetadataGen(
            tensor=chunk_ctr,
            group_id=group_id_load,
        )
        partition_chunk_ctr = Flatten(
            graph=step_graph,
            input=load_chunk_ctr,
            min_rank=0,
            max_rank=1,
            group_id=group_id_load,
        )

    # It returns the output stream of RandomOffChipLoad reading the K cache and
    # the output stream for the attentio output
    # We ignore the k_cache output as we're doing static parallelization.
    # The k_cache is connected to a node, so this won't result into disconnected receiver
    _, output_stream = build_flashattn_graph_unpar(
        par_region_idx=0,
        step_graph=step_graph,
        model_config=model_config,
        query=partition_query,  # [B//par_factor, num_kv_heads] (tile: [query_per_kvhead,D])
        key=partition_key,  # [B//par_factor,num_kv_heads]    (tile: [1,D])
        value=partition_value,  # [B//par_factor,num_kv_heads]    (tile: [1,D])
        k_cache_underlying=k_cache,
        v_cache_underlying=v_cache,
        idx_metadata=partition_idx,
        seq_len_metadata=partition_seq_len,
        offset_metadata=partition_offset,
        cache_row_offset_tiled=cache_row_offset_tiled,
        tile_N=tile_N,
        cache_write_back_fifo_depth=cache_write_back_fifo_depth,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        compute_bw=compute_bw,
        channel_dict=channel_dict,
        group_id_load=group_id_load,
        group_id_kcache=group_id_kcache,
        group_id_vcache=group_id_vcache,
        group_id_attn=group_id_attn,
        online_softmax=online_softmax,
        chunk_factor=chunk_factor,
        chunk_ctr_metadata=partition_chunk_ctr,
        group_id_merge=group_id_merge,
        group_id_mask=group_id_mask,
        valid_tokens_metadata=partition_valid_tokens,
        mask_steps_metadata=partition_mask_steps,
        n_invalid_metadata=partition_n_invalid,
    )

    return output_stream
