from typing import Dict
from networkx import MultiDiGraph

from dynamic_par.hwsim.flashattn_hwim_static import build_flashattn_graph
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from sim.hwsim_ser import HWSimConfig
from sim.hwsim_ser import serialize as hw_serialize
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
    query_per_kvhead = 4  #  Should be (num_heads / num_kv_heads)


@dataclass
class Qwen30B:
    hidden_dim = 2048
    head_dim = 64
    num_heads = 32
    num_kv_heads = 4
    query_per_kvhead = 8  # Should be (num_heads / num_kv_heads)


def build_static_coarse_par(
    step_graph: MultiDiGraph,
    model_config,
    query: List[
        torch.Tensor
    ],  # [16*query_per_kvhead, D] x par_factor(query_per_kvhead = 4 for Qwen, 8 for Mixtral)
    key: List[torch.Tensor],  # [16, D] x par_factor
    value: List[torch.Tensor],  # [16, D] x par_factor
    k_cache: torch.Tensor,  # [B * N, D]
    v_cache: torch.Tensor,  # [B * N, D]
    output_underlying: torch.Tensor,  # [B * query_per_kvhead, D]
    idx: List[torch.Tensor],  # [16] x par_factor
    seq_len: List[torch.Tensor],  # [16] x par_factor
    static_seq_len: List[torch.Tensor],  # [16] x par_factor
    offset: List[torch.Tensor],  # [16] x par_factor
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
    query_per_kvhead = model_config.query_per_kvhead
    head_dim = model_config.head_dim

    # ------------ Stage 1: Load the query, key, value, metadata ------------
    # output shape: [1, 16, 1] x par_factor (tile: [query_per_kvhead, D])
    # (after flatten): [16, 1] x par_factor
    load_q = [
        Flatten(
            graph=step_graph,
            input=LinearOffChipLoad(
                underlying=query[i],
                stride=(1, 1),
                out_shape_tiled=(idx[i].shape[0], 1),
                tile_row=query_per_kvhead,
                tile_col=head_dim,
                par_dispatch=par_dispatch,
                mock_bf16=mock_bf16,
            ),
            min_rank=1,
            max_rank=2,
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16, 1] x par_factor (tile: [D, 1])
    # (after flatten): [16, 1] x par_factor
    load_k = [
        Flatten(
            graph=step_graph,
            input=LinearOffChipLoad(
                underlying=key[i],
                stride=(1, 1),
                out_shape_tiled=(idx[i].shape[0], 1),
                tile_row=1,
                tile_col=head_dim,
                par_dispatch=par_dispatch,
                mock_bf16=mock_bf16,
                transposed=True,
            ),
            min_rank=1,
            max_rank=2,
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16, 1] x par_factor (tile: [D,1])
    # (after flatten): [16, 1] x par_factor
    load_v = [
        Flatten(
            graph=step_graph,
            input=LinearOffChipLoad(
                underlying=value[i],
                stride=(1, 1),
                out_shape_tiled=(idx[i].shape[0], 1),
                tile_row=1,
                tile_col=head_dim,
                par_dispatch=par_dispatch,
                mock_bf16=mock_bf16,
                transposed=True,
            ),
            min_rank=1,
            max_rank=2,
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16] x par_factor (tile: [1,1])
    # (after flatten): [16] x par_factor
    load_idx = [
        Flatten(
            graph=step_graph,
            input=MetadataGen(
                tensor=idx[i],
            ),
            min_rank=0,
            max_rank=1,
            # input=LinearOffChipLoad(
            #     underlying=idx[i].unsqueeze(0),
            #     stride=(16, 1),
            #     out_shape_tiled=(1, 16),
            #     tile_row=1,
            #     tile_col=1,
            #     par_dispatch=par_dispatch,
            #     mock_bf16=False,
            #     save_npy=True,
            # ),
            # min_rank=0,
            # max_rank=2,
            # # output shape: [1, 1, 16] x par_factor (tile: [1,1])
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16] x par_factor (tile: [1,1])
    # (after flatten): [16] x par_factor
    load_seq_len = [
        Flatten(
            graph=step_graph,
            input=MetadataGen(
                tensor=seq_len[i],
            ),
            min_rank=0,
            max_rank=1,
            # input=LinearOffChipLoad(
            #     underlying=seq_len[i].unsqueeze(0),
            #     stride=(16, 1),
            #     out_shape_tiled=(1, 16),
            #     tile_row=1,
            #     tile_col=1,
            #     par_dispatch=par_dispatch,
            #     mock_bf16=False,
            #     save_npy=True,
            # ),
            # min_rank=0,
            # max_rank=2,
            # # output shape: [1, 1, 16] x par_factor (tile: [1,1])
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16] x par_factor (tile: [1,1])
    # (after flatten): [16] x par_factor
    load_static_seq_len = [
        Flatten(
            graph=step_graph,
            input=MetadataGen(
                tensor=static_seq_len[i],
            ),
            min_rank=0,
            max_rank=1,
            # input=LinearOffChipLoad(
            #     underlying=seq_len[i].unsqueeze(0),
            #     stride=(16, 1),
            #     out_shape_tiled=(1, 16),
            #     tile_row=1,
            #     tile_col=1,
            #     par_dispatch=par_dispatch,
            #     mock_bf16=False,
            #     save_npy=True,
            # ),
            # min_rank=0,
            # max_rank=2,
            # # output shape: [1, 1, 16] x par_factor (tile: [1,1])
        )
        for i in range(par_factor)
    ]

    # output shape: [1, 16] x par_factor (tile: [1,1])
    # (after flatten): [16] x par_factor
    load_offset = [
        Flatten(
            graph=step_graph,
            input=MetadataGen(
                tensor=offset[i],
            ),
            min_rank=0,
            max_rank=1,
            # input=LinearOffChipLoad(
            #     underlying=offset[i].unsqueeze(0),
            #     stride=(16, 1),
            #     out_shape_tiled=(1, 16),
            #     tile_row=1,
            #     tile_col=1,
            #     par_dispatch=par_dispatch,
            #     mock_bf16=False,
            #     save_npy=True,
            # ),
            # min_rank=0,
            # max_rank=2,
            # # output shape: [1, 1, 16] x par_factor (tile: [1,1])
        )
        for i in range(par_factor)
    ]

    # ------------ Stage 2: Generate control data for parallelization ------------
    # Don't need it for static parallelization

    # ------------ Stage 3: Partition data to parallelize ------------
    broadcast_idx_list = [
        Broadcast(graph=step_graph, input=load_idx[i], num_consumers=5)
        for i in range(par_factor)
    ]
    broadcast_seq_len_list = [
        Broadcast(graph=step_graph, input=load_seq_len[i], num_consumers=4)
        for i in range(par_factor)
    ]
    broadcast_static_seq_len_list = [
        Broadcast(graph=step_graph, input=load_static_seq_len[i], num_consumers=4)
        for i in range(par_factor)
    ]
    broadcast_offset_list = [
        Broadcast(graph=step_graph, input=load_offset[i], num_consumers=2)
        for i in range(par_factor)
    ]
    for i in range(par_factor):
        channel_dict[broadcast_idx_list[i].instance_id] = metadata_fifo_depth
        channel_dict[broadcast_seq_len_list[i].instance_id] = metadata_fifo_depth
        channel_dict[broadcast_static_seq_len_list[i].instance_id] = metadata_fifo_depth
        channel_dict[broadcast_offset_list[i].instance_id] = metadata_fifo_depth

    output_list = []
    for i in range(par_factor):
        _, new_channel_dict, store_output = build_flashattn_graph(
            par_region_idx=i,
            step_graph=step_graph,
            model_config=model_config,
            query=load_q[i],
            key=load_k[i],
            value=load_v[i],
            k_cache_underlying=k_cache,
            v_cache_underlying=v_cache,
            output_underlying=output_underlying,
            idx_metadata=broadcast_idx_list[i],
            seq_len_metadata=broadcast_seq_len_list[i],
            static_seq_len_metadata=broadcast_static_seq_len_list[i],
            offset_metadata=broadcast_offset_list[i],
            cache_row_offset_tiled=cache_row_offset_tiled,
            cache_write_back_fifo_depth=cache_write_back_fifo_depth,
            tile_N=tile_N,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
            compute_bw=compute_bw,
            channel_dict=channel_dict,
        )
        output_list.append(store_output)
        channel_dict = new_channel_dict

    return output_list


def run_static_coarse_par(
    batch: int,
    cache_row_offset_tiled: int,
    tile_N: int,
    metadata_fifo_depth: int,
    cache_write_back_fifo_depth: int,
    model_config,
    k_cache: torch.Tensor,
    v_cache: torch.Tensor,
    output_underlying: torch.Tensor,
    seq_len: torch.Tensor,
    static_seq_len: torch.Tensor,
    offset: torch.Tensor,
    compute_bw: Dict[str, int],
    num_token_list: List[int],
    maxN: int,
    mock_bf16: bool,
    simulate_rust: Optional[str],
    check_gold: bool,
    save_graph: bool,
    logging: Optional[str] = None,
) -> Tuple[int, int, int]:
    channel_dict = {}

    per_region_batch = 16
    par_factor = batch // per_region_batch

    # ----------- Create input ------------------
    query = [
        torch.randn(
            per_region_batch * model_config.query_per_kvhead, model_config.head_dim
        )
        for i in range(par_factor)
    ]
    key = [
        torch.randn(per_region_batch, model_config.head_dim) for i in range(par_factor)
    ]
    value = [
        torch.randn(per_region_batch, model_config.head_dim) for i in range(par_factor)
    ]

    # Build graph
    step_graph = MultiDiGraph()
    output_list = build_static_coarse_par(
        step_graph=step_graph,
        model_config=model_config,
        query=query,
        key=key,
        value=value,
        k_cache=k_cache,
        v_cache=v_cache,
        output_underlying=output_underlying,
        idx=[
            torch.arange(
                i * per_region_batch, (i + 1) * per_region_batch, dtype=torch.int64
            ).to(torch.uint64)
            for i in range(par_factor)
        ],
        seq_len=[
            seq_len[i * per_region_batch : (i + 1) * per_region_batch]
            for i in range(par_factor)
        ],  # [per_region_batch] x par_factor
        static_seq_len=[
            static_seq_len[i * per_region_batch : (i + 1) * per_region_batch]
            for i in range(par_factor)
        ],  # [per_region_batch] x par_factor
        offset=[
            offset[i * per_region_batch : (i + 1) * per_region_batch]
            for i in range(par_factor)
        ],  # [per_region_batch] x par_factor
        par_factor=par_factor,
        metadata_fifo_depth=metadata_fifo_depth,
        cache_write_back_fifo_depth=cache_write_back_fifo_depth,
        cache_row_offset_tiled=cache_row_offset_tiled,
        tile_N=tile_N,
        compute_bw=compute_bw,
        mock_bf16=mock_bf16,
        par_dispatch=1,
        channel_dict=channel_dict,
    )

    step_graph = infer_broadcast(step_graph)

    if save_graph:
        OUTPUT_FILENAME = "dynamic_par/hwsim/static_coarse/static_coarse_par_decomp"
        save_graph_format(step_graph, OUTPUT_FILENAME, ["svg"])

    # Run simulation
    cycles = 0
    duration_ms = 0
    duration_s = 0

    if simulate_rust in ["full", "timing"]:
        hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
        sim_config = SimConfig(
            channel_depth=64,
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
    elif simulate_rust == "hw_serialize":
        hw_serialize(
            step_graph,
            "/home/ginasohn/step_tl/graph.pb",
            False,
            HWSimConfig(
                hw_tile_size=16,
                hex_file_dim_max=8,
                select_gen_hex_len=128 // 4,
                metadata_gen_hex_len=32 // 4,
            ),
        )

    # Gold check
    if check_gold:
        # query: [per_region_batch * query_per_kvhead, head_dim] x par_factor
        # k_cache: [batch * maxN, head_dim]
        # v_cache: [batch * maxN, head_dim]
        # key: [per_region_batch, head_dim] x par_factor
        # value: [per_region_batch, head_dim] x par_factor

        # Write the key and value to the right position based on num_token_list
        for i in range(par_factor):
            for b in range(per_region_batch):
                k_cache[
                    (i * per_region_batch + b) * maxN
                    + num_token_list[i * per_region_batch + b]
                ] = key[i][b]
                v_cache[
                    (i * per_region_batch + b) * maxN
                    + num_token_list[i * per_region_batch + b]
                ] = value[i][b]

        # query * k_cache^T (k_cache is broadcasted as it's a GQA)
        # query: [per_region_batch * query_per_kvhead, head_dim] x par_factor
        # => [per_region_batch, query_per_kvhead, head_dim] x par_factor
        # => [per_region_batch, query_per_kvhead, 1, head_dim] x par_factor
        # => [batch, query_per_kvhead, 1, head_dim]
        reshaped_query_list = [
            query[i]
            .reshape(
                per_region_batch, model_config.query_per_kvhead, model_config.head_dim
            )
            .unsqueeze(2)
            for i in range(par_factor)
        ]
        full_query = torch.cat(reshaped_query_list, dim=0)

        # k_cache: [batch * maxN, head_dim]
        # => [batch, maxN, head_dim]
        # => [batch, 1, maxN, head_dim]
        # => [batch, 1, head_dim, maxN]
        full_k_cache = (
            k_cache.reshape(batch, maxN, model_config.head_dim)
            .unsqueeze(1)
            .transpose(-2, -1)
        )

        # [batch, query_per_kvhead, 1, head_dim] x [batch, 1, head_dim, maxN]
        # => [batch, query_per_kvhead, 1, maxN]
        qkt = full_query @ full_k_cache

        # [batch, query_per_kvhead, 1, maxN] => [batch, query_per_kvhead, 1, maxN]
        qkt_exp = torch.exp(qkt)

        # [batch, query_per_kvhead, 1, maxN] => [batch, query_per_kvhead, 1, 1]
        row_wise_sum = torch.sum(qkt_exp, dim=-1).unsqueeze(-1)

        # # Softmax the result
        # p = torch.softmax(qkt, dim=-1)

        # Multiply with V
        # v_cahce: [batch * maxN, head_dim]
        # => [batch, maxN, head_dim]
        # => [batch, 1, maxN, head_dim]
        full_v_cache = v_cache.reshape(batch, maxN, model_config.head_dim).unsqueeze(1)

        # [batch, query_per_kvhead, 1, maxN] x [batch, 1, maxN, head_dim]
        # => [batch, query_per_kvhead, 1, head_dim]
        mul_v = qkt_exp @ full_v_cache

        # [batch, query_per_kvhead, 1, head_dim] / [batch, query_per_kvhead, 1, 1]
        # => [batch, query_per_kvhead, 1, head_dim]
        output = mul_v / row_wise_sum

        # # [batch, query_per_kvhead, 1, maxN] x [batch, 1, maxN, head_dim]
        # # => [batch, query_per_kvhead, 1, head_dim]
        # output = p @ full_v_cache

        gold = (
            output.view(batch * model_config.query_per_kvhead, model_config.head_dim)
            .detach()
            .contiguous()
        )

        simulated_output = torch.zeros(
            (batch * model_config.query_per_kvhead, model_config.head_dim),
            dtype=torch.float32,
        )
        for output in output_list:
            # [batch * query_per_kvhead, head_dim]
            simulated_output += torch.from_numpy(
                reconstruct_numpy(output.store_file_name)
            )

        np.save(
            "dynamic_par/hwsim/static_coarse/simulated_output.npy",
            simulated_output.numpy(),
        )
        np.save("dynamic_par/hwsim/static_coarse/gold.npy", gold.numpy())
        print(simulated_output.shape)
        print(gold.shape)
        try:
            torch.testing.assert_close(gold, simulated_output, rtol=1e-4, atol=1e-6)
            print("Congratulations! Test passed!")
        except AssertionError as e:
            print("Mismatch found:", e)
            print("Output tensor:", simulated_output)
            print("Gold tensor:", gold)
    return (cycles, duration_ms, duration_s)
