from typing import Dict
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from backends import aten_to_step
from graph.graph import StepGraph, SubGraph
from graph.dim import IndexVar
from step_py.datatype import Uint32
from step_py.functions import map_accum_fn, map_fn, init_fn
from step_py.ops import *


def linear_dyn_batch_static_tile(
    node: Node,
    step_graph: StepGraph,
    sub_g: SubGraph,
    index_vars: Dict[str, IndexVar],
    tile_config: Dict[IndexVar, int],
    input_tensors: Dict[str, torch.Tensor],
    mock_bf16: bool,
):
    """
    - Input: Contains a dynamic dim & Static tile size
    - Weight: Static size & Only one of K or N can be tiled
    """
    # ============== Get input nodes and shapes ==============
    input_aten_node: Node = node.args[0]  # _ ... _ M K
    weight_aten_node = node.args[1]  # K N

    input_metadata: TensorMetadata = input_aten_node.meta["tensor_meta"]
    input_node_shape_torch = list(input_metadata.shape)

    weight = input_tensors[weight_aten_node.name]
    weight_metadata: TensorMetadata = weight_aten_node.meta["tensor_meta"]

    # ============== Get the tile schedule ==============
    weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    weight_n = weight_metadata.shape[-2]

    tile_m = tile_config[index_vars[input_aten_node.name][-2]]
    tile_k = tile_config[index_vars[input_aten_node.name][-1]]
    tile_n = tile_config[index_vars[weight_aten_node.name][-2]]

    if input_aten_node.op == "placeholder":
        formatted_input = None
        formatted_weight = None

        if weight_k == tile_k:  # only tile N
            # Input:  M 1 => M N 1
            # Weight: N 1 => M N 1 (note the linear layer stores the weight as [N, K])

            # Input: M 1 => M => M N => M N 1
            # We don't tie in the broadcast into OffChipLoad to reflect the reuse
            # DynLinearOffChipLoad
            tensor_shape_tiled = []
            for dim_size in input_node_shape_torch:
                if isinstance(dim_size, int):
                    tensor_shape_tiled.append(dim_size)
                else:
                    tensor_shape_tiled.append(DynDim(dim_size._sympy_()))

            tensor_shape_tiled[-1] = tensor_shape_tiled[-1] // tile_k
            tensor_shape_tiled[-2] = tensor_shape_tiled[-2] // tile_m

            input_loader = DynLinearOffChipLoad(
                input_tensor_name=input_aten_node.name,
                tensor_shape_tiled=tuple(tensor_shape_tiled),
                dtype=input_aten_node.meta["tensor_meta"].dtype,
                tile_row=tile_m,
                tile_col=tile_k,
                par_dispatch=1,
                mock_bf16=mock_bf16,
            )  # [M//tile_m, 1]

            # Flatten
            flattened_input_loader = Flatten(
                graph=sub_g,
                input=input_loader,
                min_rank=0,
                max_rank=1,
            )  # [M//tile_m]

            # RepeatStatic
            repeated_input_loader = RepeatStatic(
                graph=sub_g,
                input=flattened_input_loader,
                repeat_factor=weight_n // tile_n,
            )  # [M//tile_m, N//tile_n]

            # Reshape
            formatted_input = Reshape(
                graph=sub_g,
                input=repeated_input_loader,
                chunk_size=1,
                reshape_rank=0,
                write_back_mu=False,
            )  # [M//tile_m, N//tile_n, 1] (tile: [tile_m, tile_k])

            # N 1 => M N 1 (LinearOffchipLoadRef transposed)
            formatted_weight = LinearOffChipLoadRef(
                graph=sub_g,
                ref=flattened_input_loader,
                underlying=weight,
                stride=(weight_k // tile_k, 1),
                out_shape_tiled=(weight_n // tile_n, weight_k // tile_k),
                tile_row=tile_n,
                tile_col=tile_k,
                par_dispatch=1,
                mock_bf16=mock_bf16,
            )  # [M//tile_m, N//tile_n, 1] (tile: [tile_n, tile_k])
        elif weight_n == tile_n:  # only tile K
            # M K => M 1 K
            # K 1 => M 1 K

            # M K => M 1 K (reshape)
            # K 1 => M 1 K (DynOffchipLoad transposed)
            pass
        else:
            raise ValueError(f"[{node.name}] Only one of K or N can be tiled")

        # M N K => M N
        accum = BinaryMapAccum(
            graph=sub_g,
            in1=formatted_input,
            in2=formatted_weight,
            fn=map_accum_fn.Matmul(weight_transposed=True),
            init_fn=init_fn.Zero(
                shape=(tile_m, tile_n),
                dtype=formatted_input.stream.stream_dtype.tile_dtype,
            ),
            rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # Set input node: When the input is a placeholder, input node is empty

        # Set output stream
        sub_g.set_output_streams((accum,))

        # Add to Step Graph
        step_graph.merge_graph(aten_op=node.name, subgraph=sub_g)
    else:  # input ATen node is not placeholder
        pass


def linear(
    node: Node,
    step_graph: StepGraph,
    sub_g: SubGraph,
    index_vars: Dict[str, IndexVar],
    tile_config: Dict[IndexVar, int],
    input_tensors: Dict[str, torch.Tensor],
    mock_bf16: bool,
):
    # TODO: support bias & cases where both K and N are tiled

    # ============== Get input nodes and shapes ==============
    input_aten_node = node.args[0]  # _ ... _ M K
    weight_aten_node = node.args[1]  # K N

    input_metadata: TensorMetadata = input_aten_node.meta["tensor_meta"]
    input_node_shape_torch = list(input_metadata.shape)

    weight = input_tensors[weight_aten_node.name]
    weight_metadata: TensorMetadata = weight_aten_node.meta["tensor_meta"]

    # ============== Get the tile schedule ==============
    weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    weight_n = weight_metadata.shape[-2]

    tile_m = tile_config[index_vars[input_aten_node.name][-2]]
    tile_k = tile_config[index_vars[input_aten_node.name][-1]]
    tile_n = tile_config[index_vars[weight_aten_node.name][-2]]

    # Check whether if only one of K or N is tiled
    assert (
        weight_k == tile_k or weight_n == tile_n
    ), f"[{node.name}] Only one of K or N can be tiled"

    # Check whether the input has a dynamic dimension
    input_dynamic_dim = False
    for input_outer_dim in input_node_shape_torch[:-1]:
        if not isinstance(input_outer_dim, int):
            # print(f"input outer dim: {input_outer_dim} (type: {type(input_outer_dim)})") # torch.SymInt
            input_dynamic_dim = True
            break

    batch_static_tile = isinstance(tile_m, int)

    if batch_static_tile and input_dynamic_dim:
        linear_dyn_batch_static_tile(
            node, step_graph, sub_g, index_vars, tile_config, input_tensors, mock_bf16
        )
        return
    elif batch_static_tile and not input_dynamic_dim:
        assert (
            input_node_shape_torch[-2] % tile_m == 0
        ), f"[{node.name}] Input shape (input_node_shape_torch[-2]: {input_node_shape_torch[-2]}) must be divisible by tile_m ({tile_m})"
        outer_dims = input_node_shape_torch[:-2] + (
            input_node_shape_torch[-2] // tile_m,
        )
        # M K => M N K
        # K N => M N K
        raise NotImplementedError(f"[{node.name}]")
    else:
        raise NotImplementedError(
            f"[{node.name}] Only support case where batch tile size is static"
        )


def silu(
    node: Node,
    step_graph: StepGraph,
    sub_g: SubGraph,
    index_vars: Dict[str, IndexVar],
    tile_config: Dict[IndexVar, int],
    comp_bw: Dict[str, int],
    mock_bf16: bool,
):
    # Propagate the index variable
    if node.name not in index_vars:
        assert (
            node.args[0].name in index_vars
        ), f"[{node.name}] Index variable for {node.args[0].name} not fully propagated"

        index_vars[node.name] = index_vars[node.args[0].name]

    # Get the input shape
    input_metadata: TensorMetadata = node.args[0].meta["tensor_meta"]
    input_shape_torch = list(input_metadata.shape)

    # Generate the input stream
    input_index_var = index_vars[node.args[0].name]

    row_dim = input_index_var[-2]
    col_dim = input_index_var[-1]

    input_op = None
    if isinstance(tile_config[row_dim], int) and isinstance(tile_config[col_dim], int):
        input_op = MockStreamOp(
            stream=Stream(
                stream_dtype=Tile(
                    tile_dtype=Uint32(),
                    shape=(tile_config[row_dim], tile_config[col_dim]),
                ),
                shape=input_shape_torch[:-2]
                + (
                    input_shape_torch[-2] // tile_config[row_dim],
                    input_shape_torch[-1] // tile_config[col_dim],
                ),
            )
        )
    else:
        raise NotImplementedError(
            f"[{node.name}] Only support case where both row and col dimensions are tiled with static sizes"
        )

    silu_map = UnaryMap(
        graph=sub_g,
        input=input_op,
        fn=map_fn.Silu(),
        write_back_mu=False,
        compute_bw=comp_bw[node.name],
    )

    sub_g.set_input_nodes([(silu_map, 0)])
    sub_g.set_output_streams([silu_map])
