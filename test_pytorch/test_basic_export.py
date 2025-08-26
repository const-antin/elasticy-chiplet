import torch
import torch.nn as nn
from backends.step_export import compile_step
from graph.dim import IndexVar
from src.utils.export_util import get_aten_op_list, save_aten_graph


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
    BATCH_SIZE = 16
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
        "x": [B, HID],
        "p_w_gate_weight": [HID, INTER],
        "p_w_up_weight": [HID, INTER],
        "p_w_down_weight": [INTER, HID],
    }

    compile_step(gm, input_index_vars)
