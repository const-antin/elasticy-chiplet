from typing import List, Union, Tuple
import csv
from dataclasses import dataclass
import random
import math


import torch
import numpy as np
from networkx import MultiDiGraph

from step_py.datatype import Float32
from utils.draw_graph import save_graph_format
from rewrite.broadcast import infer_broadcast

from sim import SimConfig, simulate, HBMConfig

from step_py.ops import (
    StepOps,
    Broadcast,
    UnaryMap,
    get_stream,
    LinearOffChipLoad as OffChipLoad,
    RandomOffChipLoad,
    BinaryMap,
    Flatten,
    Accum,
    StaticReassemble,
    BinaryMapAccum,
    RetileStreamify,
    ReshapePadStream,
)
from step_py.utility_ops import PrinterContext, ConsumerContext
from step_py.functions import map_fn, init_fn, map_accum_fn, accum_fn

from utils.moe import *

from end_to_end import ResultDict, AttentionSpec, MoeMetric, AttentionMetric
from end_to_end.model_configs import *
from end_to_end.attention.qkv_gen import qkv_gen, rms_norm
from end_to_end.attention.qkv_gen_attention import qkv_gen_attention
from end_to_end.attention.static_parallel import build_static_par
from end_to_end.conversion.o_proj import reshape_o_proj
from end_to_end.conversion.static_par_input_reassemble import input_reassemble

from end_to_end.moe import build_and_calculate_static_moe_metric

import sympy

import json
import csv

from datetime import datetime, timezone


def attention_alloc_compute(
    result_dict: ResultDict,
    step_graph: MultiDiGraph,
):
    allocated_compute = 0
    for node_tuple in step_graph.nodes(data=True):
        node, _ = node_tuple
        if isinstance(node, UnaryMap) and isinstance(
            node.fn,
            (
                map_fn.Pow2,
                map_fn.RowWiseSum,
                map_fn.AddImmediate,
                map_fn.Rsqrt,
                map_fn.Exp,
                map_fn.Silu,
            ),
        ):
            allocated_compute += node.compute_bw
        elif isinstance(node, BinaryMap) and isinstance(
            node.fn, (map_fn.Add, map_fn.Mul, map_fn.Matmul, map_fn.Div)
        ):
            allocated_compute += node.compute_bw
        elif isinstance(node, BinaryMapAccum) and isinstance(
            node.fn, (map_accum_fn.Matmul)
        ):
            allocated_compute += node.compute_bw
        elif isinstance(node, Accum) and isinstance(node.fn, (accum_fn.Add)):
            allocated_compute += node.compute_bw

    result_dict["attention_metric"]["allocated_flops"] = allocated_compute


def get_attention_memory_metric(
    result_dict: ResultDict,
    step_graph: MultiDiGraph,
):

    total_off_chip_traffic = sympy.Integer(0)
    total_off_chip_traffic_equation = sympy.Integer(0)
    total_on_chip_requirement = sympy.Integer(0)

    for node_tuple in step_graph.nodes(data=True):
        node, _ = node_tuple
        if isinstance(node, StepOps):
            if (
                isinstance(node, RandomOffChipLoad)
                and get_stream(node).has_ragged_dim()
            ):
                total_off_chip_traffic_equation = sympy.Add(
                    total_off_chip_traffic_equation, node.off_chip_traffic()
                )
                total_on_chip_requirement = sympy.Add(
                    total_on_chip_requirement, node.on_chip_requirement()
                )
                result_dict["tracked_by_sim"].append(
                    f"{node.__class__.__name__}_{node.instance_id}"
                )
                node.track_traffic = True
            else:
                total_off_chip_traffic = sympy.Add(
                    total_off_chip_traffic, node.off_chip_traffic()
                )
                total_off_chip_traffic_equation = sympy.Add(
                    total_off_chip_traffic_equation, node.off_chip_traffic()
                )
                total_on_chip_requirement = sympy.Add(
                    total_on_chip_requirement, node.on_chip_requirement()
                )
        else:
            raise ValueError(f"Node {node} in the graph is not a StepOps")

    # ============= Off-chip memory traffic ==============
    print(f"total_off_chip_traffic: {total_off_chip_traffic}")
    result_dict["attention_metric"]["off_chip_traffic_byte"] = int(
        total_off_chip_traffic
    )
    result_dict["attention_metric"][
        "off_chip_traffic_byte_equation"
    ] = total_off_chip_traffic_equation

    # ============== On-chip memory requirement ==============
    print(f"total_on_chip_requirement: {total_on_chip_requirement}")
    result_dict["attention_metric"]["on_chip_mem_byte"] = int(total_on_chip_requirement)


def attention_flops(model_config: BaseModelConfig, num_token_list: List[int]) -> int:
    """
    Total FLOPs for attention layer (before FFN MoE):
    """
    total_flops = 0
    batch = len(num_token_list)

    # 1. Input RMS Norm: [B, HID]
    # Operations: square (HID), sum (HID), rsqrt (1), multiply (HID)
    # Total: ~3*HID per token
    rms_norm_input_flops = batch * model_config.hidden_dim * 3

    # 2. QKV Projections: [B, HID] @ [HID, N*HEAD_DIM]
    # Q projection: [B, HID] @ [HID, num_heads * head_dim]
    # K projection: [B, HID] @ [HID, num_kv_heads * head_dim]
    # V projection: [B, HID] @ [HID, num_kv_heads * head_dim]
    q_proj_flops = (
        batch
        * model_config.hidden_dim
        * model_config.num_heads
        * model_config.head_dim
        * 2
    )
    k_proj_flops = (
        batch
        * model_config.hidden_dim
        * model_config.num_kv_heads
        * model_config.head_dim
        * 2
    )
    v_proj_flops = (
        batch
        * model_config.hidden_dim
        * model_config.num_kv_heads
        * model_config.head_dim
        * 2
    )

    # 3. RMS Norm on Q and K: [B, num_heads, head_dim] and [B, num_kv_heads, head_dim]
    # Operations per head: square (head_dim), sum (head_dim), rsqrt (1), multiply (head_dim)
    q_rms_norm_flops = batch * model_config.num_heads * model_config.head_dim * 3
    k_rms_norm_flops = batch * model_config.num_kv_heads * model_config.head_dim * 3

    # 4. Rotary Embedding on Q and K
    # For each of Q and K:
    # - rotate_half: negate (head_dim/2)
    # - multiply with cos: (num_heads * head_dim) for Q, (num_kv_heads * head_dim) for K
    # - multiply with sin: (num_heads * head_dim) for Q, (num_kv_heads * head_dim) for K
    # - add: (num_heads * head_dim) for Q, (num_kv_heads * head_dim) for K
    # Total: ~3 * num_heads * head_dim for Q, ~3 * num_kv_heads * head_dim for K
    q_rotary_flops = batch * model_config.num_heads * model_config.head_dim * 3
    k_rotary_flops = batch * model_config.num_kv_heads * model_config.head_dim * 3

    # 5. Attention computation: Q @ K^T + Attention @ V
    # For each request with kv_length cached tokens:
    # Q @ K^T: kv_length * head_dim * num_kv_heads * query_per_kvhead * 2 (multiply-add)
    # Attention @ V: kv_length * head_dim * num_kv_heads * query_per_kvhead * 2
    attention_core_flops = 0
    for kv_length in num_token_list:
        attention_core_flops += (
            4
            * kv_length
            * model_config.head_dim
            * model_config.num_kv_heads
            * model_config.query_per_kvhead
        )

    # 6. O projection: [B, num_heads * head_dim] @ [num_heads * head_dim, HID]
    o_proj_flops = (
        batch
        * model_config.num_heads
        * model_config.head_dim
        * model_config.hidden_dim
        * 2
    )

    # 7. Residual Add: [B, HID] + [B, HID]
    residual_add_flops = batch * model_config.hidden_dim

    # Sum all components
    total_flops = (
        rms_norm_input_flops
        + q_proj_flops
        + k_proj_flops
        + v_proj_flops
        + q_rms_norm_flops
        + k_rms_norm_flops
        + q_rotary_flops
        + k_rotary_flops
        + attention_core_flops
        + o_proj_flops
        + residual_add_flops
    )

    return total_flops


def run_static_baseline(
    model_name: str, tile_N, scale_seq=1, is_small=False
) -> ResultDict:
    seed = 5
    torch.manual_seed(seed)

    result_dict: ResultDict = {}
    result_dict["attention_metric"] = AttentionMetric()
    result_dict["moe_metric"] = MoeMetric()
    result_dict["tracked_by_sim"] = []

    # ====== Model config ======
    model_config: BaseModelConfig
    if model_name == "mixtral":
        model_config = SmallerMixtral8x7B() if is_small else Mixtral8x7B()
    elif model_name == "qwen":
        model_config = SmallerQwen30B() if is_small else Qwen30B()

    result_dict["model_name"] = str(model_config.__class__.__name__)

    # ====== Simulation config ======
    unit_comp = 1024  # 2048
    sim_config = {
        "metadata_fifo_depth": 16,
        "cache_write_back_fifo_depth": 4,
        "residual_fifo_depth": 32,
        "par_dispatch": 4,
        "mock_bf16": True,
        "channel_dict": {},
        "compute_bw": {
            "matmul": unit_comp,
            "exp": unit_comp,
            "multv": unit_comp,
            "tile_wise_rowsum": unit_comp,
            "intra_tile_rowsum": unit_comp,
            "softmax_div": unit_comp,
            "retile": unit_comp,
        },
    }

    # ====== Cache config ======
    # scale_seq = 8
    maxN = 4096 * scale_seq  # 6464 (before scaling)
    tile_seq_len = 32
    cache_row_offset_tiled = maxN // tile_seq_len

    # ====== Tile config ======
    tile_b = 16  # during QKV generation
    hidden_dim_tile = 64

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
    k_cache = torch.zeros(batch, maxN, model_config.num_kv_heads, model_config.head_dim)
    v_cache = torch.zeros(batch, maxN, model_config.num_kv_heads, model_config.head_dim)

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
            {"start": 1, "end": 64, "stdev": 1034},
            # {"start": 4007, "end": 4070, "stdev": 996},
            # {"start": 3123, "end": 3186, "stdev": 995},
            # {"start": 733, "end": 796, "stdev": 995},
        ],
        "low": [
            # batch with lowest stdev
            # {"start": 2019, "end": 2082, "stdev": 508},
            # {"start": 4185, "end": 4248, "stdev": 484},
            # {"start": 271, "end": 334, "stdev": 477},
        ],
    }

    # ---- Time multiplexing config ----
    # tile_N = 32
    tile_F = 48

    base_flops = 1024  # unit flop for 128 case (no time sharing)
    flops_for_weighted_sum = 1024  # fixed among sweep

    sim_config["gate_compute_bw"] = base_flops
    sim_config["up_compute_bw"] = base_flops
    sim_config["act_fn_compute_bw"] = base_flops
    sim_config["mult_compute_bw"] = base_flops
    sim_config["down_compute_bw"] = base_flops
    sim_config["weight_scale_compute_bw"] = flops_for_weighted_sum
    sim_config["accum_compute_bw"] = flops_for_weighted_sum

    # ------------ Expert Indices ------------
    iter: int
    layer: int
    if model_name == "mixtral" and batch == 64:
        iter = 8
        layer = 10
    elif model_name == "mixtral" and batch == 1024:
        iter = 19
        layer = 9
    elif model_name == "qwen" and batch == 64:
        iter = 32
        layer = 12
    elif model_name == "qwen" and batch == 1024:
        iter = 22
        layer = 16

    expert_selection_file = f"./dyn_tiling/expert_routing/{model_name}_b{batch}/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]

    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(
        expert_indices.flatten(), minlength=model_config.n_routed_experts
    )
    print(f"Expert counts: {expert_counts}")

    expert_multihot = topk_to_multihot(
        expert_indices, model_config.n_routed_experts
    )  # [B, n_routed_experts]
    expert_onehot = topk_to_onehot(
        expert_indices, model_config.n_routed_experts
    )  # [B, n_activated_experts, n_routed_experts]

    # Expert routing weights
    # Apply softmax to normalize the weights
    expert_weights = torch.softmax(
        torch.randn(batch, model_config.n_activated_experts), dim=-1
    )  # [B, n_activated_experts]

    sim_config["expert_counts"] = expert_counts.tolist()

    # ---------------- Expert Weights ----------------------
    linear_gate_list = [
        torch.nn.Linear(model_config.dim, model_config.moe_inter_dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]
    linear_up_list = [
        torch.nn.Linear(model_config.dim, model_config.moe_inter_dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]
    linear_down_list = [
        torch.nn.Linear(model_config.moe_inter_dim, model_config.dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]

    w_gate_list = [
        linear_gate.weight.T.detach().clone().contiguous()
        for linear_gate in linear_gate_list
    ]
    w_up_list = [
        linear_up.weight.T.detach().clone().contiguous() for linear_up in linear_up_list
    ]
    w_down_list = [
        linear_down.weight.T.detach().clone().contiguous()
        for linear_down in linear_down_list
    ]
    # ------------------------------------------------------

    for kv_length_var, batch_list in batch_list_b64.items():

        for batch_spec in batch_list:
            result_dict["batch"] = batch
            result_dict["attention_spec"] = AttentionSpec(
                stdev=batch_spec["stdev"],
                start=batch_spec["start"],
                end=batch_spec["end"],
            )

            assert (
                batch == batch_spec["end"] - batch_spec["start"] + 1
            ), "Batch must be equal to high - low + 1"

            trace_file = f"./dynamic_par/azure_trace/b{batch}/conv_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.npy"
            raw_np_arr = np.load(trace_file)
            np_arr_int = raw_np_arr.astype(np.int64)
            num_token_list = np_arr_int.tolist()
            num_token_list = [x * scale_seq for x in num_token_list]

            print(f"num_token_list: {num_token_list}")

            seq_len_tiled = torch.tensor(
                [(x + 1 + tile_seq_len - 1) // tile_seq_len for x in num_token_list]
            )

            offset = torch.tensor([x % tile_seq_len for x in num_token_list])

            # ====== Initialize KV cache ======
            # k_cache: [batch, maxN, num_kv_heads, head_dim]
            # v_cache: [batch, maxN, num_kv_heads, head_dim]
            for i in range(batch):
                k_cache[i, : num_token_list[i]] = torch.randn(
                    num_token_list[i], model_config.num_kv_heads, model_config.head_dim
                )
                v_cache[i, : num_token_list[i]] = torch.randn(
                    num_token_list[i], model_config.num_kv_heads, model_config.head_dim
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

            # [Layer Norm (RMS Norm)]
            # [B,HID] => [B,HID]
            # input:  4 x [1,1,1] (tile: [16,HID])
            # output: 4 x [1,1,1] (tile: [16,HID])
            input_layer_norm = rms_norm(
                step_graph,
                par_inputs,
                model_config,
                sim_config,
            )

            # [QKV Gen]
            # [B,HID] => [B,N_HEAD,HEAD]
            # input:      4 x [1,1,1] (tile: [16,HID])
            # output: (q) 4 x [1,16,1,1] (tile: [N_HEAD,HEAD])
            #         (k) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            #         (v) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            q, k, v = qkv_gen(
                step_graph=step_graph,
                inputs=input_layer_norm,
                q_proj=q_proj,
                k_proj=k_proj,
                v_proj=v_proj,
                cos=cos,
                sin=sin,
                model_config=model_config,
                sim_config=sim_config,
            )

            # [QKV Gen => Attention]
            # [B,N_HEAD,HEAD] => [B,N_HEAD,HEAD]
            # input:  (q) 4 x [1,16,1,1] (tile: [N_HEAD,HEAD])
            #         (k) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            #         (v) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            # output: (q) 1 x [1,64,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, HEAD])
            #         (k) 1 x [1,64,N_KV_HEAD] (tile: [1, HEAD])
            #         (v) 1 x [1,64,N_KV_HEAD] (tile: [1, HEAD])
            merged_q, merged_k, merged_v = qkv_gen_attention(
                step_graph, q, k, v, model_config
            )

            # [Attention]
            # [64,N_HEAD,HEAD] => [64,N_HEAD,HEAD] => [64,N_HEAD,HEAD,
            # in : (q) 1 x [1,B,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, HEAD])
            #      (k) 1 x [1,B,N_KV_HEAD] (tile: [1, HEAD])
            #      (v) 1 x [1,B,N_KV_HEAD] (tile: [1, HEAD])
            # tensors: (idx) [B] (tile: [1,1])
            #          (seq_len) [B] (tile: [1,1])
            #          (offset) [B] (tile: [1,1])
            # out: (o) 4 x [16, num_kv_heads] (tile: [query_per_kvhead, D])
            #      (idx) 4 x [16] (tile: [1,1]) => Sinked for now, but can be used for future iterations
            #      (seq_len) 4 x [16] (tile: [1,1]) => Sinked for now, but can be used for future iterations
            #      (offset) 4 x [16] (tile: [1,1]) => Sinked for now, but can be used for future iterations
            par_atten_outputs = build_static_par(
                step_graph=step_graph,
                model_config=model_config,
                query=merged_q,
                key=merged_k,
                value=merged_v,
                k_cache=k_cache.flatten(0, -2),  # [-1, head_dim]
                v_cache=v_cache.flatten(0, -2),  # [-1, head_dim]
                idx=torch.arange(batch, dtype=torch.int64).to(torch.uint64),
                seq_len=seq_len_tiled.to(torch.uint64),
                offset=offset.to(torch.uint64),
                par_factor=4,
                metadata_fifo_depth=sim_config["metadata_fifo_depth"],
                cache_write_back_fifo_depth=sim_config["cache_write_back_fifo_depth"],
                cache_row_offset_tiled=cache_row_offset_tiled,
                tile_N=tile_seq_len,
                compute_bw=sim_config["compute_bw"],
                mock_bf16=sim_config["mock_bf16"],
                par_dispatch=sim_config["par_dispatch"],
                channel_dict=sim_config["channel_dict"],
            )

            # [Collect inputs]
            # input:  4 x [16,num_kv_heads] (tile: [query_per_kvhead, HEAD]
            # output:     [64,num_kv_heads]  (tile: [query_per_kvhead, HEAD])
            collected_inputs = StaticReassemble(
                graph=step_graph,
                inputs=par_atten_outputs,
                merge_rank=1,
                switch_cycles=[1] * 4,
            )
            # sim_config["channel_dict"][collected_inputs.instance_id] = 256

            # [Reshape & o_proj]
            # in:  1 x [64, num_kv_heads] (tile: [query_per_kvhead, D])
            # out: 1 x [4] (tile: [16, HID])
            o_proj = reshape_o_proj(
                step_graph, collected_inputs, model_config, sim_config, hidden_dim_tile
            )

            # [Reorder input tiles before residual add]
            # in:  4 x [1,1,1] (tile: [16,HID])
            # out: 1 x [4] (tile: [16,HID])
            reordered_inputs = input_reassemble(
                step_graph, par_inputs, model_config, sim_config
            )

            sim_config["channel_dict"][reordered_inputs.instance_id] = sim_config[
                "residual_fifo_depth"
            ]

            # [Residual Add]
            # in:  1x [4] (tile: [16,HID])
            # out: 1x [4] (tile: [16,HID])
            res_add_0_src = BinaryMap(
                graph=step_graph,
                in1=o_proj,
                in2=reordered_inputs,
                fn=map_fn.Add(),
                write_back_mu=False,
                compute_bw=sim_config["compute_bw"]["exp"],
            )

            res_add_0 = (Broadcast(step_graph, res_add_0_src, 1), 0)
            sim_config["channel_dict"][res_add_0[0].instance_id] = sim_config[
                "residual_fifo_depth"
            ]

            # [RMS Norm]
            # in:  1 x [4] (tile: [16,HID])
            # out: 1 x [4] (tile: [16,HID])
            post_attention_layer_norm = rms_norm(
                step_graph,
                [res_add_0_src],
                model_config,
                sim_config,
            )[0]

            # [RMS Norm => MoE]
            # in:  [4] (tile: [16,HID])
            # out: [64] (tile: [1,HID])
            #   => [1,64] (tile: [1,HID])
            prepare_moe = ReshapePadStream(
                graph=step_graph,
                input=RetileStreamify(
                    graph=step_graph, input=post_attention_layer_norm, split_row=True
                ),
                chunk_size=batch,
                reshape_rank=0,
                write_back_mu=False,
                pad_fn=init_fn.Zero(
                    shape=(1, model_config.hidden_dim), dtype=Float32()
                ),
                have_pad_stream=False,
            )

            # Calculate the metrics so far
            get_attention_memory_metric(result_dict, step_graph)
            result_dict["attention_metric"]["flops"] = attention_flops(
                model_config, num_token_list
            )
            attention_alloc_compute(result_dict, step_graph)

            # Call the function to build the graph for the MoE part & residual add
            # & Calculate the metric for the MoE part

            moe_output = build_and_calculate_static_moe_metric(
                step_graph,
                prepare_moe,
                res_add_0,
                expert_multihot,
                expert_onehot,
                expert_weights,
                w_gate_list,
                w_up_list,
                w_down_list,
                model_config,
                sim_config,
                batch,
                tile_N,
                tile_F,
                result_dict,
            )

            _ = ConsumerContext(
                graph=step_graph,
                input=moe_output,
            )

            # The gating network has to be in here, but to preserve the
            # expert routing data, we replace it with a SelectGen node for now.
            # In reality, this would be similar to the QKV generation's (linear - normalize) structure.

            ############ Handle Output ############

            # for namei, i in zip(["q", "k", "v"], [merged_q, merged_k, merged_v]):
            #     for idx, j in enumerate(i):
            #         # _ = OffChipStore(
            #         #     graph=step_graph,
            #         #     input=j,
            #         #     par_dispatch=sim_config["par_dispatch"],
            #         #     store_file_name=f"output_{namei}_{idx}",
            #         # )
            #         if namei == "q" and idx == 0:
            #             print(f"output stream shape: {get_stream(j).shape}")
            #             print(f"output tile shape: {get_stream(j).stream_dtype.shape}")
            #             _ = PrinterContext(
            #                 graph=step_graph,
            #                 input=j,
            #             )
            #         else:
            #             _ = ConsumerContext(
            #                 graph=step_graph,
            #                 input=j,
            #             )

            # for namei, i in zip(["q", "k", "v"], [merged_q, merged_k, merged_v]):
            #     if namei == "q":
            #         print(f"output stream shape: {get_stream(i).shape}")
            #         print(f"output tile shape: {get_stream(i).stream_dtype.shape}")
            #         _ = PrinterContext(
            #             graph=step_graph,
            #             input=i,
            #         )
            #     else:
            #         _ = ConsumerContext(
            #             graph=step_graph,
            #             input=i,
            #         )

            ############ Simulate ############

            step_graph = infer_broadcast(step_graph)
            save_graph = False

            if save_graph:
                OUTPUT_FILENAME = "qkv_gen_attention"
                save_graph_format(
                    step_graph,
                    OUTPUT_FILENAME,
                    [
                        "svg",
                    ],
                )

            simulate_rust = "timing"

            hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
            cycles, duration_ms, duration_s = simulate(
                step_graph,
                False,  # logging
                hbm_config,
                SimConfig(
                    channel_depth=2,
                    functional_sim=simulate_rust == "full",
                    mock_bf16=sim_config["mock_bf16"],
                    # config_dict=sim_config["channel_dict"],
                ),
                "graph.pb",
            )

            # Update final metrics using the simulation results
            result_dict["cycles"] = cycles

    return result_dict


def add_sim_tracked(result_dict: ResultDict):
    off_chip_traffic = 0

    for node_id in result_dict["tracked_by_sim"]:
        # open f"{nodd_id}.json" and read the number
        with open(f"./{node_id}.json", "r") as f:
            data = f.read()
            json_data = json.loads(data)
            off_chip_traffic += int(json_data["total_bytes_read"])

    result_dict["attention_metric"]["off_chip_traffic_byte"] += off_chip_traffic


def test_static_mixtral_tile16():
    """
    Test static models and return the result dictionary.
    """
    now = datetime.now(timezone.utc)
    print(f"Start static mixtral: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    tile_N = 16
    # result_dict = run_static_baseline(
    #     model_name="mixtral", tile_N=tile_N, is_small=True
    # )
    result_dict = run_static_baseline(
        model_name="mixtral", tile_N=tile_N, scale_seq=1, is_small=False
    )

    add_sim_tracked(result_dict)

    data_dict = {
        "model_name": result_dict["model_name"],
        "batch": result_dict["batch"],
        "stdev": result_dict["attention_spec"]["stdev"],
        "start": result_dict["attention_spec"]["start"],
        "end": result_dict["attention_spec"]["end"],
        "cycles": result_dict["cycles"],
        "flops": result_dict["attention_metric"]["flops"]
        + result_dict["moe_metric"]["flops"],
        "on_chip_mem_byte": result_dict["attention_metric"]["on_chip_mem_byte"]
        + result_dict["moe_metric"]["on_chip_mem_byte"],
        "off_chip_traffic_byte": result_dict["attention_metric"][
            "off_chip_traffic_byte"
        ]
        + result_dict["moe_metric"]["off_chip_traffic_byte"],
        "allocated_flops": result_dict["attention_metric"]["allocated_flops"]
        + result_dict["moe_metric"]["allocated_flops"],
    }

    print(data_dict)

    # Write single row
    with open(
        f'./end_to_end/reproduce_paper/static_{result_dict["model_name"]}_tile{tile_N}.csv',
        "w",
        newline="",
    ) as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
        writer.writeheader()
        writer.writerow(data_dict)


def test_static_mixtral_tile32():
    """
    Test static models and return the result dictionary.
    """
    now = datetime.now(timezone.utc)
    print(f"Start static mixtral: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    tile_N = 32
    # result_dict = run_static_baseline(
    #     model_name="mixtral", tile_N=tile_N, is_small=True
    # )
    result_dict = run_static_baseline(
        model_name="mixtral", tile_N=tile_N, scale_seq=1, is_small=False
    )

    add_sim_tracked(result_dict)

    data_dict = {
        "model_name": result_dict["model_name"],
        "batch": result_dict["batch"],
        "stdev": result_dict["attention_spec"]["stdev"],
        "start": result_dict["attention_spec"]["start"],
        "end": result_dict["attention_spec"]["end"],
        "cycles": result_dict["cycles"],
        "flops": result_dict["attention_metric"]["flops"]
        + result_dict["moe_metric"]["flops"],
        "on_chip_mem_byte": result_dict["attention_metric"]["on_chip_mem_byte"]
        + result_dict["moe_metric"]["on_chip_mem_byte"],
        "off_chip_traffic_byte": result_dict["attention_metric"][
            "off_chip_traffic_byte"
        ]
        + result_dict["moe_metric"]["off_chip_traffic_byte"],
        "allocated_flops": result_dict["attention_metric"]["allocated_flops"]
        + result_dict["moe_metric"]["allocated_flops"],
    }

    print(data_dict)

    # Write single row
    with open(
        f'./end_to_end/reproduce_paper/static_{result_dict["model_name"]}_tile{tile_N}.csv',
        "w",
        newline="",
    ) as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
        writer.writeheader()
        writer.writerow(data_dict)


def test_static_qwen_tile8():
    """
    Test static models and return the result dictionary.
    """

    now = datetime.now(timezone.utc)
    print(f"Start static qwen: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    tile_N = 8
    # result_dict = run_static_baseline(model_name="qwen", tile_N=tile_N, is_small=True)
    result_dict = run_static_baseline(
        model_name="qwen", tile_N=tile_N, scale_seq=16, is_small=False
    )

    add_sim_tracked(result_dict)

    data_dict = {
        "model_name": result_dict["model_name"],
        "batch": result_dict["batch"],
        "stdev": result_dict["attention_spec"]["stdev"],
        "start": result_dict["attention_spec"]["start"],
        "end": result_dict["attention_spec"]["end"],
        "cycles": result_dict["cycles"],
        "flops": result_dict["attention_metric"]["flops"]
        + result_dict["moe_metric"]["flops"],
        "on_chip_mem_byte": result_dict["attention_metric"]["on_chip_mem_byte"]
        + result_dict["moe_metric"]["on_chip_mem_byte"],
        "off_chip_traffic_byte": result_dict["attention_metric"][
            "off_chip_traffic_byte"
        ]
        + result_dict["moe_metric"]["off_chip_traffic_byte"],
        "allocated_flops": result_dict["attention_metric"]["allocated_flops"]
        + result_dict["moe_metric"]["allocated_flops"],
    }

    print(data_dict)

    # Write single row
    with open(
        f'./end_to_end/reproduce_paper/static_{result_dict["model_name"]}_tile{tile_N}.csv',
        "w",
        newline="",
    ) as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
        writer.writeheader()
        writer.writerow(data_dict)


def test_static_qwen_tile64():
    """
    Test static models and return the result dictionary.
    """

    now = datetime.now(timezone.utc)
    print(f"Start static qwen: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    tile_N = 64
    # result_dict = run_static_baseline(model_name="qwen", tile_N=tile_N, is_small=True)
    result_dict = run_static_baseline(
        model_name="qwen", tile_N=tile_N, scale_seq=16, is_small=False
    )

    add_sim_tracked(result_dict)

    print(result_dict)

    data_dict = {
        "model_name": result_dict["model_name"],
        "batch": result_dict["batch"],
        "stdev": result_dict["attention_spec"]["stdev"],
        "start": result_dict["attention_spec"]["start"],
        "end": result_dict["attention_spec"]["end"],
        "cycles": result_dict["cycles"],
        "flops": result_dict["attention_metric"]["flops"]
        + result_dict["moe_metric"]["flops"],
        "on_chip_mem_byte": result_dict["attention_metric"]["on_chip_mem_byte"]
        + result_dict["moe_metric"]["on_chip_mem_byte"],
        "off_chip_traffic_byte": result_dict["attention_metric"][
            "off_chip_traffic_byte"
        ]
        + result_dict["moe_metric"]["off_chip_traffic_byte"],
        "allocated_flops": result_dict["attention_metric"]["allocated_flops"]
        + result_dict["moe_metric"]["allocated_flops"],
    }

    print(data_dict)

    # Write single row
    with open(
        f'./end_to_end/reproduce_paper/static_{result_dict["model_name"]}_tile{tile_N}.csv',
        "w",
        newline="",
    ) as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
        writer.writeheader()
        writer.writerow(data_dict)
