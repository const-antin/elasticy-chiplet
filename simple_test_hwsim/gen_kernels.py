from dataclasses import dataclass
import numpy as np
import torch
import csv
import time
from networkx import MultiDiGraph

from dyn_tiling.test_weight_stationary_hwsim_gemm import run_ws_tile_mn_mk
from dyn_tiling.test_weight_stationary_hwsim_gemm_dyn_tile import (
    run_ws_tile_mn_mk_dyn_tile,
)
from dyn_tiling.test_weight_stationary_hwsim_gemm_revet import run_ws_tile_mn_mk_revet
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.ops import (
    DynOffChipStore,
    FlatPartition,
    LinearOffChipLoad,
    RepeatStatic,
    BinaryMap,
    OffChipStore,
    Reshape,
    Flatten,
    ReshapePadStream,
)
from step_py.functions import map_fn
from step_py.utility_ops import SelectGen
from utils.draw_graph import save_graph_format
from utils.gold_checking import check_gold_tensor
from utils.moe import topk_to_multihot


def test_gemm_tile():
    mock_bf16 = False

    M, K, N = 64, 128, 256

    input_tensor = torch.randn(M, K)
    liner = torch.nn.Linear(K, N, bias=False)
    weight_tensor = liner.weight.T.detach().clone().contiguous()  # [K, N]
    gold = liner(input_tensor).detach().clone().contiguous()

    tile_m = 16
    tile_k = K
    tile_n = 32

    step_graph = MultiDiGraph()

    # output sream: [1, M // tile_m, 1] (tile shape: [tile_m, tile_k])
    load_input = LinearOffChipLoad(
        underlying=input_tensor,
        stride=(K // tile_k, 1),
        out_shape_tiled=(M // tile_m, K // tile_k),
        tile_row=tile_m,
        tile_col=tile_k,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # input stream: [1, M // tile_m, 1, N // tile_n] (tile shape: [tile_m, tile_k])
    repeated_input = RepeatStatic(
        step_graph,
        load_input,
        repeat_factor=N // tile_n,
    )

    # input stream: [1, M // tile_m, 1, N // tile_n] (tile shape: [tile_m, tile_k])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_k])
    formatted_inut = Flatten(
        step_graph,
        repeated_input,
        min_rank=0,
        max_rank=1,
    )

    # output stream: [1, M // tile_m, N // tile_n, 1] (tile shape: [tile_k, tile_n])
    load_weight = LinearOffChipLoad(
        underlying=weight_tensor,
        stride=(0, 1, N // tile_n),
        out_shape_tiled=(
            M // tile_m,
            N // tile_n,
            K // tile_k,
        ),
        tile_row=tile_k,
        tile_col=tile_n,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # input stream: [1, M // tile_m, N // tile_n, 1] (tile shape: [tile_k, tile_n])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_k, tile_n])
    formatted_weight = Flatten(
        step_graph,
        load_weight,
        min_rank=0,
        max_rank=1,
    )

    # input stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_k])
    #               [1, M // tile_m, N // tile_n] (tile shape: [tile_k, tile_n])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_n])
    gemm = BinaryMap(
        step_graph,
        formatted_inut,
        formatted_weight,
        map_fn.Matmul(),
        True,
        compute_bw=1024,
    )

    output_stream = OffChipStore(
        step_graph,
        gemm,
        par_dispatch=4,
    )

    infer_broadcast(step_graph)

    save_graph_format(step_graph, "simple_kernel_gemm", ["png"])

    functional_sim = True

    # serialize(step_graph, "/home/ginasohn/step_tl/graph.pb", functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        HBMConfig(64, 32, 2, 2, 1, 14),
        SimConfig(
            channel_depth=None,
            functional_sim=functional_sim,
            mock_bf16=mock_bf16,
        ),
        "/home/ginasohn/step_tl/graph.pb",
    )

    if functional_sim:
        check_gold_tensor(output_stream.store_file_name, gold)


import torch
from typing import List, Optional
import torch.nn.functional as F
import random


def topk_to_multihot(
    topk_indices: torch.Tensor,  # [B*N, active_experts]
    num_experts: int,
) -> torch.Tensor:
    """
    vector of indices of selected expert => multihot vector

    (e.g., [1,2,5] => [0,1,1,0,0,1])

    [B*N, active_experts] => [B*N, num_experts]
    """
    # pylint: disable=not-callable
    one_hot_selection = F.one_hot(
        topk_indices, num_classes=num_experts
    )  # [B*N, active_experts, num_experts]
    return one_hot_selection.sum(dim=-2)  # [B*N, num_experts]


def topk_to_onehot(
    topk_indices: torch.Tensor,  # [B*N, active_experts]
    num_experts: int,
) -> torch.Tensor:
    """
    vector of indices of selected expert => one-hot vector

    (e.g., [1,2,5] => [[1,0,0,0,0,0],[0,1,0,0,0,0],[0,0,0,0,0,1]])

    [B*N, active_experts] => [B*N, active_experts, num_experts]
    """
    # pylint: disable=not-callable
    one_hot_selection = F.one_hot(
        topk_indices, num_classes=num_experts
    )  # [B*N, active_experts, num_experts]
    return one_hot_selection  # [B*N, active_experts, num_experts]


def expert_distribution_from_topk(
    topk_indices: torch.Tensor,  # [B*N, active_experts]
    num_experts: int,
) -> List[int]:
    """
    [B*N, active_experts] => [num_experts]
    """
    return torch.bincount(topk_indices.flatten(), minlength=num_experts).tolist()


def moe_gold_calc(
    input_tensor: torch.Tensor,
    expert_indices: torch.Tensor,
    expert_weights: Optional[torch.Tensor],
    linear_gate_list: List[torch.nn.Linear],
    linear_up_list: List[torch.nn.Linear],
    linear_down_list: List[torch.nn.Linear],
) -> torch.Tensor:
    """
    Args:
        input_tensor: Tensor of shape [B * N, dim]
        expert_indices: Tensor of shape [B* N, active_experts] with integer values [0, num_experts-1]
        expert_weights: Tensor of shape [B* N, active_experts]
        linear_gate_list: List of linear layers for gating
        linear_up_list: List of linear layers for up projection
        linear_down_list: List of linear layers for down projection
    Returns:
        Tensor of shape [B, N, MLP_HID]
    """
    num_experts = len(linear_gate_list)
    y = torch.zeros_like(input_tensor)
    counts = torch.bincount(expert_indices.flatten(), minlength=num_experts).tolist()
    for i in range(num_experts):
        if counts[i] == 0:
            continue
        idx, top = torch.where(expert_indices == i)
        expert_i = linear_down_list[i](
            F.silu(linear_gate_list[i](input_tensor[idx]))
            * linear_up_list[i](input_tensor[idx])
        )  # [B*N, dim]
        if expert_weights is not None:
            y[idx] += expert_i * expert_weights[idx, top, None]
        else:
            y[idx] += expert_i
    return y


def moe_linear_gold_calc_batched(
    input_tensor: torch.Tensor,
    expert_indices: torch.Tensor,
    expert_tensors: list[torch.Tensor],
):
    """
    Args:
        input_tensor: Tensor of shape [B, N, H]
        expert_indices: Tensor of shape [B, N] with integer values [0, EXPERT-1]
        expert_tensors: List of EXPERT tensors, each of shape [H, MLP_HID]

    Returns:
        Tensor of shape [B, N, MLP_HID]
    """
    shape = input_tensor.size()
    H = shape[-1]  # Last dimension is H
    MLP_HID = expert_tensors[0].shape[1]
    EXPERT = len(expert_tensors)

    # Stack all expert tensors into a single tensor [EXPERT, H, MLP_HID]
    stacked_experts = torch.stack(expert_tensors, dim=0)

    # Flatten the input and indices for easier indexing
    flat_input = input_tensor.view(-1, H)  # [B*N, H]
    flat_indices = expert_indices.view(-1)  # [B*N]

    # Use advanced indexing to select the right expert for each position
    selected_experts = stacked_experts[flat_indices]  # [B*N, H, MLP_HID]

    # Batch matrix multiplication: [B*N, 1, H] @ [B*N, H, MLP_HID] = [B*N, 1, MLP_HID]
    flat_input_expanded = flat_input.unsqueeze(1)  # [B*N, 1, H]
    result = torch.bmm(flat_input_expanded, selected_experts)  # [B*N, 1, MLP_HID]

    # Remove the extra dimension and reshape back
    result = result.squeeze(1)  # [B*N, MLP_HID]

    output = result.view(shape[:-1] + (MLP_HID,))  # [B, N, MLP_HID]

    return output


def test_partition():
    mock_bf16 = False

    # ======== Input configs ========
    B = 32
    HID = 512
    n_routed_experts = 8

    # ======== Select data generation ========
    iter = 8
    layer = 10
    expert_selection_file = f"/home/ginasohn/expert_routing/processed_mixtral/expr_per_layer/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]

    # ======== Input Tensor generation ========
    B = expert_indices.shape[0]
    torch.manual_seed(5)
    input_tensor = torch.randn(B, HID)

    # ======== Step Graph generation ========
    step_graph = MultiDiGraph()

    # output stream shape: [1, B] (tile: Multihot)
    load_control = SelectGen(
        is_multihot=True,
        tensor=topk_to_multihot(expert_indices, n_routed_experts),
        n=n_routed_experts,
    )

    # output stream shape: [1, B, 1] (tile: [1, HID])
    load_input = LinearOffChipLoad(
        underlying=input_tensor,
        stride=(1, 1),
        out_shape_tiled=(B, 1),
        tile_row=1,
        tile_col=HID,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # input stream shape: [1, B, 1] (tile: [1, HID])
    # output stream shape: [1, B] (tile: [1, HID])
    flattened_input = Flatten(
        step_graph,
        load_input,
        min_rank=0,
        max_rank=1,
    )

    # input data stream shape: [1, B] (tile: Multihot)
    # input select stream shape: [1, B] (tile: [1, HID])
    # output stream shape: [Dyn] x n_routed_experts (tile: [1, HID])
    partition = FlatPartition(
        step_graph,
        flattened_input,
        load_control,
        partition_rank=0,
        switch_cycles=[1] * n_routed_experts,
    )

    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(expert_indices.flatten(), minlength=n_routed_experts)
    for i in range(n_routed_experts):
        # replace the stream shape based on the bincount to avoid using
        # dynoffchipstore (goal of this test is to test the partition)
        partition.stream_list[i].shape = (expert_counts[i],)

    for i in range(n_routed_experts):
        expert_store = OffChipStore(
            step_graph,
            (partition, i),
            par_dispatch=4,
            store_file_name=f"expert_{i}",
        )

    infer_broadcast(step_graph)

    save_graph_format(step_graph, "partition", ["png"])

    functional_sim = True

    # serialize(step_graph, "/home/ginasohn/step_tl/graph.pb", functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        HBMConfig(64, 32, 2, 2, 1, 14),
        SimConfig(
            channel_depth=None,
            functional_sim=functional_sim,
            mock_bf16=mock_bf16,
        ),
        "/home/ginasohn/step_tl/graph.pb",
    )


def test_reassemble():
    pass
