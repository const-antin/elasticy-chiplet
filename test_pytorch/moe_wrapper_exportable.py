"""
Export-friendly wrapper for Qwen3MoeSparseMoeBlock that avoids data-dependent control flow.

The original implementation uses a data-dependent for loop over expert_hit indices.
This wrapper processes all experts unconditionally and masks out unused results.
"""

import torch
import torch.nn as nn
import torch.nn.functional as F
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeMLP


class Qwen3MoeSparseMoeBlockExportable(nn.Module):
    """
    Export-friendly version of Qwen3MoeSparseMoeBlock.

    Key difference: Instead of looping only over active experts (data-dependent),
    this version processes all experts and masks out unused computations.
    This makes it compatible with torch.export but may be less efficient.
    """

    def __init__(self, config):
        super().__init__()
        self.num_experts = config.num_experts
        self.top_k = config.num_experts_per_tok
        self.norm_topk_prob = config.norm_topk_prob

        # gating
        self.gate = nn.Linear(config.hidden_size, config.num_experts, bias=False)
        self.experts = nn.ModuleList(
            [Qwen3MoeMLP(config, intermediate_size=config.moe_intermediate_size)
             for _ in range(self.num_experts)]
        )

    def forward(self, hidden_states: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """
        Forward pass that avoids data-dependent control flow.

        Args:
            hidden_states: Input tensor of shape (batch_size, seq_length, hidden_dim)

        Returns:
            tuple: (final_hidden_states, router_logits)
        """
        batch_size, sequence_length, hidden_dim = hidden_states.shape
        hidden_states_flat = hidden_states.view(-1, hidden_dim)  # (B*S, H)

        # Router logits: (batch * sequence_length, n_experts)
        router_logits = self.gate(hidden_states_flat)

        # Compute routing weights and select top-k experts
        routing_weights = F.softmax(router_logits, dim=1, dtype=torch.float)
        routing_weights, selected_experts = torch.topk(routing_weights, self.top_k, dim=-1)

        if self.norm_topk_prob:
            routing_weights /= routing_weights.sum(dim=-1, keepdim=True)

        routing_weights = routing_weights.to(hidden_states.dtype)

        # Initialize output
        final_hidden_states = torch.zeros_like(hidden_states_flat)

        # One-hot encode selected experts: (B*S, top_k, num_experts)
        expert_mask = F.one_hot(selected_experts, num_classes=self.num_experts)
        expert_mask = expert_mask.float()  # (B*S, top_k, num_experts)

        # Process each expert (unconditionally - this is export-friendly)
        for expert_idx in range(self.num_experts):
            # Get mask for this expert: which tokens use this expert
            # expert_mask[:, :, expert_idx] has shape (B*S, top_k)
            # A token uses this expert if any of its top_k choices is expert_idx
            token_expert_mask = expert_mask[:, :, expert_idx]  # (B*S, top_k)
            token_uses_expert = token_expert_mask.sum(dim=1) > 0  # (B*S,)

            # Get the expert's output for ALL tokens (we'll mask later)
            expert_layer = self.experts[expert_idx]
            expert_output = expert_layer(hidden_states_flat)  # (B*S, H)

            # For each token, find which top_k position (0 or 1) corresponds to this expert
            # and apply the corresponding routing weight
            weighted_output = torch.zeros_like(expert_output)

            for k in range(self.top_k):
                # Mask for tokens where expert_idx is the k-th choice
                is_kth_choice = selected_experts[:, k] == expert_idx  # (B*S,)
                weight = routing_weights[:, k]  # (B*S,)

                # Apply weight and mask
                weighted_output += torch.where(
                    is_kth_choice.unsqueeze(-1),
                    expert_output * weight.unsqueeze(-1),
                    torch.zeros_like(expert_output)
                )

            # Add to final output
            final_hidden_states += weighted_output

        final_hidden_states = final_hidden_states.reshape(batch_size, sequence_length, hidden_dim)
        return final_hidden_states, router_logits

    @classmethod
    def from_pretrained_moe_block(cls, original_block, config):
        """
        Create an exportable version from an existing Qwen3MoeSparseMoeBlock.

        Args:
            original_block: Original Qwen3MoeSparseMoeBlock instance
            config: Model configuration

        Returns:
            Qwen3MoeSparseMoeBlockExportable with copied weights
        """
        exportable_block = cls(config)

        # Copy weights from original
        exportable_block.gate.weight.data = original_block.gate.weight.data.clone()

        for i, expert in enumerate(original_block.experts):
            exportable_block.experts[i].gate_proj.weight.data = expert.gate_proj.weight.data.clone()
            exportable_block.experts[i].up_proj.weight.data = expert.up_proj.weight.data.clone()
            exportable_block.experts[i].down_proj.weight.data = expert.down_proj.weight.data.clone()

        return exportable_block
