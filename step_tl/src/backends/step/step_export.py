from typing import Dict, Set, Tuple

import torch
from torch import Node
from backends import aten_to_step
from graph.dim import IndexVar
from torch.fx.graph_module import GraphModule
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from graph.graph import SubGraph, StepGraph
from step_py.ops import *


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

                            # Note the linear op stores the weight as [N, K]
                            index_vars[node.name] = index_vars[in_name][:-1] + [
                                index_vars[w_name][-2]
                            ]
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
                input_aten_nodes: Tuple[Node] = node.args[0]

                output_nodes: Set[StepOps] = set()
                for input_node in input_aten_nodes:
                    input_node: Node
                    if input_node is None:
                        continue

                    input_node_shape = list(input_node.meta["tensor_meta"].shape)
                    input_node_dtype = input_node.meta["tensor_meta"].dtype
                    tile_dtype = Float32()

                    if input_node_dtype == torch.float32:
                        tile_dtype = Float32()
                    elif input_node_dtype == torch.float16:
                        tile_dtype = Float16()
                    else:
                        raise ValueError(f"Unsupported dtype: {input_node_dtype}")

                    tile_r = tile_config[index_vars[input_node.name][-2]]
                    tile_c = tile_config[index_vars[input_node.name][-1]]

                    output_has_dyn_dim = False
                    tensor_shape_tiled = []
                    for dim_size in input_node_shape:
                        if isinstance(dim_size, int):
                            tensor_shape_tiled.append(dim_size)
                        else:
                            output_has_dyn_dim = True
                            tensor_shape_tiled.append(DynDim(dim_size._sympy_()))

                    tensor_shape_tiled[-1] = tensor_shape_tiled[-1] // tile_c
                    tensor_shape_tiled[-2] = tensor_shape_tiled[-2] // tile_r

                    # Look up index_vars for the input node and get the stream and tile shape
                    input_placeholder = MockStreamOp(
                        stream=Stream(
                            stream_dtype=Tile(
                                tile_dtype=tile_dtype, shape=(tile_r, tile_c)
                            ),
                            shape=(1,) + tuple(tensor_shape_tiled),
                        ),
                        aten_op_name=input_node.name,
                    )
                    # the mockstreamop will be replaced with construct_graph
                    if output_has_dyn_dim:
                        output_node = DynOffChipStore(
                            graph=sub_g,
                            input=input_placeholder,
                            shape_file_name=input_node.name,
                            par_dispatch=1,
                            store_file_name=input_node.name,
                        )

                    else:
                        output_node = OffChipStore(
                            graph=sub_g,
                            input=input_placeholder,
                            par_dispatch=1,
                            store_file_name=input_node.name,
                        )

                    output_nodes.add(output_node)

                # merge into the step graph
                step_graph.register_output(output_nodes)
            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    return step_graph
