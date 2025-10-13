"""
Test exporting just the MoE block that's embedded in a decoder layer.
This verifies that the monkey patching approach works correctly.
"""

import torch
from torch.export import export
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeDecoderLayer
import transformers.models.qwen3_moe.modeling_qwen3_moe as qwen3_module
import sys
sys.path.insert(0, '/home/ginasohn/step_tl/test_pytorch')
from moe_wrapper_exportable import Qwen3MoeSparseMoeBlockExportable
from torch.fx.passes.graph_drawer import FxGraphDrawer
import time


def test_moe_block_from_decoder_layer():
    """
    Test that the MoE block inside a decoder layer can be exported.
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

    # Monkey patch to use exportable MoE
    original_class = qwen3_module.Qwen3MoeSparseMoeBlock
    qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable

    try:
        # Create decoder layer with exportable MoE
        decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
        decoder_layer.eval()

        print(f"✓ Created decoder layer")
        print(f"  MoE block type: {type(decoder_layer.mlp).__name__}")

        # Extract just the MoE block
        moe_block = decoder_layer.mlp

        # Prepare inputs
        batch_size, seq_length = 1, 1
        hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)

        print(f"\n===== Exporting MoE block from decoder layer =====")

        # Export just the MoE block
        exported_program = export(moe_block, (hidden_states,))

        print("✓ Export succeeded!")

        gm = exported_program.graph_module
        print("\n===== ATen Ops in MoE Block =====")
        aten_ops = set()
        for node in gm.graph.nodes:
            if node.op == "call_function":
                aten_ops.add(str(node.target))

        for op in sorted(aten_ops):
            print(op)

        print("======================================")
        print(f"Total ATen Ops: {len(aten_ops)}")

        # Print graph structure
        print("\n===== Graph Structure (Tabular) =====")
        gm.graph.print_tabular()

        # Save as PNG
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            output_file = f"moe_from_decoder_{timestamp}.png"

            with open(output_file, "wb") as file:
                file.write(FxGraphDrawer(gm, "moe").get_dot_graph().create_png())

            print(f"\n✓ Saved graph as {output_file}")
        except Exception as e:
            print(f"\n✗ Could not save PNG: {e}")

        # Verify it runs
        output = moe_block(hidden_states)
        if isinstance(output, tuple):
            output, router_logits = output
        print(f"\n✓ MoE block output shape: {output.shape}")

        return exported_program

    finally:
        # Restore original class
        qwen3_module.Qwen3MoeSparseMoeBlock = original_class
        print("\n✓ Restored original Qwen3MoeSparseMoeBlock class")


if __name__ == "__main__":
    test_moe_block_from_decoder_layer()
