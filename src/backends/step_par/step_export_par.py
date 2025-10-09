from typing import Dict, Set, Tuple, List

import torch
from torch import Node
from backends.step_par import aten_to_step_par as aten_to_step
from backends.step_par.tensor_sharding import shard_static_weights
from backends.step_par.index_var_propagation import IndexVarPropagation
from graph.dim import IndexVar
from torch.fx.graph_module import GraphModule
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from graph.graph_par import SubGraph, StepGraph
from step_py.ops import *

TILE_SIZE = 16


def compile_step(
    gm: GraphModule,
    placeholder_index_vars: Dict[str, List[IndexVar]],
    par_config: Dict[IndexVar, int],
    input_tensors: Dict[str, torch.Tensor],
    mock_bf16: bool,
) -> StepGraph:
    """
    Lower the ATen graph to a STeP graph
    & Return the created StepGraph

    Args:
        gm: The FX GraphModule to compile
        placeholder_index_vars:
            - key: Input Placeholder node name (in ATen graph)
            - value: List of IndexVars associated with the placeholder
        par_config: The parallelization configuration
        input_tensors: The input tensors to the graph
            - key: Input Placeholder node name (in ATen graph)
            - value: List of actual torch.Tensor
        mock_bf16: Whether to use mock BF16

    Returns:
        The compiled StepGraph
    """
    # shard the statically known input tensors
    sharded_input_tensors: Dict[str, List[torch.Tensor]] = shard_static_weights(
        input_tensors, placeholder_index_vars, par_config
    )

    # Create a graph
    step_graph = StepGraph()
    index_var_propagator = IndexVarPropagation(placeholder_index_vars)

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

                        if not index_var_propagator.is_propagated(node.name):
                            # propagate index vars for the intermediate tensor
                            # produced by this node
                            index_var_propagator.linear_default(node)

                        # aten_to_step.linear(
                        #     node,
                        #     step_graph,
                        #     sub_g,
                        #     index_vars,
                        #     par_config,
                        #     sharded_input_tensors,  # pass input_tensors as this ATen op uses weights
                        #     mock_bf16,
                        # )
                    case torch.ops.aten.mul.Tensor:
                        if not index_var_propagator.is_propagated(node.name):
                            index_var_propagator.mul_tensor(node)
                    case torch.ops.aten.silu.default:
                        if not index_var_propagator.is_propagated(node.name):
                            index_var_propagator.silu_default(node)
                    case _:
                        raise ValueError(f"Unsupported operation: {node.target}")
            case "output":
                pass
            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    return step_graph
