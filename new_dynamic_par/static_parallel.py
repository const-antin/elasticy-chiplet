from typing import Dict
from networkx import MultiDiGraph

from end_to_end.attention.flashattn import build_flashattn_graph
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
    # channel_dict[partition_query.instance_id] = 1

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
    # channel_dict[partition_key.instance_id] = 1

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

    # channel_dict[partition_value.instance_id] = 1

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


def run_static_par(
    batch: int,
    cache_row_offset_tiled: int,
    tile_N: int,
    metadata_fifo_depth: int,
    cache_write_back_fifo_depth: int,
    model_config,
    k_cache: torch.Tensor,
    v_cache: torch.Tensor,
    seq_len: torch.Tensor,
    offset: torch.Tensor,
    compute_bw: Dict[str, int],
    mock_bf16: bool,
    simulate_rust: Optional[str],
    check_gold: bool,
    save_graph: bool,
    logging: Optional[str] = None,
):
    channel_dict = {}

    # ----------- Create input ------------------
    key = torch.randn(batch, model_config.head_dim)
    value = torch.randn(batch, model_config.head_dim)

    # Build graph
    step_graph = MultiDiGraph()

    # Input generation
    # output shape: [1, B, n_kv_head] (tile: [query_per_kvhead, D])
    query = LinearOffChipLoad(
        underlying=torch.randn(
            batch * model_config.query_per_kvhead,
            model_config.num_kv_heads * model_config.head_dim,
        ),
        stride=(model_config.num_kv_heads, 1),
        out_shape_tiled=(batch, model_config.num_kv_heads),
        tile_row=model_config.query_per_kvhead,
        tile_col=model_config.head_dim,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # output shape: [1, B, n_kv_head] (tile: [1, D])
    key = LinearOffChipLoad(
        underlying=torch.randn(
            batch,
            model_config.num_kv_heads * model_config.head_dim,
        ),
        stride=(model_config.num_kv_heads, 1),
        out_shape_tiled=(batch, model_config.num_kv_heads),
        tile_row=1,
        tile_col=model_config.head_dim,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # output shape: [1, B, n_kv_head] (tile: [1, D])
    value = LinearOffChipLoad(
        underlying=torch.randn(
            batch,
            model_config.num_kv_heads * model_config.head_dim,
        ),
        stride=(model_config.num_kv_heads, 1),
        out_shape_tiled=(batch, model_config.num_kv_heads),
        tile_row=1,
        tile_col=model_config.head_dim,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    output_list = build_static_par(
        step_graph=step_graph,
        model_config=model_config,
        query=query,
        key=key,
        value=value,
        k_cache=k_cache,
        v_cache=v_cache,
        idx=torch.arange(batch, dtype=torch.int64).to(torch.uint64),
        seq_len=seq_len.to(torch.uint64),
        offset=offset.to(torch.uint64),
        par_factor=4,
        metadata_fifo_depth=metadata_fifo_depth,
        cache_write_back_fifo_depth=cache_write_back_fifo_depth,
        cache_row_offset_tiled=cache_row_offset_tiled,
        tile_N=tile_N,
        compute_bw=compute_bw,
        mock_bf16=mock_bf16,
        par_dispatch=1,
        channel_dict=channel_dict,
    )

    # Consumer Context

    for out_i in output_list:
        _ = ConsumerContext(graph=step_graph, input=out_i)
    # collect_outputs = StaticReassemble(
    #     graph=step_graph,
    #     inputs=output_list,
    #     merge_rank=get_stream(output_list[0]).rank,
    #     switch_cycles=[1] * 4,
    # )
    # _ = ConsumerContext(step_graph, collect_outputs)

    step_graph = infer_broadcast(step_graph)

    # Run simulation
    cycles = 0
    duration_ms = 0
    duration_s = 0

    if simulate_rust in ["full", "timing"]:
        hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
        sim_config = SimConfig(
            channel_depth=1,
            functional_sim=simulate_rust == "full",
            mock_bf16=mock_bf16,
            config_dict=channel_dict,
        )
        if logging is None:
            cycles, duration_ms, duration_s = simulate(
                step_graph,
                False,  # logging
                hbm_config,
                sim_config,
                "/home/ginasohn/step_tl/graph.pb",
            )
        else:
            assert isinstance(logging, str), "Logging must be a string path"
            cycles, duration_ms, duration_s = simulate(
                step_graph,
                True,  # logging
                hbm_config,
                sim_config,
                "/home/ginasohn/step_tl/graph.pb",
                logging,
            )
    elif simulate_rust == "serialize":
        serialize(step_graph, "/home/ginasohn/step_tl/graph.pb", False)

    return cycles
