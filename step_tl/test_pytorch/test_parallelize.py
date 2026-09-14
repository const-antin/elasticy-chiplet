"""Test module for parallelization of PyTorch models."""

from typing import Dict, List
import torch
import torch.nn as nn
from torch.export import Dim

from backends.step_par.step_export_par import compile_step
from graph.dim import IndexVar
from rewrite.broadcast import infer_broadcast
from utils.draw_graph import save_graph_format


class SimpleLinear(nn.Module):
    """Simple linear layer module for testing."""

    def __init__(self, hidden_size: int, intermediate_size: int):
        """Initialize the SimpleLinear module.

        Args:
            hidden_size: Size of the input hidden dimension.
            intermediate_size: Size of the output intermediate dimension.
        """
        super().__init__()
        self.linear = nn.Linear(hidden_size, intermediate_size, bias=False)

    def forward(self, x: torch.Tensor):
        """Forward pass through the linear layer.

        Args:
            x: Input tensor of shape (batch_size, hidden_size).

        Returns:
            Output tensor of shape (batch_size, intermediate_size).
        """
        return self.linear(x)


def test_parallelized_linear():
    """Test parallelized linear layer compilation and execution."""
    # ---------------------------------------------------------------------------
    # Step 1: Model Config
    dummy_batch_size = 32
    hidden_size = 128
    intermediate_size = 64
    simple_model = SimpleLinear(hidden_size, intermediate_size)
    mock_bf16 = False

    # ---------------------------------------------------------------------------
    # Step 2: Dummy Input Creation
    # This is necessary as torch.export requires a input tensor even though the input
    # tensor has a dynamic shape.
    torch.manual_seed(12)
    dummy_input = torch.randn(dummy_batch_size, hidden_size)

    # clears any previously traced or compiled graphs that Dynamo might have cached
    torch._dynamo.reset()  # pylint: disable=protected-access

    # ---------------------------------------------------------------------------
    # Step 3: Specify the dynamic shapes of the input tensors
    # The key is the name of the input variable name in the model definition.
    # (i.e., 'x' is the input argument name in the SimpleLinear model definition)
    dynamic_shapes = {"x": {0: Dim("batch_size")}}

    # ---------------------------------------------------------------------------
    # Step 4: Visualize the ATen graph
    # get_aten_op_list(gm, True)
    # gm.graph.print_tabular()
    # save_aten_graph(gm, "linear_model", ["png"])

    # ---------------------------------------------------------------------------
    # Step 5: Define Index Variables & Associate with input tensors
    # The key is the name of the input tensors in the ATen graph.
    # However, this does not necessarily mean the programmer needs to know the information
    # because the naming convention is p_(name of the field in model definition)_weight.
    batch_idx = IndexVar("B")
    hid_idx = IndexVar("HID")
    inter_idx = IndexVar("INTER")

    placeholder_index_vars: Dict[str, List[IndexVar]] = {
        "x": [batch_idx, hid_idx],
        "p_linear_weight": [inter_idx, hid_idx],
        "output": [batch_idx, inter_idx],
    }

    # ---------------------------------------------------------------------------
    # Step 6: Schedule (Parallelization)
    # Assume the basic tile size is 16
    par_config = {batch_idx: 2, hid_idx: 4, inter_idx: 1}

    # ---------------------------------------------------------------------------
    # Step 7: Provide the mapping between the node name and the actual tensor
    # Use the same key as in step 5.
    # For the keys to index the parameter dict of the model, use the naming convention
    # "(name of the field in model definition)_weight".
    params = dict(simple_model.named_parameters())
    input_tensors: Dict[str, torch.Tensor] = {
        "p_linear_weight": params["linear.weight"],
    }

    # ---------------------------------------------------------------------------
    # Step 8: Compile the ATen graph to a STeP graph
    aten_gm = torch.export.export(
        simple_model, (dummy_input,), dynamic_shapes=dynamic_shapes
    ).graph_module  # Get FX GraphModule

    step_graph = compile_step(
        aten_gm, placeholder_index_vars, par_config, input_tensors, mock_bf16
    )

    # ---------------------------------------------------------------------------
    # Step 9: Construct and optimize the full graph
    # full_graph = step_graph.construct_graph()
    # full_graph = infer_broadcast(full_graph)

    # ---------------------------------------------------------------------------
    # Step 10: (Optional) Visualize the STeP graph
    # save_graph_format(full_graph, "linear_model", ["png"])

    # ---------------------------------------------------------------------------
    # Step 11: Serialize & Store the tensors to files
    # functional = True
    # graph_path = "/home/ginasohn/step_tl/graph.pb"
    # serialize(full_graph, graph_path, functional)

    # ---------------------------------------------------------------------------
    # Step 12: After compilation, provide the dynamic tensors & Save them
    # Save the tensor (npy file) and its shape (json file)
    # Use the same naming convention as input_index_vars for the file names
    # actual_input = torch.randn(32, hidden_size)
    # np.save("x.npy", actual_input.numpy())
    # with open("x.json", "w", encoding="utf-8") as f:
    #     json.dump(actual_input.shape, f)

    # ---------------------------------------------------------------------------
    # Step 13: If the model generates a dynamically-shaped output tensor,
    # save its shape as a json file
    # Here, we don't consider cases where the output tensor shape is determined by an
    # intermediate value as this is uncommon in ML workloads.
    # We consider cases where the output tensor shape is determined once the
    # dynamically-shaped input tensor is known.
    # output_name = step_graph.get_dyn_output_name()[0]
    # with open(f"{output_name}.json", "w", encoding="utf-8") as f:
    #     json.dump([32, intermediate_size], f)

    # ---------------------------------------------------------------------------
    # Step 14: Run the simulation
    # hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    # sim_config = SimConfig(channel_depth=4, functional_sim=True, mock_bf16=mock_bf16)
    # result, cycles, duration_ms, duration_s = (
    #     step_perf.run_graph(  # pylint: disable=no-member
    #         graph_path, False, hbm_config, sim_config, None
    #     )
    # )

    # ---------------------------------------------------------------------------
    # Step 15: Check the output
    # gold = simple_model(actual_input)
    # out_sim = reconstruct_numpy(output_name, delete_npy=True)
    # try:
    #     torch.testing.assert_close(
    #         gold, torch.from_numpy(out_sim), rtol=1e-4, atol=1e-6
    #     )
    #     print("Congratulations! Test passed!")
    # except AssertionError as e:
    #     print("Mismatch found:", e)
