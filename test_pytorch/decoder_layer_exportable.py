"""
Exportable version of Qwen3MoeDecoderLayer with exportable MoE block.

This module provides utilities to create exportable decoder layers by replacing
the data-dependent MoE block with an export-friendly version.
"""

import torch
import torch.nn as nn
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeDecoderLayer
from moe_wrapper_exportable import Qwen3MoeSparseMoeBlockExportable
import transformers.models.qwen3_moe.modeling_qwen3_moe as qwen3_module


def create_exportable_decoder_layer(config, layer_idx=0):
    """
    Create a Qwen3MoeDecoderLayer with the exportable MoE block.

    This uses monkey patching to temporarily replace the MoE block class
    during layer creation.

    Args:
        config: Qwen3MoeConfig object
        layer_idx: Layer index for the decoder layer

    Returns:
        Qwen3MoeDecoderLayer with exportable MoE block
    """
    # Save original class
    original_class = qwen3_module.Qwen3MoeSparseMoeBlock

    try:
        # Temporarily replace with exportable version
        qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable

        # Create decoder layer (will use exportable MoE)
        decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=layer_idx)

        return decoder_layer

    finally:
        # Restore original class
        qwen3_module.Qwen3MoeSparseMoeBlock = original_class


def replace_moe_in_decoder_layer(decoder_layer, config):
    """
    Replace the MoE block in an existing decoder layer with an exportable version.

    This copies weights from the original MoE block to the exportable version.

    Args:
        decoder_layer: Existing Qwen3MoeDecoderLayer instance
        config: Qwen3MoeConfig object

    Returns:
        The same decoder_layer with replaced MoE block
    """
    # Get the original MoE block
    original_moe = decoder_layer.mlp

    # Create exportable version and copy weights
    exportable_moe = Qwen3MoeSparseMoeBlockExportable.from_pretrained_moe_block(
        original_moe, config
    )

    # Replace in the decoder layer
    decoder_layer.mlp = exportable_moe

    return decoder_layer


class Qwen3MoeDecoderLayerExportable(nn.Module):
    """
    Fully exportable version of Qwen3MoeDecoderLayer.

    This is a wrapper that ensures the decoder layer always uses
    the exportable MoE block.
    """

    def __init__(self, config, layer_idx=0):
        super().__init__()
        self.decoder_layer = create_exportable_decoder_layer(config, layer_idx)

    def forward(self, hidden_states, attention_mask=None, position_ids=None, **kwargs):
        """Forward pass through the decoder layer."""
        return self.decoder_layer(
            hidden_states,
            attention_mask=attention_mask,
            position_ids=position_ids,
            **kwargs
        )

    @classmethod
    def from_pretrained_decoder_layer(cls, original_decoder_layer, config):
        """
        Create exportable version from an existing decoder layer.

        Args:
            original_decoder_layer: Original Qwen3MoeDecoderLayer
            config: Model configuration

        Returns:
            Qwen3MoeDecoderLayerExportable with copied weights
        """
        layer_idx = original_decoder_layer.self_attn.layer_idx
        exportable_layer = cls(config, layer_idx)

        # Copy all state dict
        exportable_layer.decoder_layer.load_state_dict(
            original_decoder_layer.state_dict(), strict=False
        )

        # Specifically handle the MoE block replacement
        replace_moe_in_decoder_layer(exportable_layer.decoder_layer, config)

        return exportable_layer


# Context manager for monkey patching
class UseExportableMoE:
    """
    Context manager to temporarily use exportable MoE blocks.

    Usage:
        with UseExportableMoE():
            # Any Qwen3MoeDecoderLayer created here will use exportable MoE
            decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
    """

    def __init__(self):
        self.original_class = None

    def __enter__(self):
        self.original_class = qwen3_module.Qwen3MoeSparseMoeBlock
        qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        qwen3_module.Qwen3MoeSparseMoeBlock = self.original_class
        return False
