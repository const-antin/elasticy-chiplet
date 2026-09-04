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
from end_to_end.conversion.static_par_input_reassemble import input_reassemble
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
RESHAPE_O_PROJ = 9
RESIDUAL_ADD = 10
POST_ATTENTION_LAYERNORM = 11
# Flash-decoding merge epilogue (only present when
# ELASTICY_FLASH_DECODE_CHUNKS > 1). Its own color: the attention phase is
# at the fabric's CU capacity, and the merge is a low-rate post-loop
# computation fed by the tiny per-chunk finals streams, so the phase
# boundary is cheap. Auto-split orders colors topologically, so the value
# only needs to be unique.
FLASH_DECODE_MERGE = 12
# Ragged-padding mask (GH#3 [T5]) metadata arithmetic. Its own color for the
# same reason FLASH_DECODE_MERGE has one: the attention color is AT the
# fabric's capacity (adding the mask chain to it overflows by one PMU --
# "phase 'color_8' needs 30 PMU tile(s) but only 29 available"), and
# `total_valid = (seq_len-1)*tile_N + (offset+1)` is PER-REQUEST, not
# per-step, so the phase boundary carries only batch x num_kv_heads tiles
# and is cheap. The per-STEP half of the predicate stays in the attention
# color, where it has to be to stay in lockstep with the KV stream.
# Tunable while diagnosing the mask deadlock: the separate color turns
# out to form a CYCLE with color 8 (attention feeds the per-request
# count in, the num_kv_heads re-expansion feeds it back out), so the
# color DAG contracts [8,13] into one bundle anyway -- and that changed
# bundle identity is what pushes color 9 out of attention's phase.
# ELASTICY_MASK_META_COLOR=8 collapses it back into the attention color.
RAGGED_MASK_META = int(os.environ.get("ELASTICY_MASK_META_COLOR", "13"))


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
        # [T1 bisection] Override head_dim only. head_dim sets the O-state width,
        # hence the Scan context count (ceil(1/16)*ceil(head_dim/16)) and the
        # KVRead fold: 16 -> 1 context / out_shape [0,2,1] (small layer, WORKS),
        # 128 -> 8 contexts / [0,2,8] (full layer, DEADLOCKS). The two graphs are
        # otherwise near-identical in op inventory (205 vs 200 ops, no op unique
        # to either), so the failure is parameter-driven -- this finds WHICH
        # value breaks it, on the small layer, with no recompile needed.
        if os.environ.get("ELASTICY_HEAD_DIM"):
            import dataclasses as _dc
            _hd = int(os.environ["ELASTICY_HEAD_DIM"])
            # hidden_dim MUST track num_heads*head_dim. SmallerQwen1_5b is
            # internally consistent (8 heads x 16 = 128 hidden); changing
            # head_dim alone yields a malformed tile and the downtiler panics
            # ("x dimension 8 is not a multiple of hardware tile size 16").
            # num_heads must be a multiple of the 16-wide hardware tile too.
            # SmallerQwen1_5b uses 8 heads, which only works because its
            # head_dim is EXACTLY 16 -- then no Retile_full_tile happens and
            # validate_tile_size is never reached. Any other head_dim triggers a
            # retile whose x dim is num_heads=8 and the downtiler panics. The
            # full model has 16 heads, which is why it compiles at head_dim=128.
            # So the bisection holds heads=16 and varies ONLY head_dim.
            # [T1] `head_dim` is NOT a one-variable knob: 16 -> 32 changes the
            # Scan context count (1 -> 2) AND hidden_dim (256 -> 512) and every
            # tile shape downstream. ELASTICY_NUM_HEADS separates them: holding
            # head_dim=16 (1 context) while doubling num_heads to 32 gives the
            # SAME hidden_dim=512 as head_dim=32/heads=16, so a deadlock there
            # indicts width/volume and a clean drain indicts the context count.
            _nh = int(os.environ.get("ELASTICY_NUM_HEADS", "16"))
            model_config = _dc.replace(model_config, num_heads=_nh, num_kv_heads=_nh)
            _hid = model_config.num_heads * _hd
            model_config = _dc.replace(model_config, head_dim=_hd,
                                       hidden_dim=_hid, dim=_hid)
            # [T2] `query_per_kvhead` is what sizes the SCAN STATE's ROW axis:
            # flashattn.py:583 does `rows = model_config.query_per_kvhead`, and
            # every Scan init is Zero((rows,1)) for m/l and Zero((rows,head_dim))
            # for O. So contexts = ceil(rows/16) * ceil(cols/16).
            #
            # The num_heads=num_kv_heads replace above does NOT update
            # query_per_kvhead, so it keeps its dataclass default (4 or 8) --
            # and ceil(4/16) = ceil(8/16) = 1, which is exactly why m and l sit
            # at ONE context in every config measured so far. head_dim only
            # widens O's COLUMN axis, so it can never give m/l contexts.
            #
            # ELASTICY_QUERY_PER_KVHEAD sets it directly (with num_kv_heads
            # derived to stay consistent), so rows >= 17 gives m AND l real
            # contexts for the first time. rows=32 -> all three scans at S=2.
            if os.environ.get("ELASTICY_QUERY_PER_KVHEAD"):
                _qpk = int(os.environ["ELASTICY_QUERY_PER_KVHEAD"])
                assert _nh % _qpk == 0, (
                    f"ELASTICY_QUERY_PER_KVHEAD={_qpk} must divide num_heads={_nh}"
                )
                model_config = _dc.replace(
                    model_config, query_per_kvhead=_qpk,
                    num_kv_heads=max(1, _nh // _qpk),
                )
            _rows = model_config.query_per_kvhead
            print(f"[bisect] head_dim={_hd} hidden_dim={_hid} "
                  f"heads={model_config.num_heads} contexts={max(1,(_hd+15)//16)} "
                  f"kv_heads={model_config.num_kv_heads} rows(query_per_kvhead)={_rows} "
                  f"-> scan contexts m/l={max(1,(_rows+15)//16)} "
                  f"O={max(1,(_rows+15)//16)*max(1,(_hd+15)//16)}")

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
    # ELASTICY_SCALE_SEQ multiplies every request's REAL token count, keeping the
    # ragged distribution's shape. That is the realistic way to run longer
    # examples: uniform lengths (ELASTICY_UNIFORM_TOKENS) are numerically tidier
    # -- divisible by C means zero padding -- but no real serving workload has
    # them, so they cannot be used to argue about bandwidth or utilization.
    #
    # `maxN` has to grow with it or the padded KV walk trips its own assert. The
    # baseline 8224 already sits just above scale 1's longest request
    # (128 tiles x 32 = 4096), so scale 2 (256 tiles = 8192) barely fits and
    # anything beyond needs the cache to scale. Keep the original relationship
    # (see the commented `maxN = 4096 * scale_seq`) with 8224 as the floor.
    scale_seq = scale_seq * int(os.environ.get("ELASTICY_SCALE_SEQ", "1"))
    maxN = max(8224, 4096 * scale_seq)
    # tile_seq_len now comes from the caller (default 32); see the docstring
    # for why the online-softmax path needs it <= the 16-wide hardware tile.
    cache_row_offset_tiled = maxN // tile_seq_len

    # ====== Input config ======
    # Batch is the OUTER axis of every phase-crossing stream: the boundary
    # barrier volume measures batch * num_heads * (head_dim/16) = batch *
    # hidden_dim/16 tiles, against a 1024-entry PMU. So batch trades directly
    # against placeability -- small model (hidden 128) tops out at batch 128,
    # intermediate (hidden 512) at batch 32. See CHECKLIST [T3].
    actual_batch_size = int(os.environ.get("ELASTICY_BATCH", "32"))
    batch = 64
    par_factor = 2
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

        # Expert-routing histogram: nums[e] = how many (token, slot) pairs land
        # on expert e, so it must sum to actual_batch_size * n_activated_experts
        # and have n_routed_experts entries. The literal below is the measured
        # distribution at batch 32. For any other batch, scale it proportionally
        # -- preserving the relative expert load, which is what makes the
        # routing realistic -- and push the rounding drift onto the largest
        # bins so the sum lands exactly.
        _base = [0] * 30 + [3] * 23 + [4] + [5] * 2 + [10] + [11] + [12] * 2
        _target = actual_batch_size * model_config.n_activated_experts
        if _target == sum(_base):
            nums = _base
        else:
            nums = [round(v * _target / sum(_base)) for v in _base]
            _drift = _target - sum(nums)
            _order = sorted(range(len(nums)), key=lambda i: -_base[i])
            _i = 0
            while _drift != 0:
                j = _order[_i % len(_order)]
                step = 1 if _drift > 0 else -1
                if nums[j] + step >= 0:
                    nums[j] += step
                    _drift -= step
                _i += 1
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

            # [T1] Uniform request lengths. A multi-context Scan REQUIRES every
            # concurrently-active context in a round to present the same trip
            # count (Select shares `rg_step`/`rg_mx` across contexts; see the
            # note in attention/flashattn.py and Select.bsv's own $display for
            # the disagreement). Ragged lengths are only safe at S == 1, so any
            # head_dim > 16 -- which is what makes S > 1 -- needs this.
            #
            # This changes the DATA, so on its own it does nothing in Bluesim:
            # elasticy synthesizes reader payloads (CompileLayer blanks
            # file_path_id), so the ctr values the fabric sees never come from
            # here. It matters because it makes the per-request KV tile count
            # genuinely constant, which is the precondition for feeding the
            # Scan a STATIC trip count -- and a static trip count must match
            # the number of KV tiles the data stream really delivers per
            # invocation, or Select waits forever on feedback that never comes.
            if os.environ.get("ELASTICY_UNIFORM_TOKENS"):
                _ut = int(os.environ["ELASTICY_UNIFORM_TOKENS"])
                num_token_list = [_ut] * actual_batch_size
                print(f"[uniform] all {actual_batch_size} requests -> {_ut} tokens "
                      f"(seq_len_tiled = {(_ut + 1 + tile_seq_len - 1) // tile_seq_len} "
                      f"tiles each, tile_seq_len={tile_seq_len})")

            print(f"num_token_list: {num_token_list}")

            seq_len_tiled = torch.tensor(
                [(x + 1 + tile_seq_len - 1) // tile_seq_len for x in num_token_list]
            )

            # [FLASH-DECODING] ELASTICY_FLASH_DECODE_CHUNKS=C splits each
            # request's KV walk into C independent online-softmax recurrences
            # (see _online_softmax_tail's chunk_factor docs). Stays fully
            # dynamic: lengths remain per-request ragged; each request's
            # KV-TILE count is merely padded up to a multiple of C so the
            # per-chunk trip count (seq_len_tiled / C) is exact. The pad
            # tiles read zero-initialized cache rows -- the same junk class
            # as the existing intra-tile ragged padding, neutralized by the
            # same masking predicate once GH#3/T5 lands. Requires the
            # online-softmax cascade (FA decode config).
            flash_decode_chunks = int(
                os.environ.get("ELASTICY_FLASH_DECODE_CHUNKS", "1")
            )
            chunk_ctr_tiled = None
            if flash_decode_chunks > 1:
                assert online_softmax, (
                    "ELASTICY_FLASH_DECODE_CHUNKS requires the online-softmax "
                    "(FA decode) config -- the single-shot softmax has no scans "
                    "to chunk"
                )
                _c = flash_decode_chunks
                seq_len_tiled = ((seq_len_tiled + _c - 1) // _c) * _c
                chunk_ctr_tiled = seq_len_tiled // _c
                assert int(seq_len_tiled.max()) * tile_seq_len <= maxN, (
                    f"padded KV walk ({int(seq_len_tiled.max())} tiles x "
                    f"{tile_seq_len}) exceeds the cache capacity maxN={maxN}"
                )
                print(
                    f"[flash-decode] C={_c}: per-request KV tiles padded to "
                    f"{seq_len_tiled.tolist()} (per-chunk trip counts "
                    f"{chunk_ctr_tiled.tolist()})"
                )

            offset = torch.tensor([x % tile_seq_len for x in num_token_list])

            # GH#3 [T5]: per-request count of VALID KV positions. The graph's
            # own convention is num_tokens+1 (seq_len_tiled is
            # ceil((num_tokens+1)/tile_N) and `offset` is the 0-based column of
            # the last real token), i.e. it counts the incoming token.
            #
            # Computed from `num_token_list` DIRECTLY, and deliberately not
            # from `seq_len_tiled`: at C>1 that tensor has already been
            # overwritten with its C-padded value a few lines above, so a
            # derived count would overshoot and the mask would clamp to
            # all-ones -- masking nothing, with no error anywhere.
            valid_tokens = torch.tensor([x + 1 for x in num_token_list])

            # Route 3 (ELASTICY_LMASK): count of padded-but-INVALID KV slots.
            # `seq_len_tiled` HAS already been C-padded at this point, which is
            # exactly right here (unlike for `valid_tokens`): the scans walk
            # every padded tile, so the polluted denominator picked up one
            # exp(-m) per walked-but-invalid slot. This therefore covers BOTH
            # the intra-tile ragged tail AND whole pad tiles in one number.
            n_invalid = seq_len_tiled * tile_seq_len - valid_tokens
            # CONTROL (ELASTICY_LMASK_ZERO=1): force n_invalid=0. The
            # correction must then be an exact no-op, so any difference from
            # the baseline is PLUMBING (misalignment / wrong pairing), not
            # arithmetic. Distinguishes the two without reading a single value.
            if os.environ.get("ELASTICY_LMASK_ZERO") == "1":
                n_invalid = torch.zeros_like(n_invalid)
            # ELASTICY_LMASK_CONST=k forces a uniform n_invalid, so the
            # correction's SIGN is testable independently of the real counts.
            # ELASTICY_LMASK_ONEHOT=i puts the whole correction on request i
            # alone. ALIGNMENT test: only request i's outputs may change. The
            # zero-control canNOT detect misalignment (0 subtracted from the
            # wrong place is still 0), which is why this exists separately.
            if os.environ.get("ELASTICY_LMASK_ONEHOT"):
                _i = int(os.environ["ELASTICY_LMASK_ONEHOT"])
                n_invalid = torch.zeros_like(n_invalid)
                n_invalid[_i] = 16
            if os.environ.get("ELASTICY_LMASK_CONST"):
                n_invalid = torch.full_like(
                    n_invalid, int(os.environ["ELASTICY_LMASK_CONST"])
                )
            assert (n_invalid >= 0).all(), f"negative n_invalid: {n_invalid}"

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
            # par_factor x [1,1,1] (tile: [tile_b, HID])
            #
            # The slice MUST be tile_b rows, not a hardcoded 16. The old literal
            # assumed batch 64 with par_factor 4, where tile_b == 64/4 == 16. At
            # today's batch 32 / par_factor 1, tile_b is 32, so a 16-row slice
            # gave `tensor_shape_tiled = 16 // 32 = 0` -- a zero-tile walk in the
            # emitted config, and the reason step_perf's functional_sim panicked
            # with `assertion left == right, left [0, 128] right [16, 128]` on
            # BOTH naive and FA. The perf/Bluesim path never noticed because it
            # does not read the .npy shape back.
            par_inputs = [
                OffChipLoad(
                    underlying=input_tensor[i * tile_b : (i + 1) * tile_b, :],  # [tile_b, HID]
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
                use_linear=True,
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
                # Only supplied when the mask is on: an unconsumed MetadataGen
                # is dead weight the packer still has to place.
                valid_tokens=(
                    valid_tokens.to(torch.uint64)
                    if os.environ.get("ELASTICY_RAGGED_MASK") == "1"
                    else None
                ),
                n_invalid=(
                    # uint64: step-perf's MetadataGen reads u64 only
                    # (memory/metadata_gen.rs:29 -- a float .npy panics with
                    # "cannot read type u64"). The F32*U64 multiply downstream
                    # IS supported: proto_driver has an (F32, U64, F32) arm.
                    n_invalid.to(torch.uint64)
                    if os.environ.get("ELASTICY_LMASK") == "1"
                    else None
                ),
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
                group_id_mask=RAGGED_MASK_META,
                online_softmax=online_softmax,
                chunk_factor=flash_decode_chunks,
                chunk_ctr=(
                    chunk_ctr_tiled.to(torch.uint64)
                    if chunk_ctr_tiled is not None
                    else None
                ),
                # ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0 puts the merge in
                # the ATTENTION group instead of its own phase. Its own phase
                # deadlocks the fabric: tiles are time-multiplexed by
                # order_index, so every merge unit sits one slot BEHIND an
                # attention unit on the same tile (verified 10/10), and those
                # attention units cannot report done until the merge drains
                # their finals -- a circular wait between the slot schedule
                # and the dataflow. A separate phase would need the WHOLE
                # finals volume buffered (invocations x C x 3 streams) so
                # attention could drain first, but the merge is a per-
                # invocation epilogue needing only C tiles in flight.
                group_id_merge=(
                    FLASH_DECODE_MERGE
                    if os.environ.get("ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE", "1") != "0"
                    else None
                ),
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
                use_linear=True,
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
