import torch
from transformers import (
    AutoConfig,
)


from transformers.models.qwen3_moe.modeling_qwen3_moe import (
    Qwen3MoeDecoderLayer,
    Qwen3MoeSparseMoeBlock,
    Qwen3MoeMLP,
)
from torch.export import export
from torch.fx.passes.graph_drawer import FxGraphDrawer
import time
from src.utils.aten_utils import visualize_aten_graph
from models.qwen3 import (
    Qwen3MoeSparseMoeBlockStaticLoop,
    Qwen3MoeSparseMoeBlockCustomOp,
)


def test_static_qwen3_aten_capture():
    """
    This test shows the overall flow of how to capture a model's ATen graph.
    As we will test with a layer without any data-dependent control flow,
    this function should run successfully.

    Code for Qwen3MoeMLP:
    https://github.com/huggingface/transformers/blob/v4.57.1/src/transformers/models/qwen3_moe/modeling_qwen3_moe.py#L197
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"

    # We use the config to load the model to avoid downloading the large weights
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)
    model = Qwen3MoeMLP(config)
    model.eval()

    # Prepare dummy inputs matching input shape
    batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    # Capture ATen graph using torch.export
    try:
        exported_program = export(model, (dummy_input,))
        print("✅ Export succeeded!")

        visualize_aten_graph(
            exported_program,
            print_op_set=True,
            graph_format=["tabular", "svg"],
            graph_name="qwen3_mlp",
        )
    except Exception as e:
        print(f"\n\n❌ Export failed: \n\n{e}")
        return None


def test_qwen3_moe_break():
    """
    This test shows how the ATen graph capturing breaks when there is
    a data-dependent control flow.

    Data-dependent control flow in Qwen3MoeSparseMoeBlock:
    https://github.com/huggingface/transformers/blob/v4.57.1/src/transformers/models/qwen3_moe/modeling_qwen3_moe.py#L250
    (the loop bound is data-dependent)
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"

    # We use the config to load the model to avoid downloading the large weights
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)
    model = Qwen3MoeSparseMoeBlock(config)
    model.eval()

    # Prepare dummy inputs matching input shape
    batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    # Capture ATen graph using torch.export
    try:
        exported_program = export(model, (dummy_input,))
        print("✅ Export succeeded!")

        visualize_aten_graph(
            exported_program,
            print_op_set=True,
            graph_format=["tabular", "svg"],
            graph_name="qwen3_moe_break",
        )
    except Exception as e:
        print(f"\n\n❌ Export failed: \n\n{e}")
        return None


def test_qwen3_moe_static_loop():
    """
    This test shows how the ATen graph capturing breaks when there is
    a data-dependent control flow.

    Data-dependent control flow in Qwen3MoeSparseMoeBlock:
    https://github.com/huggingface/transformers/blob/v4.57.1/src/transformers/models/qwen3_moe/modeling_qwen3_moe.py#L250
    (the loop bound is data-dependent)
    """

    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"

    # We use the config to load the model to avoid downloading the large weights
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)
    model = Qwen3MoeSparseMoeBlockStaticLoop(config)
    model.eval()

    # Prepare dummy inputs matching input shape
    batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    # Capture ATen graph using torch.export
    try:
        exported_program = export(model, (dummy_input,))
        print("✅ Export succeeded!")

        visualize_aten_graph(
            exported_program,
            print_op_set=True,
            graph_format=["dot"],
            graph_name="qwen3_moe_static_loop",
        )
    except Exception as e:
        print(f"\n\n❌ Export failed: \n\n{e}")
        return None


def test_qwen3_moe_custom_op():
    """
    TODO: Make this test work by filling up models.qwen3.Qwen3MoeSparseMoeBlockCustomOp
    """
    model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"

    # We use the config to load the model to avoid downloading the large weights
    config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)
    model = Qwen3MoeSparseMoeBlockCustomOp(config)
    model.eval()

    # Prepare dummy inputs matching input shape
    batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
    dummy_input = torch.randn(batch_size, seq_length, hidden_size)

    # Capture ATen graph using torch.export
    try:
        exported_program = export(model, (dummy_input,))
        print("✅ Export succeeded!")

        visualize_aten_graph(
            exported_program,
            print_op_set=True,
            graph_format=["dot"],
            graph_name="qwen3_moe_static_loop",
        )
    except Exception as e:
        print(f"\n\n❌ Export failed: \n\n{e}")
        return None


def test_qwen3_moe_custom_op_functional():
    """
    TODO: Construct a test that shows your implementation of Qwen3MoeSparseMoeBlockCustomOp is correct.
    """
