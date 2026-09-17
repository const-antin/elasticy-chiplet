from tkinter import HIDDEN
from typing import Dict, List
import torch
import torch.nn as nn
from torch.export import Dim
import numpy as np
import json

import step_perf


from backends.step_par.step_export_par_old import compile_step
from graph.dim import IndexVar
from graph.graph_par import StepGraph
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from src.utils.export_util import get_aten_op_list, save_aten_graph
from utils.draw_graph import save_graph_format
from utils.gold_checking import reconstruct_numpy


class SimpleLinear(nn.Module):
    def __init__(self, hidden_size: int, intermediate_size: int):
        super(SimpleLinear, self).__init__()
        self.linear = nn.Linear(hidden_size, intermediate_size, bias=False)

    def forward(self, x: torch.Tensor):
        return self.linear(x)


def test_parallelized_linear():
    """
    Step 1: Model Config
    """
    DUMMY_BATCH_SIZE = 32
    HIDDEN_SIZE = 128
    INTERMEDIATE_SIZE = 64
    simple_model = SimpleLinear(HIDDEN_SIZE, INTERMEDIATE_SIZE)
    mock_bf16 = False

    """
    Step 2: Dummpy Input Creation
    - This is necessary as torch.export requires a input tensor even though the input
      tensor has a dynamic shape.
    """
    torch.manual_seed(12)
    dummpy_input = torch.randn(DUMMY_BATCH_SIZE, HIDDEN_SIZE)

    torch._dynamo.reset()  # clears any previously traced or compiled graphs that Dynamo might have cached

    """
    Step 3: Specify the dynamic shapes of the input tensors
    - The key is the name of the input variable name in the model definition.
      (i.e., 'x' is the input argument name in the SimpleLinear model definition)
    """
    dynamic_shapes = {"x": {0: Dim("batch_size")}}

    """
    Step 4: Visualize the ATen graph
    """
    # get_aten_op_list(gm, True)
    # gm.graph.print_tabular()
    # save_aten_graph(gm, "linear_model", ["png"])

    """
    Step 5: DefineIndex Variables
    """
    B = IndexVar("B")
    HID = IndexVar("HID")
    INTER = IndexVar("INTER")

    """
    Step 6: Specify the index variables for the input tensors
    - The key is the name of the input tensors in the ATen graph.
    - However, this does not necessarily mean the programmer needs to know the information
      because the naming convention is p_(name of the field in model definition)_weight.
    """
    placeholder_index_vars: Dict[str, List[IndexVar]] = {
        "x": [B, HID],
        "p_linear_weight": [INTER, HID],
        "output": [B, INTER],
    }

    # Step 7: Schedule (Parallelization)
    # - Assume the basic tile size is 16
    # Assume the basic tile size is 16
    par_config = {B: 2, HID: 4, INTER: 1}

    """
    Step 8: Provide the mapping between the input tensor and the actual weight tensor.
    - Use the same key as in step 6.
    - For the keys to index the parameter dict of the model, use the naming convension
      "(name of the field in model definition)_weight".
    """
    params = dict(simple_model.named_parameters())
    # print(params)
    input_tensors: Dict[str, List[torch.Tensor]] = {
        "p_linear_weight": params["linear.weight"],
    }

    """
    Step 9: Compile the ATen graph to a STeP graph
    """
    exported_program = torch.export.export(
        simple_model, (dummpy_input,), dynamic_shapes=dynamic_shapes
    )
    aten_gm = exported_program.graph_module  # Get FX GraphModule

    step_graph: StepGraph = compile_step(
        aten_gm, placeholder_index_vars, par_config, input_tensors, mock_bf16
    )

    # print(f"step_graph.inputs: {step_graph.inputs}")
    # print(f"step_graph.subgraphs: {step_graph.subgraphs}")
    # print(f"step_graph.eval_table: {step_graph.eval_table}")
    # print(f"step_graph.bypass: {step_graph.bypass}")
    # print(f"step_graph.outputs: {step_graph.outputs}")

    full_graph = step_graph.construct_graph()

    full_graph = infer_broadcast(full_graph)

    """
    Step 10: (Optional) Visualize the STeP graph
    """
    save_graph_format(full_graph, "linear_model", ["png"])

    """
    Step 11: Serialize & Store the tensors to files
    """
    # functional = True
    # graph_path = "/home/ginasohn/step_tl/graph.pb"
    # serialize(full_graph, graph_path, functional)

    """
    Step 12: After compilation, provide the dynamic tensors & Save them
    - Save the tensor (npy file) and its shape (json file)
    - Use the same naming convention as input_index_vars for the file names
    """
    # actual_input = torch.randn(32, HIDDEN_SIZE)

    # np.save("x.npy", actual_input.numpy())
    # with open("x.json", "w") as f:
    #     json.dump(actual_input.shape, f)

    """
    Step 13: If the model generates a dynamically-shaped output tensor, save its shape as a json file
    - Here, we don't consider cases where the output tensor shape is determined by an
      intermediate value as this is uncommon in ML workloads.
    - We consider cases where the output tensor shape is determined once the dynamically-shaped
      input tensor is known.
    """
    # output_name = step_graph.get_dyn_output_name()[0]
    # print(f"output_name: {output_name}")
    # with open(f"{output_name}.json", "w") as f:
    #     json.dump([32, INTERMEDIATE_SIZE], f)

    """
    Step 14: Run the simulation
    """
    # hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    # sim_config = SimConfig(channel_depth=4, functional_sim=True, mock_bf16=mock_bf16)

    # result, cycles, duration_ms, duration_s = (
    #     step_perf.run_graph(  # pylint: disable=no-member
    #         graph_path, False, hbm_config, sim_config, None
    #     )
    # )

    """
    Step 15: Check the output
    """
    # gold = simple_model(actual_input)
    # out_sim = reconstruct_numpy(output_name, delete_npy=True)
    # try:
    #     torch.testing.assert_close(
    #         gold, torch.from_numpy(out_sim), rtol=1e-4, atol=1e-6
    #     )
    #     print("Congratulations! Test passed!")
    # except AssertionError as e:
    #     print("Mismatch found:", e)
