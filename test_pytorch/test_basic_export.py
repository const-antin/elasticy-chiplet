from tkinter import HIDDEN
from typing import Dict
import torch
import torch.nn as nn
from torch.export import Dim
import numpy as np
import json

from backends.step_export import compile_step
from graph.dim import IndexVar
from graph.graph import StepGraph
from src.utils.export_util import get_aten_op_list, save_aten_graph
from utils.draw_graph import save_graph_format


class SimpleSwiGLU(nn.Module):
    def __init__(self, hidden_size: int, intermediate_size: int):
        super(SimpleSwiGLU, self).__init__()
        self.w_gate = nn.Linear(hidden_size, intermediate_size, bias=False)
        self.w_up = nn.Linear(hidden_size, intermediate_size, bias=False)
        self.w_down = nn.Linear(intermediate_size, hidden_size, bias=False)
        self.silu = nn.SiLU()

    def forward(self, x: torch.Tensor):
        gate = self.w_gate(x)
        up = self.w_up(x)

        # Apply SiLU activation to the gate
        gate_activated = self.silu(gate)

        # Multiply activated gate with up projection
        result = gate_activated * up

        # Apply down projection
        result = self.w_down(result)

        return result


class SimpleLinear(nn.Module):
    def __init__(self, hidden_size: int, intermediate_size: int):
        super(SimpleLinear, self).__init__()
        self.linear = nn.Linear(hidden_size, intermediate_size, bias=False)

    def forward(self, x: torch.Tensor):
        return self.linear(x)


def test_swiglu_export_graph():
    # Model Config
    BATCH_SIZE = 16
    HIDDEN_SIZE = 2048
    INTERMEDIATE_SIZE = 768

    # Model Definition
    swiglu_model = SimpleSwiGLU(HIDDEN_SIZE, INTERMEDIATE_SIZE)

    # Input Creation
    x = torch.randn(BATCH_SIZE, HIDDEN_SIZE)

    torch._dynamo.reset()  # clears any previously traced or compiled graphs that Dynamo might have cached

    # Step 4: Capture ATen graph using torch.export
    exported_program = torch.export.export(swiglu_model, (x,))

    gm = exported_program.graph_module

    # get_aten_op_list(gm, True)
    # gm.graph.print_tabular()
    # save_aten_graph(gm, "swiglu_model", ["png"])


def test_swiglu_index_var():
    # Model Config
    BATCH_SIZE = 32
    HIDDEN_SIZE = 2048
    INTERMEDIATE_SIZE = 768

    # Model Definition
    swiglu_model = SimpleSwiGLU(HIDDEN_SIZE, INTERMEDIATE_SIZE)

    # Input Creation
    x = torch.randn(BATCH_SIZE, HIDDEN_SIZE)

    torch._dynamo.reset()  # clears any previously traced or compiled graphs that Dynamo might have cached

    # Capture ATen graph using torch.export
    exported_program = torch.export.export(swiglu_model, (x,))

    gm = exported_program.graph_module

    # Index Variables
    B = IndexVar("B")
    HID = IndexVar("HID")
    INTER = IndexVar("INTER")

    input_index_vars = {
        # ATen node name: index vars
        "x": [B, HID],
        "p_w_gate_weight": [HID, INTER],
        "p_w_up_weight": [HID, INTER],
        "p_w_down_weight": [INTER, HID],
    }

    params = dict(swiglu_model.named_parameters())
    input_tensors: Dict[str, torch.Tensor] = {
        # ATen node name: tensor
        "x": x,
        "p_w_gate_weight": params["w_gate.weight"],
        "p_w_up_weight": params["w_up.weight"],
        "p_w_down_weight": params["w_down.weight"],
    }

    tile_config = {B: 16, HID: HIDDEN_SIZE, INTER: 32}

    compile_step(gm, input_index_vars, tile_config, input_tensors)


def test_linear_dynamic_input():
    # Model Config
    DUMMY_BATCH_SIZE = 32
    HIDDEN_SIZE = 2048
    INTERMEDIATE_SIZE = 768
    simple_model = SimpleLinear(HIDDEN_SIZE, INTERMEDIATE_SIZE)

    # Input Creation
    dummpy_input = torch.randn(DUMMY_BATCH_SIZE, HIDDEN_SIZE)

    torch._dynamo.reset()  # clears any previously traced or compiled graphs that Dynamo might have cached

    # Capture ATen graph using torch.export
    dynamic_shapes = {
        "x": {0: Dim("batch_size")}
    }  # "x" is based on the model definition in SimpleLinear
    exported_program = torch.export.export(
        simple_model, (dummpy_input,), dynamic_shapes=dynamic_shapes
    )

    gm = exported_program.graph_module  # Get FX GraphModule

    # Visualize the ATen graph
    # get_aten_op_list(gm, True)
    # gm.graph.print_tabular()
    # save_aten_graph(gm, "linear_model", ["png"])

    # Index Variables
    B = IndexVar("B")
    HID = IndexVar("HID")
    INTER = IndexVar("INTER")

    input_index_vars = {
        "x": [B, HID],
        "p_linear_weight": [INTER, HID],
    }

    # Schedule
    tile_config = {B: 16, HID: HIDDEN_SIZE, INTER: 32}

    # Provide statically known inputs
    params = dict(simple_model.named_parameters())
    print(params)
    input_tensors: Dict[str, torch.Tensor] = {
        "p_linear_weight": params["linear.weight"],
    }

    # Compile
    step_graph: StepGraph = compile_step(
        gm, input_index_vars, tile_config, input_tensors, False
    )

    full_graph = step_graph.construct_graph()

    # (Optional) Visualize
    save_graph_format(full_graph, "linear_model", ["png"])

    # Serialize & Store the tensors to files

    # # After compilation, provide the runtime-determined tensors
    # actual_input = torch.randn(32, HIDDEN_SIZE)
    # np.save(
    #     "x.npy", actual_input.numpy()
    # )  # To save the file, use the same naming convention as input_index_vars

    # # Save to JSON file
    # with open("x.json", "w") as f:
    #     json.dump(actual_input.shape, f)

    # # Run the simulation
