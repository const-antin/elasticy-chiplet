from typing import List, Union, Tuple
import csv
from dataclasses import dataclass
import random
import math

import torch
import numpy as np
from networkx import MultiDiGraph

from utils.draw_graph import save_graph_format
from rewrite.broadcast import infer_broadcast
from step_py.ops import LinearOffChipLoad as OffChipLoad
from step_py.ops import StepOps, get_stream
from sim import SimConfig, simulate, HBMConfig
from end_to_end.model_configs import *
from end_to_end.dynamic_parallel import run_dynmic_par
from end_to_end.qkv_gen import qkv_gen
from step_py.utility_ops import PrinterContext, ConsumerContext


def combined_atten_moe(input_streams: List[Union[StepOps, Tuple[StepOps, int]]]):
    """
    Docstring for combined_atten_moe

    Args:
        - input_stremas: [64,N_HEAD] (tile: [1,HEAD])
        - output_stream: [64,1] (tile: [1,HID])
    """

    # [QKV Gen => Attention] Stage 1:
    # input stream: 4 x [16,N_HEAD] (tile: [1,HEAD])
    # output stream: [1,64,N_HEAD] (tile: [1,HEAD])

    # [Attention] Stage 2:
    #

    # [Attention] Stage 3: Partition data to parallelize
    # input stream: [1,64,N_HEAD] (tile: [1,HEAD])
    # control stream: [1,64] (dtype: multihot)
    # output stream: 4 x [Dyn,N_HEAD] (tile: [1,HEAD])
    # for q,k,v,idx,seq_len,offset

    # [Attention] Stage 4:
    # Build flashattention

    # [Attention] Stage 5: Merge heads
    # input stream: 4 x [Dyn,N_HEAD] (tile: [1,HEAD])
    # output stream: 4 x [Dyn,1] (tile: [1,HID])

    # [Attention => MOE] Stage 6: Collect outputs
    # input stream: 4 x [Dyn,1] (tile: [1,HID])
    # output stream: [64,1] (tile: [1,HID])

    # [MOE] timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile


def test_qwen_layer():
    # ====== Model config ======
    # model_config = Qwen30B()
    model_config = SmallerQwen30B()

    # ====== Simulation config ======
    sim_config = {
        "metadata_fifo_depth": 16,
        "cache_write_back_fifo_depth": 4,
        "par_dispatch": 4,
        "mock_bf16": True,
        "compute_bw": {
            "matmul": 2048,
            "exp": 2048,
            "multv": 2048,
            "tile_wise_rowsum": 2048,
            "intra_tile_rowsum": 2048,
            "softmax_div": 2048,
            "retile": 2048,
        },
    }

    # ====== Cache config ======
    maxN = 6464
    tile_seq_len = 32
    cache_row_offset_tiled = maxN // tile_seq_len

    # ====== Tile config ======
    tile_b = 16  # during QKV generation

    # ====== Input config ======
    batch = 64
    par_factor = 4
    input_tensor = torch.randn(batch, model_config.hidden_dim)  # [B, HID]
    q_proj = torch.randn(
        model_config.hidden_dim, model_config.num_heads * model_config.head_dim
    )
    k_proj = torch.randn(
        model_config.hidden_dim, model_config.num_kv_heads * model_config.head_dim
    )
    v_proj = torch.randn(
        model_config.hidden_dim, model_config.num_kv_heads * model_config.head_dim
    )
    cos = torch.randn(batch, 1, model_config.head_dim)
    sin = torch.randn(batch, 1, model_config.head_dim)
    # cos, sin

    # ====== Data Creation ======
    k_cache = torch.zeros(batch, maxN, model_config.head_dim)
    v_cache = torch.zeros(batch, maxN, model_config.head_dim)

    random.seed(42)
    # num_token_list = [random.randint(8, 30) for _ in range(batch)]

    # ---- config for batch 64 ----
    batch_list_b64 = {
        "high": [
            # batch with high stdev
            # {"start": 961, "end": 1024, "stdev": 1457},
            # {"start": 3239, "end": 3302, "stdev": 1374},
            # {"start": 1727, "end": 1790, "stdev": 1370},
        ],
        "med": [
            # batch with similar stdev
            # {"start": 4007, "end": 4070, "stdev": 996},
            # {"start": 3123, "end": 3186, "stdev": 995},
            # {"start": 733, "end": 796, "stdev": 995},
        ],
        "low": [
            # batch with lowest stdev
            {"start": 2019, "end": 2082, "stdev": 508},
            # {"start": 4185, "end": 4248, "stdev": 484},
            # {"start": 271, "end": 334, "stdev": 477},
        ],
    }

    check_intermediate = False

    for kv_length_var, batch_list in batch_list_b64.items():

        for batch_spec in batch_list:
            assert (
                batch == batch_spec["end"] - batch_spec["start"] + 1
            ), "Batch must be equal to high - low + 1"

            trace_file = f"./dynamic_par/azure_trace/b{batch}/conv_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.npy"
            raw_np_arr = np.load(trace_file)
            np_arr_int = raw_np_arr.astype(np.int64)
            num_token_list = np_arr_int.tolist()
            print(f"num_token_list: {num_token_list}")

            seq_len_tiled = torch.tensor(
                [(x + 1 + tile_seq_len - 1) // tile_seq_len for x in num_token_list]
            )

            offset = torch.tensor([x % tile_seq_len for x in num_token_list])

            # ====== Initialize KV cache ======
            # k_cache: [batch, maxN, head_dim]
            # v_cache: [batch, maxN, head_dim]
            for i in range(batch):
                k_cache[i, : num_token_list[i]] = torch.randn(
                    num_token_list[i], model_config.head_dim
                )
                v_cache[i, : num_token_list[i]] = torch.randn(
                    num_token_list[i], model_config.head_dim
                )

            # ====== Input Generation ======
            # 4 x [1,1,1] (tile: [16,HID])
            par_inputs = [
                OffChipLoad(
                    underlying=input_tensor[i * 16 : (i + 1) * 16, :],  # [16, HID]
                    stride=(1, 1),
                    out_shape_tiled=(1, 1),
                    tile_row=tile_b,
                    tile_col=model_config.hidden_dim,
                    par_dispatch=sim_config["par_dispatch"],
                    mock_bf16=sim_config["mock_bf16"],
                )
                for i in range(par_factor)
            ]

            ############ Start building the graph ############
            step_graph = MultiDiGraph()

            # [QKV Gen]
            # input:   4 x [1,1,1] (tile: [16,HID])
            # out: (q) 4 x [1,16]  (tile: [N_HEAD, HEAD])
            #      (k) 4 x [1,16]  (tile: [N_KV_HEAD, HEAD])
            #      (v) 4 x [1,16]  (tile: [N_KV_HEAD, HEAD])
            q, k, v = qkv_gen(
                step_graph=step_graph,
                inputs=par_inputs,
                q_proj=q_proj,
                k_proj=k_proj,
                v_proj=v_proj,
                cos=cos,
                sin=sin,
                model_config=model_config,
                sim_config=sim_config,
            )

            ############ Handle Output ############

            for namei, i in zip(["q", "k", "v"], [q, k, v]):
                for idx, j in enumerate(i):
                    # _ = OffChipStore(
                    #     graph=step_graph,
                    #     input=j,
                    #     par_dispatch=sim_config["par_dispatch"],
                    #     store_file_name=f"output_{namei}_{idx}",
                    # )
                    if namei == "q" and idx == 0:
                        print(f"output stream shape: {get_stream(j).shape}")
                        print(f"output tile shape: {get_stream(j).stream_dtype.shape}")
                        _ = PrinterContext(
                            graph=step_graph,
                            input=j,
                        )
                    else:
                        _ = ConsumerContext(
                            graph=step_graph,
                            input=j,
                        )

            ############ Simulate ############

            step_graph = infer_broadcast(step_graph)
            save_graph = False

            if save_graph:
                OUTPUT_FILENAME = "qkv_gen"
                save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"])

            simulate_rust = "full"

            hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
            cycles, duration_ms, duration_s = simulate(
                step_graph,
                False,  # logging
                hbm_config,
                SimConfig(
                    channel_depth=None,
                    functional_sim=simulate_rust == "full",
                    mock_bf16=sim_config["mock_bf16"],
                ),
                "/home/ginasohn/step_tl/graph.pb",
            )
            # [QKV Gen => Attention]
            # in : (q) 4 x [1,16] (tile: [N_HEAD, HEAD])
            #      (k) 4 x [1,16] (tile: [N_KV_HEAD, HEAD])
            #      (v) 4 x [1,16] (tile: [N_KV_HEAD, HEAD])
            # out: (q) 1 x [64] (tile: [N_HEAD, HEAD])
            #      (k) 1 x [64] (tile: [N_KV_HEAD, HEAD])
            #      (v) 1 x [64] (tile: [N_KV_HEAD, HEAD])

            # [Attention]
            # in : (q) 1 x [64] (tile: [N_HEAD, HEAD])
            #      (k) 1 x [64] (tile: [N_KV_HEAD, HEAD])
            #      (v) 1 x [64] (tile: [N_KV_HEAD, HEAD])
            #      (idx) 1 x [64] (tile: [1,1])
            #      (seq_len) 1 x [64] (tile: [1,1])
            #      (offset) 1 x [64] (tile: [1,1])
            # out: (o) 4 x [Dyn] (tile: [])
            #      (idx) 4 x [Dyn] (tile: [1,1])
            #      (seq_len) 4 x [Dyn] (tile: [1,1])
            #      (offset) 4 x [Dyn] (tile: [1,1])

            # [Attention => MoE]
            # sink idx, seq_len, offset for now
            # in:  4 x [Dyn] (tile: [])
            # out: [64] (tile: [1,HID])

            # The gating network has to be in here, but to preserve the
            # expert routing data, we replace it with a SelectGen node for now.
            # In reality, this would be similar to the QKV generation's (linear - normalize) structure.

            # [MoE]
            # in: [64] (tile: [1,HID])
            # control: [64]
            # timeshare

            # dynamic_cycles = run_dynmic_par(
            #     batch=batch,
            #     cache_row_offset_tiled=cache_row_offset_tiled,
            #     tile_N=tile_N,
            #     metadata_fifo_depth=metadata_fifo_depth,
            #     cache_write_back_fifo_depth=cache_write_back_fifo_depth,
            #     model_config=model_config,
            #     k_cache=k_cache.reshape(batch * maxN, model_config.head_dim),
            #     v_cache=v_cache.reshape(batch * maxN, model_config.head_dim),
            #     seq_len=seq_len_tiled,
            #     offset=offset,
            #     compute_bw=compute_bw,
            #     mock_bf16=True,
            #     simulate_rust="timing",  # "full", "timing", "serialize", None
            #     check_gold=False,
            #     save_graph=True,
            # )
            # if check_intermediate:
            #     with open(
            #         f"./dynamic_par/dynamic_interleave_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.txt",
            #         "a",
            #         encoding="utf-8",
            #     ) as file:
            #         file.write(f"{dynamic_cycles}\n")
