from typing import Dict

import torch
from torch import Node
from backends import aten_to_step
from graph.dim import IndexVar
from torch.fx.graph_module import GraphModule
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from graph.graph import SubGraph, StepGraph


def compile_step(
    gm: GraphModule,
    index_vars: Dict[str, IndexVar],
    tile_config: Dict[IndexVar, int],
    input_tensors: Dict[str, torch.Tensor],
    mock_bf16: bool,
) -> StepGraph:
    """
    Lower the ATen graph to a STeP graph
    & Return the created StepGraph
    """
    # Create a graph
    step_graph = StepGraph()

    for node in gm.graph.nodes:
        node: Node
        sub_g = SubGraph()
        match node.op:
            case "placeholder":
                # Input will be instantiated by the op consuming it
                pass
            case "call_function":
                match node.target:
                    case torch.ops.aten.linear.default:
                        # TODO: support bias
                        # propagate index vars
                        if node.name not in index_vars:
                            in_name = node.args[0].name
                            w_name = node.args[1].name
                            assert (
                                in_name in index_vars
                            ), f"[{node.name}] Index variable for {in_name} not fully propagated"
                            assert (
                                w_name in index_vars
                            ), f"[{node.name}] Index variable for {w_name} not fully propagated"

                            index_vars[node.name] = (
                                index_vars[in_name][:-1] + index_vars[w_name][-1:]
                            )
                        aten_to_step.linear(
                            node,
                            step_graph,
                            sub_g,
                            index_vars,
                            tile_config,
                            input_tensors,  # pass input_tensors as this ATen op uses weights
                            mock_bf16,
                        )
                    case torch.ops.aten.mul.Tensor:
                        if node.name not in index_vars:
                            # TODO: support broadcasting (for now, we assume the shapes are the same)
                            # https://docs.pytorch.org/docs/stable/notes/broadcasting.html
                            in0_name = node.args[0].name
                            in1_name = node.args[1].name
                            assert (
                                in0_name in index_vars
                            ), f"[{node.name}] Index variable for {in0_name} not fully propagated"
                            assert (
                                in1_name in index_vars
                            ), f"[{node.name}] Index variable for {in1_name} not fully propagated"

                            assert (
                                index_vars[in0_name] == index_vars[in1_name]
                            ), f"[{node.name}] Index variables for {in0_name} and {in1_name} are different"

                            index_vars[node.name] = index_vars[in0_name]
                    case torch.ops.aten.silu.default:
                        aten_to_step.silu(
                            node,
                            step_graph,
                            sub_g,
                            index_vars,
                            tile_config,
                            mock_bf16,
                        )
                    case _:
                        raise ValueError(f"Unsupported operation: {node.target}")
            case "output":
                pass
            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    for key, value in index_vars.items():
        print(f"{key}: {value}")
