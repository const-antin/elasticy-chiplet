from typing import Dict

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


@dataclass
class Mixtral8x7B:
    hidden_dim = 4096
    head_dim = 128
    num_heads = 32
    num_kv_heads = 8
    query_per_kvhead = 4  # Should be (num_heads / num_kv_heads)


@dataclass
class Qwen30B:
    hidden_dim = 2048
    head_dim = 64
    num_heads = 32
    num_kv_heads = 4
    query_per_kvhead = 8  # Should be (num_heads / num_kv_heads)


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

    return output_list
