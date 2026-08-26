from typing import List, Union, Tuple
import csv
from dataclasses import dataclass
import random
import math

import torch
import numpy as np
from networkx import MultiDiGraph

from end_to_end.attention import qkv_gen_attention
from end_to_end.attention.static_parallel import build_static
from end_to_end.static_baseline import (
    attention_alloc_compute,
    add_sim_tracked,
    attention_flops,
)
from step_py.datatype import Float32
from utils.draw_graph import save_graph_format
from rewrite.broadcast import infer_broadcast

from sim import SimConfig, serialize, simulate, HBMConfig

from step_py.ops import (
    Flatten,
    OffChipStore,
    Reshape,
    StepOps,
    get_stream,
    RandomOffChipLoad,
    Broadcast,
    LinearOffChipLoad as OffChipLoad,
    BinaryMap,
    EagerMerge,
    RetileStreamify,
    ReshapePadStream,
)
from step_py.utility_ops import PrinterContext, ConsumerContext
from step_py.functions import map_fn, init_fn

import os
import sympy

from utils.moe import *

from end_to_end import ResultDict, AttentionSpec, MoeMetric, AttentionMetric
from end_to_end.model_configs import *
from end_to_end.attention.qkv_gen import qkv_gen, rms_norm
from end_to_end.attention.qkv_gen_attention import qkv_gen_attention
from end_to_end.attention.dynamic_parallel import build_dynamic_par
from end_to_end.conversion.o_proj import reshape_o_proj
from end_to_end.conversion.dyn_par_input_reassemble import input_reassemble
from end_to_end.moe import build_and_calculate_dyn_moe_metric

from datetime import datetime, timezone


# ------------ Group IDs (one per subcomputation) ------------
# QKV_GEN and BUILD_STATIC used to each be a single group_id covering all of
# their ops - too big for the small fabric's phased PnR auto-split, so both
# are broken into their sequential pipeline stages here (each stage is still
# its own dependency-ordered "color" for auto-split).
INPUT_LAYERNORM = 1
QKV_PROJ = 2
QKV_VIEW = 3
QKV_RMSNORM = 4
QKV_ROTATE_HALF = 5
QKV_ROTARY_COMBINE = 6
QKV_GEN_ATTENTION = 7
BUILD_STATIC_LOAD = 8
BUILD_STATIC_KCACHE = 8
BUILD_STATIC_VCACHE = 8
BUILD_STATIC_ATTN = 8
# Just the `seq_len`/`offset` chain: 2 MetadataGens (source nodes, no inputs)
# and their 2 Flattens. Its own color only to break a cycle -- the mask reads
# this metadata and writes into the attention path, so with the metadata in
# color 8 the DAG had 8 -> mask -> 8. MetadataGen is a source, so this color has
# no inbound edges, sorts first, and barely perturbs packing.
BUILD_STATIC_META = 12

# SAME color as attention. A cycle cannot be phase-split, and a streaming
# producer-consumer join must not be: with the mask in its own color the
# splitter put it in its OWN PHASE ahead of attention ([13],[8]), so the whole
# mask stream had to be buffered before attention ran -- it wedged ~4000 cycles
# in. The inert predicate accidentally avoided this by reading qkt, which closed
# a cycle 8->13->8 and forced the merge ([8,13]) -- and it drained (136,237).
BUILD_STATIC_MASK = 8
RESHAPE_O_PROJ = 9
RESIDUAL_ADD = 10
POST_ATTENTION_LAYERNORM = 11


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
    free_symbols = sorted(total_off_chip_traffic.free_symbols, key=str)

    sub_dict = {
        symbol: value
        for symbol, value in zip(free_symbols, [result_dict["batch"] // 4] * 4)
    }
    # print(f"off_chip_traffic: {off_chip_traffic}")

    off_chip_traffic_val = total_off_chip_traffic.subs(sub_dict)
    result_dict["attention_metric"]["off_chip_traffic_byte"] = int(off_chip_traffic_val)

    result_dict["attention_metric"][
        "off_chip_traffic_byte_equation"
    ] = total_off_chip_traffic_equation

    # ============== On-chip memory requirement ==============
    print(f"total_on_chip_requirement: {total_on_chip_requirement}")
    result_dict["attention_metric"]["on_chip_mem_byte"] = int(total_on_chip_requirement)


def run_dynamic_layer(
    model_name: str, scale_seq=1, is_small=False, online_softmax=False, tile_seq_len=32,
    model_config_override=None,
) -> tuple[MultiDiGraph, ResultDict]:
    """`online_softmax` selects the attention tail: False keeps the single-shot
    softmax this layer has always used, True swaps in the FlashAttention
    online-softmax cascade (see `attention/flashattn.py`).

    `tile_seq_len` is the KV sequence tile size. It has to stay <= the 16-wide
    hardware tile for the online-softmax path: the cascade subtracts a
    [1,1] running max from a [1,tile_seq_len] score block, and once
    tile_seq_len exceeds 16 that becomes a broadcast ACROSS hardware sub-tiles,
    so the downtiler inserts a RepeatStatic+Flatten adapter
    (`handle_implicit_broadcast_map_elementwise`). The adapter changes that
    path's stop-token nesting, and `pv = exp_term @ V` then zips an adapted
    operand against an unadapted V and dies with "BinaryMap received inputs
    with different stop tokens".

    The single-shot path is unaffected: its only broadcast is
    Div([1,head_dim], [1,1]), and head_dim=16 fits one sub-tile, so no adapter
    is ever inserted. Hence the default stays 32 for it."""
    from pathlib import Path

    seed = 5
    torch.manual_seed(seed)

    result_dict: ResultDict = {}
    result_dict["attention_metric"] = AttentionMetric()
    result_dict["moe_metric"] = MoeMetric()
    result_dict["tracked_by_sim"] = []

    step_graph: MultiDiGraph | None = None  # Will be set in the loop below

    # Resolve data file paths relative to this module's location
    _module_dir = Path(__file__).resolve().parent.parent

    # ====== Model config ======
    # model_config = Qwen30B()
    model_config: BaseModelConfig
    if model_name == "mixtral":
        model_config = SmallerMixtral8x7B() if is_small else Mixtral8x7B()
    elif model_name == "qwen":
        model_config = SmallerQwen30B() if is_small else Qwen30B()
    elif model_name == "qwen1_5b":
        model_config = model_config_override or (SmallerQwen1_5b() if is_small else Qwen1_5b())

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
    # maxN = 4096 * scale_seq  # 6464
    maxN = 8224
    # tile_seq_len now comes from the caller (default 32); see the docstring
    # for why the online-softmax path needs it <= the 16-wide hardware tile.
    cache_row_offset_tiled = maxN // tile_seq_len

    # ====== Input config ======
    # ELASTICY_BATCH shrinks the batch without touching anything structural.
    # For [T1]: the full model deadlocks and the small one does not, and the one
    # *kind* difference between them is the Scan context count -- head_dim=16
    # gives an O state of [1,16] = 1 context, head_dim=128 gives [1,128] = 8, so
    # only the full model exercises multi-sub-tile Scan folding
    # (`adapt_scan_fold_operand`). Running the full model at a small batch keeps
    # the 8 contexts while making the run cheap, which turns a ~20 min
    # big-layer cycle into a debuggable loop. par_factor is 1, so any batch
    # divides cleanly.
    actual_batch_size = int(os.environ.get("ELASTICY_BATCH", 32))
    batch = 64
    par_factor = 1
    input_tensor = torch.randn(actual_batch_size, model_config.hidden_dim)  # [B, HID]
    q_proj = torch.randn(
        model_config.hidden_dim, model_config.num_heads * model_config.head_dim
    )
    k_proj = torch.randn(
        model_config.hidden_dim, model_config.num_kv_heads * model_config.head_dim
    )
    v_proj = torch.randn(
        model_config.hidden_dim, model_config.num_kv_heads * model_config.head_dim
    )
    cos = torch.randn(actual_batch_size, 1, model_config.head_dim)
    sin = torch.randn(actual_batch_size, 1, model_config.head_dim)
    # cos, sin

    # ====== Tile config ======
    tile_b = actual_batch_size // par_factor  # during QKV generation
    hidden_dim_tile = 64

    # ====== Data Creation ======
    k_cache = torch.zeros(
        actual_batch_size, maxN, model_config.num_kv_heads, model_config.head_dim
    )
    v_cache = torch.zeros(
        actual_batch_size, maxN, model_config.num_kv_heads, model_config.head_dim
    )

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
            # {"start": 1, "end": 64, "stdev": 1034},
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
        "custom": [
            {"start": 1, "end": 64, "stdev": 1034},
        ],
    }

    # ---- Time multiplexing config ----
    n_par_region = 32  # 64
    round_N = 8
    tile_F = 48

    expert_per_region = model_config.n_routed_experts // n_par_region

    base_flops = 1024  # unit flop for 128 case (no time sharing)
    flops_for_weighted_sum = 1024  # fixed among sweep

    sim_config["gate_compute_bw"] = base_flops
    sim_config["up_compute_bw"] = base_flops
    sim_config["act_fn_compute_bw"] = base_flops
    sim_config["mult_compute_bw"] = base_flops
    sim_config["down_compute_bw"] = base_flops
    sim_config["weight_scale_compute_bw"] = flops_for_weighted_sum
    sim_config["accum_compute_bw"] = flops_for_weighted_sum

    # Set compute bw accordingly (reference test_qwen_sweep_dyn_tile.py::run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile)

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
    elif model_name == "qwen1_5b" and batch == 64:
        iter = 32
        layer = 12

    expert_indices = None
    if model_name != "qwen1_5b":
        expert_selection_file = _module_dir / f"dyn_tiling/expert_routing/{model_name}_b{batch}/iter_{iter:03d}_layer_{layer:03d}.npz"
        expert_indices_npz = np.load(str(expert_selection_file))
        expert_indices = torch.from_numpy(
            expert_indices_npz["data"]
        )  # [B, n_activated_experts]
        expert_indices = expert_indices[:actual_batch_size]

    else:
        from end_to_end.attention.data_gen import (
            generate_k_hot_select,
            k_hot_to_indices,
        )

        nums = [0] * 30 + [3] * 23 + [4] + [5] * 2 + [10] + [11] + [12] * 2
        assert sum(nums) == actual_batch_size * model_config.n_activated_experts, (
            f"sum(nums)={sum(nums)} must equal actual_batch_size*model_config.n_activated_experts="
            f"{actual_batch_size * model_config.n_activated_experts}"
        )
        assert len(nums) == model_config.n_routed_experts, (
            f"len(nums)={len(nums)} must equal model_config.n_routed_experts="
            f"{model_config.n_routed_experts}"
        )

        a = generate_k_hot_select(
            actual_batch_size, nums, model_config.n_activated_experts
        )
        expert_indices = k_hot_to_indices(a, model_config.n_activated_experts)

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
        torch.randn(actual_batch_size, model_config.n_activated_experts), dim=-1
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
            result_dict["batch"] = actual_batch_size
            result_dict["attention_spec"] = AttentionSpec(
                stdev=batch_spec["stdev"],
                start=batch_spec["start"],
                end=batch_spec["end"],
            )

            assert (
                batch == batch_spec["end"] - batch_spec["start"] + 1
            ), "Batch must be equal to high - low + 1"

            trace_file = _module_dir / f"dynamic_par/azure_trace/b{batch}/conv_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.npy"
            raw_np_arr = np.load(str(trace_file))
            np_arr_int = raw_np_arr.astype(np.int64)
            num_token_list = np_arr_int.tolist()
            num_token_list = [x * scale_seq for x in num_token_list]
            num_token_list = num_token_list[:actual_batch_size]

            print(f"num_token_list: {num_token_list}")

            # [T1 experiment] ELASTICY_MAX_TOKENS caps sequence length so that a
            # folded rank-2 group fits in a PMU. The full model's O state is
            # [1,128] = 8 hardware sub-tiles, so a group spans n_tiles*8 tiles;
            # at the observed max of 128 tiles that is 1024, which is exactly
            # where three PMUs sit wedged with sets_free=0 while the working
            # small layer never exceeds 384. Capping tokens at 2047 gives
            # n_tiles <= 64, i.e. groups of <= 512 tiles. Capping the token
            # count (not seq_len_tiled) keeps `offset` consistent.
            if os.environ.get("ELASTICY_MAX_TOKENS"):
                _cap = int(os.environ["ELASTICY_MAX_TOKENS"])
                num_token_list = [min(x, _cap) for x in num_token_list]
                print(f"[cap] num_tokens clamped to <= {_cap}; max tiles now "
                      f"{(max(num_token_list) + 1 + tile_seq_len - 1) // tile_seq_len}")

            seq_len_tiled = torch.tensor(
                [(x + 1 + tile_seq_len - 1) // tile_seq_len for x in num_token_list]
            )

            # [T1 experiment] Pad every request to the same KV-tile count, so
            # that all concurrently-active Scan contexts agree on the trip count
            # (`Select` shares `rg_step`/`rg_mx` across them; Select.bsv:418
            # errors when they disagree). head_dim=16 gives ONE context and is
            # safe ragged; head_dim=128 gives EIGHT and is not.
            if os.environ.get("PAD_UNIFORM_SEQ_LEN"):
                _m = int(seq_len_tiled.max())
                seq_len_tiled = torch.full_like(seq_len_tiled, _m)
                print(f"[pad] seq_len_tiled -> uniform {_m} for all {len(num_token_list)} requests")

            offset = torch.tensor([x % tile_seq_len for x in num_token_list])

            # ====== Initialize KV cache ======
            # k_cache: [batch, maxN, num_kv_heads, head_dim]
            # v_cache: [batch, maxN, num_kv_heads, head_dim]
            for i in range(actual_batch_size):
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
                    group_id=INPUT_LAYERNORM,
                )
                for i in range(par_factor)
            ]

            ############ Start building the graph ############
            step_graph = MultiDiGraph()

            # [Layer Norm (RMS Norm)]
            # [B,HID] => [B,HID]
            # input:  par_factor x [1,1,1] (tile: [tile_b,HID])
            # output: par_factor x [1,1,1] (tile: [tile_b,HID])
            input_layer_norm = rms_norm(
                step_graph,
                par_inputs,
                model_config,
                sim_config,
                group_id=INPUT_LAYERNORM,
            )

            # [QKV Gen]
            # [B,HID] => [B,N_HEAD,HEAD]
            # input:      par_factor x [1,1,1] (tile: [tile_b,HID])
            # output: (q) par_factor x [1,tile_b,1,1] (tile: [N_HEAD,HEAD])
            #         (k) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
            #         (v) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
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
                par_factor=par_factor,
                tile_b=tile_b,
                group_id_proj=QKV_PROJ,
                group_id_view=QKV_VIEW,
                group_id_rmsnorm=QKV_RMSNORM,
                group_id_rotate_half=QKV_ROTATE_HALF,
                group_id_rotary_combine=QKV_ROTARY_COMBINE,
            )

            # [QKV Gen => Attention]
            # [B,N_HEAD,HEAD] => [B,N_HEAD,HEAD]
            # input:  (q) par_factor x [1,tile_b,1,1] (tile: [N_HEAD,HEAD])
            #         (k) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
            #         (v) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
            # output: (q) 1 x [1,B,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, HEAD])
            #         (k) 1 x [1,B,N_KV_HEAD] (tile: [1, HEAD])
            #         (v) 1 x [1,B,N_KV_HEAD] (tile: [1, HEAD])
            merged_q, merged_k, merged_v = qkv_gen_attention(
                step_graph,
                q,
                k,
                v,
                model_config,
                tile_b=tile_b,
                par_factor=par_factor,
                group_id=QKV_GEN_ATTENTION,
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
            par_atten_output = build_static(
                step_graph=step_graph,
                model_config=model_config,
                query=merged_q,
                key=merged_k,
                value=merged_v,
                k_cache=k_cache.flatten(0, -2),  # [-1, head_dim]
                v_cache=v_cache.flatten(0, -2),  # [-1, head_dim]
                idx=torch.arange(actual_batch_size, dtype=torch.int64).to(torch.uint64),
                seq_len=seq_len_tiled.to(torch.uint64),
                offset=offset.to(torch.uint64),
                metadata_fifo_depth=sim_config["metadata_fifo_depth"],
                cache_write_back_fifo_depth=sim_config["cache_write_back_fifo_depth"],
                cache_row_offset_tiled=cache_row_offset_tiled,
                tile_N=tile_seq_len,
                compute_bw=sim_config["compute_bw"],
                mock_bf16=sim_config["mock_bf16"],
                par_dispatch=sim_config["par_dispatch"],
                channel_dict=sim_config["channel_dict"],
                group_id_load=BUILD_STATIC_LOAD,
                group_id_kcache=BUILD_STATIC_KCACHE,
                group_id_vcache=BUILD_STATIC_VCACHE,
                group_id_attn=BUILD_STATIC_ATTN,
                group_id_mask=BUILD_STATIC_MASK,
                group_id_meta=BUILD_STATIC_META,
                online_softmax=online_softmax,
            )

            # [Reshape & o_proj]
            # in:  1 x [B, num_kv_heads] (tile: [query_per_kvhead, D])
            # out: 1 x [par_factor] (tile: [tile_b, HID])
            o_proj = reshape_o_proj(
                step_graph,
                par_atten_output,
                model_config,
                sim_config,
                hidden_dim_tile,
                tile_b=tile_b,
                par_factor=par_factor,
                group_id=RESHAPE_O_PROJ,
            )

            # [Reorder input tiles before residual add]
            # in:  par_factor x [1,1,1] (tile: [tile_b,HID])
            # out: 1 x [par_factor] (tile: [tile_b,HID])
            if par_factor > 1:
                reordered_inputs = input_reassemble(
                    step_graph, par_inputs, model_config, sim_config
                )
            else:
                reordered_inputs = Flatten(
                    step_graph, par_inputs[0], 0, 2, group_id=RESIDUAL_ADD
                )  # [1, par_factor] (tile: [tile_b,HID])

            sim_config["channel_dict"][reordered_inputs.instance_id] = sim_config[
                "residual_fifo_depth"
            ]

            # [Residual Add]
            # in:  1x [par_factor] (tile: [tile_b,HID])
            # out: 1x [par_factor] (tile: [tile_b,HID])
            res_add_0_src = BinaryMap(
                graph=step_graph,
                in1=o_proj,
                in2=reordered_inputs,
                fn=map_fn.Add(),
                write_back_mu=False,
                compute_bw=sim_config["compute_bw"]["exp"],
                group_id=RESIDUAL_ADD,
            )

            # res_add_0 = (Broadcast(step_graph, res_add_0_src, 1), 0)
            # sim_config["channel_dict"][res_add_0[0].instance_id] = sim_config[
            #     "residual_fifo_depth"
            # ]

            # [RMS Norm]
            # in:  1 x [par_factor] (tile: [tile_b,HID])
            # out: 1 x [par_factor] (tile: [tile_b,HID])
            post_attention_layer_norm = rms_norm(
                step_graph,
                [res_add_0_src],
                model_config,
                sim_config,
                group_id=POST_ATTENTION_LAYERNORM,
            )[0]

            _ = OffChipStore(
                step_graph,
                Reshape(
                    step_graph,
                    Reshape(
                        step_graph,
                        post_attention_layer_norm,
                        par_factor,
                        0,
                        False,
                        group_id=POST_ATTENTION_LAYERNORM,
                    ),
                    1,
                    1,
                    True,
                    group_id=POST_ATTENTION_LAYERNORM,
                ),
                4,
                group_id=POST_ATTENTION_LAYERNORM,
            )
            # _ = PrinterContext(step_graph, res_add_0)

            """
            # [RMS Norm => MoE]
            # in:  [par_factor] (tile: [tile_b,HID])
            # out: [B] (tile: [1,HID])
            #   => [1,B] (tile: [1,HID])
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

            # input1 (prepare_moe): [1,B] (tile: [1,HID])
            # input2 (res_add_0):   [par_factor] (tile: [tile_b,HID])
            # output: [1,B] (tile: [1,HID])
            moe_output = build_and_calculate_dyn_moe_metric(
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
                round_N,
                tile_F,
                n_par_region,
                result_dict,
            )

            _ = ConsumerContext(
                graph=step_graph,
                input=moe_output,
            )

            """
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

            OUTPUT_FILENAME = "qkv_gen_attention"
            save_graph_format(
                step_graph,
                OUTPUT_FILENAME,
                ["svg", "dot"],
            )

            # serialize(step_graph, "graph.pb", False)
            simulate_rust = "timing"

            hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
            if online_softmax:
                # step_perf cannot execute a Scan: its proto_driver has no
                # OpType::Scan arm and there is no scan/select/take_last
                # operator, so run_graph panics with "not yet implemented" the
                # moment it meets the cascade. OpType::Scan exists there only in
                # trace/graph_export.rs (tracing, not execution).
                #
                # Nothing downstream needs this call -- run_flow's -c stage
                # serializes the returned graph itself, and the hwsim PnR and
                # Bluesim stages read the .pb. It only populates
                # result_dict["cycles"], which is a step_perf estimate, so it is
                # reported as unavailable rather than faked.
                print(
                    "[dynamic_combined_elasticy] skipping step_perf simulate(): "
                    "online-softmax graphs contain Scan, which step_perf does "
                    "not implement"
                )
                result_dict["cycles"] = None
            else:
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
                result_dict["cycles"] = cycles

    if step_graph is None:
        raise RuntimeError("No graph was built during run_dynamic_layer")
    return step_graph, result_dict


def test_dynamic_models_qwen():
    now = datetime.now(timezone.utc)
    print(f"Start dynamic tile: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    # _, result_dict = run_dynamic_layer(model_name="qwen", is_small=True)

    # _, result_dict = run_dynamic_layer(model_name="qwen", scale_seq=1, is_small=True)

    _, result_dict = run_dynamic_layer(model_name="qwen1_5b", scale_seq=1, is_small=False)

    # add_sim_tracked(result_dict)

    # data_dict = {
    #     "model_name": result_dict["model_name"],
    #     "batch": result_dict["batch"],
    #     "stdev": result_dict["attention_spec"]["stdev"],
    #     "start": result_dict["attention_spec"]["start"],
    #     "end": result_dict["attention_spec"]["end"],
    #     "cycles": result_dict["cycles"],
    #     "flops": result_dict["attention_metric"]["flops"]
    #     + result_dict["moe_metric"]["flops"],
    #     "on_chip_mem_byte": result_dict["attention_metric"]["on_chip_mem_byte"]
    #     + result_dict["moe_metric"]["on_chip_mem_byte"],
    #     "off_chip_traffic_byte": result_dict["attention_metric"][
    #         "off_chip_traffic_byte"
    #     ]
    #     + result_dict["moe_metric"]["off_chip_traffic_byte"],
    #     "allocated_flops": result_dict["attention_metric"]["allocated_flops"]
    #     + result_dict["moe_metric"]["allocated_flops"],
    # }

    # print(data_dict)

    # Write single row
    # with open(
    #     f'./end_to_end/reproduce_paper/dynamic_{result_dict["model_name"]}.csv',
    #     "w",
    #     newline="",
    # ) as csvfile:
    #     writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
    #     writer.writeheader()
    #     writer.writerow(data_dict)


def test_dynamic_models_mixtral():
    now = datetime.now(timezone.utc)
    print(f"Start dynamic tile: {now.strftime('%Y-%m-%d %H:%M:%S %Z')}")

    # _, result_dict = run_dynamic_layer(model_name="mixtral", is_small=True)
    _, result_dict = run_dynamic_layer(model_name="mixtral", scale_seq=1, is_small=False)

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
        f'./end_to_end/reproduce_paper/dynamic_{result_dict["model_name"]}.csv',
        "w",
        newline="",
    ) as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=data_dict.keys())
        writer.writeheader()
        writer.writerow(data_dict)
