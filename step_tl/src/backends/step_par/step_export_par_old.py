from typing import Dict, Set, Tuple, List

import torch
from torch import Node
from backends.step_par import aten_to_step_par as aten_to_step
from graph.dim import IndexVar
from torch.fx.graph_module import GraphModule
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from graph.graph_par import SubGraph, StepGraph
from step_py.ops import *

TILE_SIZE = 16


def flattened_to_multi_index(flattened_idx: int, par_factors: List[int]) -> List[int]:
    """
    Convert a flattened index to multi-dimensional indices.

    Args:
        flattened_idx: The flattened index
        par_factors: List of parallelization factors for each dimension

    Returns:
        List of multi-dimensional indices
    """
    indices = []
    remaining_idx = flattened_idx

    for i in range(len(par_factors)):
        # Calculate the product of all subsequent dimensions
        stride = 1
        for j in range(i + 1, len(par_factors)):
            stride *= par_factors[j]

        # Get the index for this dimension
        dim_idx = remaining_idx // stride
        indices.append(dim_idx)
        remaining_idx = remaining_idx % stride

    return indices


def shard_static_weights(
    input_tensors: Dict[str, torch.Tensor],
    index_vars: Dict[str, List[IndexVar]],
    par_config: Dict[IndexVar, int],
) -> Dict[str, List[torch.Tensor]]:
    sharded_tensor_list: Dict[str, List[torch.Tensor]] = {}

    for key, tensor in input_tensors.items():
        index_variables: List[IndexVar] = index_vars[key]
        par_factors: List[int] = [
            par_config[index_var] for index_var in index_variables
        ]

        # Calculate chunk sizes for each dimension
        tensor_shape = list(tensor.shape)
        chunk_sizes = []
        for i, par_factor in enumerate(par_factors):
            if i < len(tensor_shape):
                chunk_size = tensor_shape[i] // par_factor
                chunk_sizes.append(chunk_size)
            else:
                # If there are more par_factors than dimensions, use 1
                chunk_sizes.append(1)

        # Create shards for each dimension
        # We'll create a flat list where sharded_tensor_list[key][flattened_index] = tensor_chunk
        current_shards = [tensor]

        for dim_idx, (par_factor, chunk_size) in enumerate(
            zip(par_factors, chunk_sizes)
        ):
            if dim_idx >= len(tensor_shape):
                break

            new_shards = []
            for shard in current_shards:
                for shard_idx in range(par_factor):
                    start_idx = shard_idx * chunk_size
                    end_idx = start_idx + chunk_size

                    # Create slice for this dimension
                    slices = [slice(None)] * len(shard.shape)
                    slices[dim_idx] = slice(start_idx, end_idx)

                    # Extract the chunk
                    chunk = shard[tuple(slices)]
                    new_shards.append(chunk)

            current_shards = new_shards

        # Store as a flat 1D list - the shards are already in the correct order
        # The flattened index can be calculated as: sum(i * prod(par_factors[j+1:]) for j, i in enumerate(indices))
        sharded_tensor_list[key] = current_shards

    return sharded_tensor_list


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
    """

    # shard the statically known input tensors
    sharded_input_tensors: Dict[str, List[torch.Tensor]] = shard_static_weights(
        input_tensors, index_vars, par_config
    )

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
                            par_config,
                            sharded_input_tensors,  # pass input_tensors as this ATen op uses weights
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
                            par_config,
                            mock_bf16,
                        )
                    case _:
                        raise ValueError(f"Unsupported operation: {node.target}")
            case "output":
                input_aten_nodes: Tuple[Node] = node.args[0]

                output_nodes: dict[str, List[StepOps]] = {}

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

                    # tile_r = tile_config[index_vars[input_node.name][-2]]
                    # tile_c = tile_config[index_vars[input_node.name][-1]]
                    tile_r = TILE_SIZE
                    tile_c = TILE_SIZE

                    output_has_dyn_dim = False
                    tensor_shape_tiled = []
                    total_par_outputs = 1
                    for dim_size, index_var in zip(
                        input_node_shape, index_vars[node.name]
                    ):
                        par_factor = par_config[index_var]
                        total_par_outputs *= par_factor
                        if isinstance(dim_size, int):
                            tensor_shape_tiled.append(dim_size // par_factor)
                        else:
                            output_has_dyn_dim = True
                            tensor_shape_tiled.append(
                                DynDim(dim_size._sympy_() // par_factor)
                            )

                    tensor_shape_tiled[-1] = tensor_shape_tiled[-1] // tile_c
                    tensor_shape_tiled[-2] = tensor_shape_tiled[-2] // tile_r

                    # Look up index_vars for the input node and get the stream and tile shape
                    input_placeholder_list = [
                        MockStreamOp(
                            stream=Stream(
                                stream_dtype=Tile(
                                    tile_dtype=tile_dtype, shape=(tile_r, tile_c)
                                ),
                                shape=(1,) + tuple(tensor_shape_tiled),
                            ),
                            aten_op_name=input_node.name,
                        )
                        for _ in range(total_par_outputs)
                    ]
                    # the mockstreamop will be replaced with construct_graph
                    if output_has_dyn_dim:
                        output_nodes[input_node.name] = [
                            DynOffChipStore(
                                graph=sub_g,
                                input=input_placeholder_list[i],
                                shape_file_name=input_node.name,
                                par_dispatch=1,
                                store_file_name=input_node.name,
                            )
                            for i in range(total_par_outputs)
                        ]

                    else:
                        output_nodes[input_node.name] = [
                            OffChipStore(
                                graph=sub_g,
                                input=input_placeholder_list[i],
                                par_dispatch=1,
                                store_file_name=input_node.name,
                            )
                            for i in range(total_par_outputs)
                        ]

                # merge into the step graph
                step_graph.register_output(output_nodes)

            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    return step_graph
