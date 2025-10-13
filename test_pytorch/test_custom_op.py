import torch
from transformers import (
    AutoConfig,
    AutoTokenizer,
    Qwen3MoeForCausalLM,
)

from transformers.models.qwen3_moe.modeling_qwen3_moe import (
    Qwen3MoeDecoderLayer,
    Qwen3MoeSparseMoeBlock,
    Qwen3MoeMLP,
)
from torch.export import export
from torch.fx.passes.graph_drawer import FxGraphDrawer
import time

# Import the exportable wrapper
import sys

sys.path.insert(0, "/home/ginasohn/step_tl/test_pytorch")
from moe_wrapper_exportable import Qwen3MoeSparseMoeBlockExportable


def test_qwen3_aten_exportable():
    """
    This test uses an export-friendly wrapper that avoids data-dependent control flow.
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

    # Create original MoE block
    original_moe_block = Qwen3MoeSparseMoeBlock(config)
    original_moe_block.eval()

    # Create exportable version with copied weights
    moe_block = Qwen3MoeSparseMoeBlockExportable.from_pretrained_moe_block(
        original_moe_block, config
    )
    moe_block.eval()

    """
    Prepare dummy inputs matching input shape
    """
    batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    """
    Capture ATen graph using torch.export
    """
    print("\n===== Attempting torch.export with exportable wrapper =====")
    try:
        exported_program = export(moe_block, (dummy_input,))
        print("✓ Export succeeded!")

        gm = exported_program.graph_module
        print("\n===== ATen Ops in Exported Graph =====")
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

        # Save graph as PNG
        print("\n===== Saving Graph Visualization =====")
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            output_file = f"qwen3_moe_exportable_{timestamp}.png"

            with open(output_file, "wb") as file:
                file.write(
                    FxGraphDrawer(gm, "moe_exportable").get_dot_graph().create_png()
                )

            print(f"✓ Saved exported graph as {output_file}")
        except Exception as png_error:
            print(f"✗ Could not save PNG: {png_error}")
            print(
                "  (You may need to install graphviz: apt-get install graphviz or brew install graphviz)"
            )

        # Save as SVG as well (optional)
        try:
            svg_file = f"qwen3_moe_exportable_{timestamp}.svg"
            with open(svg_file, "wb") as file:
                file.write(
                    FxGraphDrawer(gm, "moe_exportable").get_dot_graph().create_svg()
                )
            print(f"✓ Saved exported graph as {svg_file}")
        except Exception as svg_error:
            print(f"✗ Could not save SVG: {svg_error}")

        return exported_program
    except Exception as e:
        print(f"✗ Export failed: {e}")
        return None


def test_qwen3_aten_compile():
    """
    This test extracts the ATen ops using torch.compile (handles data-dependent control flow).
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

    moe_block = Qwen3MoeSparseMoeBlock(config)
    moe_block.eval()

    """
    Prepare dummy inputs matching input shape
    """

    batch_size, seq_length, hidden_size = 16, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    """
    Compile the model and capture graph using export for eager backend
    """
    import torch._dynamo as dynamo
    from torch._dynamo.backends.common import aot_autograd

    # Storage for captured graph
    captured_graphs = []

    def capturing_backend(gm, example_inputs):
        """Custom backend that captures the graph module"""
        captured_graphs.append(gm)
        return gm

    # Use torch._dynamo.export to get the graph in ATen IR
    print("\n===== Capturing graph with torch._dynamo.export =====")
    try:
        # Export to get the graph
        dynamo.reset()
        exported_gm, _ = dynamo.export(
            moe_block,
            aten_graph=True,  # Get ATen-level graph
        )(dummy_input)

        print("✓ Graph capture succeeded!")

        # Analyze the exported graph module
        print("\n===== ATen Ops in Compiled Graph =====")
        aten_ops = set()
        for node in exported_gm.graph.nodes:
            if node.op == "call_function":
                aten_ops.add(str(node.target))

        for op in sorted(aten_ops):
            print(op)

        print("======================================")
        print(f"Total ATen Ops: {len(aten_ops)}")

        # Print graph structure (optional - can be verbose)
        print("\n===== Graph Structure (Tabular) =====")
        exported_gm.graph.print_tabular()

        # Save graph as PNG
        print("\n===== Saving Graph Visualization =====")
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            output_file = f"qwen3_moe_compile_{timestamp}.png"

            with open(output_file, "wb") as file:
                file.write(
                    FxGraphDrawer(exported_gm, "moe_graph").get_dot_graph().create_png()
                )

            print(f"✓ Saved compiled graph as {output_file}")
        except Exception as e:
            print(f"✗ Could not save PNG: {e}")
            print(
                "  (You may need to install graphviz: apt-get install graphviz or brew install graphviz)"
            )

        # Run the compiled model to verify
        with torch.no_grad():
            output = exported_gm(dummy_input)

        print(f"\nOutput shape: {output[0].shape}")
        print("Note: torch.compile handles data-dependent control flow")

        return exported_gm

    except Exception as e:
        print(f"✗ dynamo.export failed: {e}")
        print("\nFalling back to torch.compile with custom backend to capture graph...")

        # Storage for captured graph
        captured_gm = [None]

        def graph_capturing_backend(gm, example_inputs):
            """Custom backend that captures the graph and returns it unmodified"""
            captured_gm[0] = gm
            # Return the graph module for eager execution
            return gm.forward

        # Compile with custom backend to capture the graph
        dynamo.reset()
        compiled_moe = torch.compile(
            moe_block, backend=graph_capturing_backend, fullgraph=False
        )

        # Run once to trigger compilation and capture graph
        with torch.no_grad():
            output = compiled_moe(dummy_input)

        print(f"\n✓ torch.compile succeeded")
        print(f"Output shape: {output[0].shape}")

        if captured_gm[0] is not None:
            gm = captured_gm[0]

            # Analyze the captured graph
            print("\n===== ATen Ops in Compiled Graph =====")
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

            # Save graph as PNG
            print("\n===== Saving Graph Visualization =====")
            try:
                timestamp = time.strftime("%m%d_%H%M%S")
                output_file = f"qwen3_moe_compile_{timestamp}.png"

                with open(output_file, "wb") as file:
                    file.write(
                        FxGraphDrawer(gm, "moe_graph").get_dot_graph().create_png()
                    )

                print(f"✓ Saved compiled graph as {output_file}")
            except Exception as png_error:
                print(f"✗ Could not save PNG: {png_error}")
                print(
                    "  (You may need to install graphviz: apt-get install graphviz or brew install graphviz)"
                )

            print(
                "\nNote: This graph may contain dynamic control flow and higher-level ops"
            )

            return gm
        else:
            print("\nNote: Could not capture graph")
            print(
                "Try using the exportable wrapper instead (test_qwen3_aten_exportable)"
            )
            return compiled_moe


def test_qwen3_decoder_layer_exportable():
    """
    This test exports the full Qwen3MoeDecoderLayer by replacing the MoE block
    with the exportable version.
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

    # Method 1: Monkey patch the module to use exportable MoE block
    import transformers.models.qwen3_moe.modeling_qwen3_moe as qwen3_module

    # Save original class
    original_moe_block_class = qwen3_module.Qwen3MoeSparseMoeBlock

    # Replace with exportable version
    qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable

    try:
        # Now create the decoder layer - it will use the exportable MoE block
        decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
        decoder_layer.eval()

        print("\n✓ Created Qwen3MoeDecoderLayer with exportable MoE block")
        print(f"  MoE block type: {type(decoder_layer.mlp).__name__}")

        # Prepare dummy inputs
        batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
        hidden_states = torch.randn(batch_size, seq_length, hidden_size)

        # For decoder layer, we need position_embeddings (cos, sin tuple)
        position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

        # Create rotary embedding to generate position_embeddings
        from transformers.models.qwen3_moe.modeling_qwen3_moe import (
            Qwen3MoeRotaryEmbedding,
        )

        rotary_emb = Qwen3MoeRotaryEmbedding(config)
        cos, sin = rotary_emb(hidden_states, position_ids)
        position_embeddings = (cos, sin)

        print(f"  Position embeddings: cos shape={cos.shape}, sin shape={sin.shape}")
        print("\n===== Attempting torch.export with Qwen3MoeDecoderLayer =====")

        # Export the full decoder layer
        exported_program = export(
            decoder_layer,
            (hidden_states, position_embeddings),
        )

        print("✓ Export succeeded!")

        gm = exported_program.graph_module
        print("\n===== ATen Ops in Exported Decoder Layer =====")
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

        # Save graph as PNG
        # print("\n===== Saving Graph Visualization =====")
        # try:
        #     timestamp = time.strftime("%m%d_%H%M%S")
        #     output_file = f"qwen3_decoder_layer_{timestamp}.png"

        #     with open(output_file, "wb") as file:
        #         file.write(
        #             FxGraphDrawer(gm, "decoder_layer").get_dot_graph().create_png()
        #         )

        #     print(f"✓ Saved decoder layer graph as {output_file}")
        # except Exception as png_error:
        #     print(f"✗ Could not save PNG: {png_error}")
        #     print(
        #         "  (You may need to install graphviz: apt-get install graphviz)"
        #     )

        # Save as SVG
        # try:
        #     svg_file = f"qwen3_decoder_layer_{timestamp}.svg"
        #     with open(svg_file, "wb") as file:
        #         file.write(
        #             FxGraphDrawer(gm, "decoder_layer").get_dot_graph().create_svg()
        #         )
        #     print(f"✓ Saved decoder layer graph as {svg_file}")
        # except Exception as svg_error:
        #     print(f"✗ Could not save SVG: {svg_error}")

        return exported_program

    except Exception as e:
        print(f"✗ Export failed: {e}")
        import traceback

        traceback.print_exc()
        return None

    finally:
        # Restore original class
        qwen3_module.Qwen3MoeSparseMoeBlock = original_moe_block_class
        print("\n✓ Restored original Qwen3MoeSparseMoeBlock class")


def test_qwen3_aten():
    """
    This test extracts the ATen op for the MoE part of the Qwen3 model.
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

    moe_block = Qwen3MoeSparseMoeBlock(config)
    # moe_block = Qwen3MoeMLP(config, intermediate_size=config.intermediate_size)
    moe_block.eval()

    """
    Prepare dummy inputs matching input shape
    """

    batch_size, seq_length, hidden_size = 16, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    """
    Capture ATen graph using torch.export
    """
    exported_program = export(moe_block, (dummy_input,))

    """
    Step 5: Analyze and Print ATen Graph
    """
    gm = exported_program.graph_module  # Get FX GraphModule

    print("\n===== ATen Ops in Exported Graph =====")
    aten_ops = set()
    for node in gm.graph.nodes:
        if node.op == "call_function":  # ATen ops are here
            aten_ops.add(str(node.target))

    for op in sorted(aten_ops):
        print(op)

    print("======================================")
    print(f"Total ATen Ops: {len(aten_ops)}")

    """
    Step 6: (Optional) Save Graph Representation
    """
    graph_format = ["tabular", "png"]  # "dot", "png", "svg"]  # Desired formats
    timestamp = time.strftime("%m%d_%H%M%S")

    if "tabular" in graph_format:  # Change condition if needed
        gm.graph.print_tabular()

    if "dot" in graph_format:  # Change condition if needed
        print(FxGraphDrawer(gm, "f").get_dot_graph())

    if "png" in graph_format:
        output_file = f"{model_name}_{timestamp}.png"
        with open(output_file, "wb") as file:
            file.write(FxGraphDrawer(gm, "f").get_dot_graph().create_png())
        print(f"Saved exported FX graph as {output_file}")

    if "svg" in graph_format:
        output_file = f"{model_name}_{timestamp}.svg"
        with open(output_file, "wb") as file:
            file.write(FxGraphDrawer(gm, "f").get_dot_graph().create_svg())
        print(f"Saved exported FX graph as {output_file}")

    return exported_program
