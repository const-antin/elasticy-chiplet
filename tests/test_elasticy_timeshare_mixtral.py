from dataclasses import dataclass
import numpy as np
import torch
import csv
import time

from dyn_tiling.test_weight_stationary_hwsim_gemm_dyn_tile import (
    run_ws_tile_mn_mk_dyn_tile,
)
from dyn_tiling.test_weight_stationary_hwsim_gemm_revet import run_ws_tile_mn_mk_revet
from timeshare_mem_bound.test_membound_qwen_sweep_dyn_tile import (
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile,
)
from timeshare_mem_bound.test_membound_qwen_sweep_revet import (
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet,
)

# from step_py.ops import *
# from step_py.functions import map_accum_fn, map_fn, init_fn, accum_fn
# from utils.gold_checking import check_gold_tensor
# from utils.draw_graph import save_graph_format
# from rewrite.broadcast import infer_broadcast
# from utils.moe import *


@dataclass
class SmallerMixtral:  # 8x scaled down version for each dimension
    n_routed_experts = 8
    n_activated_experts = 2
    dim = 512  # 4096/8
    moe_inter_dim = 1792  # 14336/8 (Can use tile size upto 256)


@dataclass
class TinyMixtral:  # 64x scaled down version for each dimension
    n_routed_experts = 8
    n_activated_experts = 2
    dim = 64  # 4096/64
    moe_inter_dim = 224  # 14336/64 (Can use tile size upto 32)


@dataclass
class Mixtral8x7b:
    n_routed_experts = 8
    n_activated_experts = 2
    dim = 4096
    moe_inter_dim = 14336  # https://huggingface.co/mistralai/Mixtral-8x7B-Instruct-v0.1/blob/main/config.json#L11


def test_gemm_revet_sweep():
    mock_bf16 = False
    par_dispatch = 4
    # ------------ Model Configuration ------------
    model_config = SmallerMixtral()
    # model_config = TinyMixtral()
    # model_config = Mixtral8x7b()

    tile_Ns = [32]  # For the batch dim (16 or 64)
    tile_Fs = [64]  # For the model_config.moe_inter_dim

    base_flops = 1024  # unit flop for 128 case (no time sharing)
    flops_for_weighted_sum = 1024  # fixed among sweep

    # ------------ Expert Indices ------------
    iter = 8
    layer = 10
    expert_selection_file = f"../expert_routing_data/processed_mixtral/expr_per_layer/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]

    print(f"expert_indices: \n{expert_indices}\n\n")

    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(
        expert_indices.flatten(), minlength=model_config.n_routed_experts
    )
    print(f"Expert counts: \n{expert_counts}\n\n")

    # ------------ Input generation -----------
    B = expert_indices.shape[0]
    print(f"batch size: \n{B}\n\n")

    # Set the random seed
    seed = 5
    torch.manual_seed(seed)

    input_tensor = torch.randn(B, model_config.dim)

    n_par_region = 1
    unit_flops = base_flops
    for tile_N in tile_Ns:
        for tile_F in tile_Fs:
            print(f"=============== Running for tile_N: {tile_N} ================")
            # ------------ Output file ------------
            # out_file = (
            #     f"../dyn_tiling/hwsim_mixtral_{model_config.dim}_"
            #     + f"{model_config.moe_inter_dim}_iter{iter:03d}_layer_{layer:03d}_"
            #     + f"n{tile_N}_f{tile_F}_revet_{time.strftime("%d%H%M%S")}.csv"
            # )

            # out_file = None

            (
                off_chip_traffic,
                on_chip_requirement,
                cycles,
                duration_s,
                per_expert_accum_unit_on_chip,
                expert_region_unit_on_chip,
                allocated_comp_flops,
            ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet(
                tile_N=tile_N,
                tile_F=tile_F,
                input_tensor=input_tensor,
                expert_indices=expert_indices,
                model_config=model_config,
                simulate_rust="timing",  # "full", "timing", "serialize", "hw_serialize"
                gold_check=False,
                save_graph=True,
                n_par_region=n_par_region,
                flops=unit_flops,
                flops_for_weighted_sum=flops_for_weighted_sum,
                par_dispatch=par_dispatch,
                mock_bf16=mock_bf16,
                # logging=f"expert_par_gemm_n{tile_N}_f{tile_F}",
            )


def test_gemm_dyn_tile():
    mock_bf16 = False
    par_dispatch = 4
    # ------------ Model Configuration ------------
    model_config = SmallerMixtral()
    # model_config = TinyMixtral()
    # model_config = Mixtral8x7b()

    # tile_Ns = [64]  # For the batch dim (64)
    round_N = 16
    tile_Fs = [64]  # For the model_config.moe_inter_dim

    base_flops = 1024  # unit flop for 128 case (no time sharing)
    flops_for_weighted_sum = 1024  # fixed among sweep

    # ------------ Expert Indices ------------
    iter = 8
    layer = 10
    expert_selection_file = f"../expert_routing_data/processed_mixtral/expr_per_layer/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]
    # tensor([[6, 2],
    #   [7, 4],...
    #   [3, 7],
    #   [0, 4]])

    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(
        expert_indices.flatten(), minlength=model_config.n_routed_experts
    )
    print(f"Expert counts: {expert_counts}")

    # ------------ Input generation -----------
    B = expert_indices.shape[0]

    # Set the random seed
    seed = 5
    torch.manual_seed(seed)

    input_tensor = torch.randn(B, model_config.dim)

    n_par_region = 1
    unit_flops = base_flops
    for tile_F in tile_Fs:
        results = []
        print(f"Dyn: Running for round_N: {round_N}")

        (
            off_chip_traffic,
            on_chip_requirement,
            cycles,
            duration_s,
            per_expert_accum_unit_on_chip,
            expert_region_unit_on_chip,
            allocated_comp_flops,
        ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile(
            round_N=round_N,
            tile_F=tile_F,
            input_tensor=input_tensor,
            expert_indices=expert_indices,
            model_config=model_config,
            simulate_rust="hw_serialize",
            gold_check=False,
            save_graph=True,
            n_par_region=n_par_region,
            flops=unit_flops,
            flops_for_weighted_sum=flops_for_weighted_sum,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
            # logging=f"expert_par_gemm_n{tile_N}_f{tile_F}",
        )
