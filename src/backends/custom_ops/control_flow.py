import time
from typing import List, Tuple

import torch
from torch.fx import GraphModule
from torch.fx.passes.graph_drawer import FxGraphDrawer
from torch._functorch.aot_autograd import make_boxed_func
from torch._decomp import core_aten_decompositions
from functorch.compile import aot_module_simplified

import pydot


@torch.library.custom_op("step_custom_lib::partition_moe", mutates_args={})
def partition_moe(
    hidden_states: torch.Tensor,  # Shape: (batch_size * seq_length, hidden_size)
    routing_weights: torch.Tensor,  # Shape: (batch_size * seq_length, self.top_k)
    selected_experts: torch.Tensor,  # Shape: (batch_size * seq_length, self.top_k)
    num_experts: int,
) -> List[torch.Tensor]:
    print("partition_op called!")

    hidden_dim = hidden_states.shape[-1]
    expert_mask = torch.nn.functional.one_hot(
        selected_experts, num_classes=num_experts
    ).permute(2, 1, 0)
    output_feature = []
    output_routing = []
    for expert_idx in range(num_experts):
        idx, top_x = torch.where(expert_mask[expert_idx])
        current_state = hidden_states[None, top_x].reshape(-1, hidden_dim)
        output_feature.append(current_state)
        current_routing = routing_weights[top_x, idx, None]
        output_routing.append(current_routing)
    output = output_feature + output_routing
    return output


@partition_moe.register_fake
def partition_moe_meta(
    hidden_states: torch.Tensor,  # Shape: (batch_size * seq_length, hidden_size)
    routing_weights: torch.Tensor,  # Shape: (batch_size * seq_length, top_k)
    selected_experts: torch.Tensor,  # Shape: (batch_size * seq_length, top_k)
    num_experts: int,
):
    """
    Shape expectation:
    hidden_states: (batch_size * seq_length, hidden_size)
    routing_weights: (batch_size * seq_length, top_k)
    selected_experts: (batch_size * seq_length, top_k)
    """
    # # Get the necessary dimensions from input tensors
    # batch_seq = hidden_states.shape[0]
    # hidden_dim = hidden_states.shape[1]
    # top_k = routing_weights.shape[1]

    # # Since we can't determine exact sizes without executing torch.where,
    # # we need to estimate the maximum possible size for each expert
    # # In the worst case, an expert might receive all tokens

    # signal_shape = batch_seq

    # # Create fake tensors for each output
    # output_fake_tensors = []

    # # For each expert, create a fake tensor for its hidden states
    # for i in range(num_experts):
    #     # Expert feature outputs (with proper shape)
    #     output_fake_tensors.append(
    #         torch.empty(
    #             (signal_shape * (i + 2), hidden_dim),
    #             dtype=hidden_states.dtype,
    #             device=hidden_states.device,
    #         )
    #     )

    # # For each expert, create a fake tensor for its routing weights
    # for i in range(num_experts):
    #     # Expert routing weight outputs
    #     output_fake_tensors.append(
    #         torch.empty(
    #             (signal_shape * (i + 2), 1),
    #             dtype=routing_weights.dtype,
    #             device=routing_weights.device,
    #         )
    #     )

    # return output_fake_tensors
    print("partition_op called!")

    hidden_dim = hidden_states.shape[-1]
    expert_mask = torch.nn.functional.one_hot(
        selected_experts, num_classes=num_experts
    ).permute(2, 1, 0)
    output_feature = []
    output_routing = []
    for expert_idx in range(num_experts):
        idx, top_x = torch.where(expert_mask[expert_idx])
        current_state = hidden_states[None, top_x].reshape(-1, hidden_dim)
        output_feature.append(current_state)
        current_routing = routing_weights[top_x, idx, None]
        output_routing.append(current_routing)
    output = output_feature + output_routing
    return output


@torch.library.custom_op("step_custom_lib::merge_moe", mutates_args={})
def merge_moe(
    expert_outputs: List[torch.Tensor],
    selected_experts: torch.Tensor,  # Shape: (batch_size * seq_length, 2)
    num_experts: int,
) -> torch.Tensor:
    print("reassemble_op called!")
    expert_mask = torch.nn.functional.one_hot(
        selected_experts, num_classes=num_experts
    ).permute(2, 1, 0)
    final_hidden_states = torch.zeros(
        (selected_experts.shape[0], expert_outputs[0].shape[1]),
        dtype=expert_outputs[0].dtype,
    )
    for expert_idx in range(num_experts):
        _, top_x = torch.where(expert_mask[expert_idx])
        final_hidden_states.index_add_(0, top_x, expert_outputs[expert_idx])
    return final_hidden_states


@merge_moe.register_fake
def merge_moe_meta(expert_outputs, selected_experts, num_experts):
    # Returns an empty tensor with the same shape as the expected output
    return torch.empty(
        (selected_experts.shape[0], expert_outputs[0].shape[1]),
        dtype=expert_outputs[0].dtype,
    )
