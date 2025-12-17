from typing import Dict, Set, Tuple, List

import torch
from torch import Node
from backends.step_par.aten_to_step_par import AtenToStepLowering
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

    # Create the index variable propagation visitor
    index_var_propagator = IndexVarPropagation(placeholder_index_vars)

    # Create the lowering visitor with all necessary state
    lowering = AtenToStepLowering(
        index_vars=index_var_propagator.index_vars,
        par_config=par_config,
        input_tensors=sharded_input_tensors,
        mock_bf16=mock_bf16,
        tile_size=TILE_SIZE,
    )

    # Propagate index variables first
    for node in gm.graph.nodes:
        node: Node
        if node.op == "call_function" and not index_var_propagator.is_propagated(
            node.name
        ):
            index_var_propagator.propagate(node)

    # Lower the ATen graph to a STeP graph with paralleization and tiling schedule
    for node in gm.graph.nodes:
        node: Node

        # Lower the node using the visitor
        lowering.lower_node(node)

    return lowering.step_graph
