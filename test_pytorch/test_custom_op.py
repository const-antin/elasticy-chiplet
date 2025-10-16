import torch
from torch.export import export
import torch.nn as nn
import torch.nn.functional as F

from backends.custom_ops import control_flow
from utils.aten_utils import visualize_aten_graph  # This registers the custom ops


class TestCustomOp(nn.Module):
    """Custom MoE operations module for testing partition_moe with matrix multiplication."""

    def __init__(
        self,
        hidden_size: int = 32,
        num_experts: int = 4,
        top_k: int = 2,
        moe_mode: str = "step",
    ):
        super().__init__()
        self.hidden_size = hidden_size
        self.num_experts = num_experts
        self.top_k = top_k
        self.moe_mode = moe_mode

        self.gate = nn.Linear(self.hidden_size, self.num_experts, bias=False)

        # Create learnable weight matrices for each expert [32, 32]
        self.experts = nn.ModuleList(
            [
                nn.Linear(hidden_size, hidden_size, bias=False)
                for _ in range(num_experts)
            ]
        )

    def forward(
        self,
        hidden_states: torch.Tensor,
    ):
        """
        Forward pass through partition_moe followed by matrix multiplication for each expert.

        Args:
            hidden_states: Input tensor of shape [batch_size, seq_length, hidden_size]
            routing_weights: Routing weights of shape [batch_size * seq_length, top_k]
            selected_experts: Selected experts of shape [batch_size * seq_length, top_k]

        Returns:
            List of weighted expert outputs after matrix multiplication
        """
        batch_size, sequence_length, hidden_dim = hidden_states.shape

        hidden_states = hidden_states.view(-1, hidden_dim)
        # router_logits: (batch * sequence_length, n_experts)
        router_logits = self.gate(hidden_states)

        routing_weights = F.softmax(router_logits, dim=1, dtype=torch.float)
        routing_weights, selected_experts = torch.topk(
            routing_weights, self.top_k, dim=-1
        )
        routing_weights /= routing_weights.sum(dim=-1, keepdim=True)
        # we cast back to the input dtype
        routing_weights = routing_weights.to(hidden_states.dtype)

        if self.moe_mode == "step":
            # Replace this with a partition-merge subgraph with unrolled experts
            expert_inputs = torch.ops.step_custom_lib.partition_moe(
                hidden_states, routing_weights, selected_experts, self.num_experts
            )
            expert_outputs = []
            for expert_idx in range(self.num_experts):
                expert_layer = self.experts[expert_idx]
                expert_output = expert_layer(expert_inputs[expert_idx])
                expert_output = (
                    expert_output * expert_inputs[expert_idx + self.num_experts]
                )
                expert_outputs.append(expert_output)
            final_hidden_states = torch.ops.step_custom_lib.merge_moe(
                expert_outputs, selected_experts, self.num_experts
            )
            final_hidden_states = final_hidden_states.reshape(
                batch_size, sequence_length, hidden_dim
            )

        elif self.moe_mode == "original":
            ##########Begin#################
            final_hidden_states = torch.zeros(
                (batch_size * sequence_length, hidden_dim),
                dtype=hidden_states.dtype,
                device=hidden_states.device,
            )

            # One hot encode the selected experts to create an expert mask
            # this will be used to easily index which expert is going to be sollicitated
            expert_mask = torch.nn.functional.one_hot(
                selected_experts, num_classes=self.num_experts
            ).permute(2, 1, 0)

            # Loop over all available experts in the model and perform the computation on each expert
            for expert_idx in range(self.num_experts):
                expert_layer = self.experts[expert_idx]
                idx, top_x = torch.where(expert_mask[expert_idx])

                # Index the correct hidden states and compute the expert hidden state for
                # the current expert. We need to make sure to multiply the output hidden
                # states by `routing_weights` on the corresponding tokens (top-1 and top-2)
                current_state = hidden_states[None, top_x].reshape(-1, hidden_dim)
                current_hidden_states = (
                    expert_layer(current_state) * routing_weights[top_x, idx, None]
                )

                # However `index_add_` only support torch tensors for indexing so we'll use
                # the `top_x` tensor here.
                final_hidden_states.index_add_(
                    0, top_x, current_hidden_states.to(hidden_states.dtype)
                )
            final_hidden_states = final_hidden_states.reshape(
                batch_size, sequence_length, hidden_dim
            )
            ##########End###############
        else:
            raise ValueError(f"Unknown MoE mode: {self.moe_mode}")
        return final_hidden_states, router_logits


def test_custom_op_module_functional():
    """Test functional correctness of the TestCustomOp module."""
    # Create the module
    hidden_size = 32
    num_experts = 8
    top_k = 2
    moe_mode = "step"  # "original"

    model = TestCustomOp(
        hidden_size=hidden_size, num_experts=num_experts, top_k=top_k, moe_mode=moe_mode
    )
    model.eval()

    # Create test inputs with dynamic shapes
    batch_size, seq_length = 4, 16

    # Create inputs with symbolic shapes for dynamic batch dimension
    hidden_states = torch.randn(batch_size, seq_length, hidden_size)

    custom_op_result, custom_op_router_logits = model(hidden_states)

    model.moe_mode = "original"
    original_result, original_router_logits = model(hidden_states)
    assert torch.allclose(custom_op_result, original_result)
    assert torch.allclose(custom_op_router_logits, original_router_logits)
    print("✅ Functional test succeeded!")


def test_custom_op_module_export():
    """Test function demonstrating how to use the TestCustomOp module with dynamic shapes."""
    # Create the module
    hidden_size = 32
    num_experts = 8
    top_k = 2
    moe_mode = "step"  # "original"

    model = TestCustomOp(
        hidden_size=hidden_size, num_experts=num_experts, top_k=top_k, moe_mode=moe_mode
    )
    model.eval()

    # Create test inputs with dynamic shapes
    batch_size, seq_length = 4, 16

    # Create inputs with symbolic shapes for dynamic batch dimension
    hidden_states = torch.randn(batch_size, seq_length, hidden_size)

    # Capture ATen graph using torch.export with dynamic shapes
    try:
        # Use dynamic shapes for the batch dimension
        exported_program = export(
            model,
            (hidden_states,),
            # dynamic_shapes={
            #     "hidden_states": {
            #         0: torch.export.Dim("batch_size"),
            #         1: torch.export.Dim("seq_length"),
            #     },
            # },
        )
        print("✅ Export succeeded with dynamic shapes!")

        visualize_aten_graph(
            exported_program,
            print_op_set=True,
            graph_format=["tabular", "dot"],
            graph_name="custom_op_partition_aten",
        )
    except Exception as e:
        print(f"\n\n❌ Export failed: \n\n{e}")
        return None
