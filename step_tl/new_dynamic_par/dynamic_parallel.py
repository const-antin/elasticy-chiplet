from typing import Dict, List, Tuple, Union

from end_to_end.attention.flashattn import build_flashattn_graph
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, init_fn, map_fn
from dataclasses import dataclass
import random
from utils.draw_graph import save_graph_format
from utils.gold_checking import reconstruct_numpy
import numpy as np
from end_to_end.model_configs import BaseModelConfig
from rewrite.broadcast import infer_broadcast

from sim import HBMConfig, SimConfig, serialize, simulate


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
) -> List[StepOps]:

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


def run_dynamic_par(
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

    # Loader

    # Build graph
    step_graph = MultiDiGraph()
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
    output_list, _ = build_dynamic_par(
        step_graph=step_graph,
        model_config=model_config,
        query=query,
        key=key,
        value=value,
        k_cache=k_cache,
        v_cache=v_cache,
        idx=torch.arange(batch, dtype=torch.int64).to(torch.uint64),
        seq_len=seq_len,
        offset=offset,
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

    # collect_outputs = EagerMerge(
    #     graph=step_graph,
    #     inputs=output_list,
    #     input_rank=get_stream(output_list[0]).rank,
    # )
    # _ = ConsumerContext(step_graph, (collect_outputs, 0))
    # _ = ConsumerContext(step_graph, (collect_outputs, 1))

    for out_i in output_list:
        _ = ConsumerContext(graph=step_graph, input=out_i)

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
