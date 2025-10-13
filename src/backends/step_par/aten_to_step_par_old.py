from typing import Dict, List, Optional, Tuple, Union
from torch import SymInt
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata

from graph.graph_par import StepGraph, SubGraph
from graph.dim import IndexVar
from step_py.datatype import Uint32
from step_py.functions import map_accum_fn, map_fn, init_fn
from step_py.ops import *

TILE_SIZE = 16


def determine_broadcasted_dim(
    tensor_shape: List[Union[SymInt, int]],
    broadcasted_shape: List[Union[SymInt, int]],
) -> List[int]:
    """
    A helper function to determine which dimensions are broadcasted.
    It returns the dimension being broadcasted.

    For example:
        - tensor_shape = [2, 4]
        - broadcasted_shape = [2, 3, 4]
        - return [1] (the vector (1D) dimension is broadcasted)

        - tensor_shape = [4]
        - broadcasted_shape = [2, 3, 4]
        - return [1, 2] (the vector (1D) and matrix (2D) dimensions)

    Intuitively, the return value is the index of the newly introduced dimensions
    where the index is counted from the right starting from 0.
    """
    broadcasted_dims = []

    # Iterate from the rightmost dimension
    tensor_idx = len(tensor_shape) - 1

    for i, dim in enumerate(reversed(broadcasted_shape)):
        if tensor_idx >= 0:
            # Check if dimensions match
            if tensor_shape[tensor_idx] != dim:
                raise ValueError(
                    f"Shape mismatch at dimension {len(broadcasted_shape) - 1 - i} (from right): "
                    f"tensor_shape has {tensor_shape[tensor_idx]} but broadcasted_shape has {dim}"
                )
            tensor_idx -= 1
        else:
            # This dimension doesn't exist in tensor_shape, so it's broadcasted
            broadcasted_dims.append(i)

    for broadcast_idx in range(len(broadcasted_shape) - 1, -1, -1):
        if tensor_idx >= 0:
            # Check if dimensions match
            if tensor_shape[tensor_idx] != broadcasted_shape[broadcast_idx]:
                raise ValueError(
                    f"Shape mismatch at dimension {broadcast_idx} (from right): "
                    f"tensor_shape has {tensor_shape[tensor_idx]} but broadcasted_shape has {broadcasted_shape[broadcast_idx]}"
                )
            tensor_idx -= 1
        else:
            # This dimension doesn't exist in tensor_shape, so it's broadcasted
            # Index from the right starting at 0
            dim_from_right = len(broadcasted_shape) - 1 - broadcast_idx
            broadcasted_dims.append(dim_from_right)

    return sorted(broadcasted_dims, reverse=True)


def visit_input_placeholder(
    node: Node,  # Input Placeholder
    broadcast_shape: List[Union[SymInt, int]],
    ref_stream: Optional[Union[StepOps, Tuple[StepOps, int]]],
    index_vars: Dict[str, IndexVar],
    par_config: Dict[IndexVar, int],
    input_tensors: Dict[str, List[torch.Tensor]],
    mock_bf16: bool,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """
    A visitor that's called when lowering ATen operators that have placeholder inputs.
    """
    assert node.op == "placeholder", f"[{node.name}] Expect a placeholder node"
    pass


def linear_dyn_batch(
    node: Node,
    step_graph: StepGraph,
    sub_g: SubGraph,
    index_vars: Dict[str, IndexVar],
    par_config: Dict[IndexVar, int],
    input_tensors: Dict[str, List[torch.Tensor]],
    mock_bf16: bool,
):
    """
    - Input: Contains a dynamic dim
    - Weight: Static size & Only one of K or N can be parallelized
    """
    # ============== Get input nodes and shapes ==============
    input_aten_node: Node = node.args[0]  # _ ... _ M K
    weight_aten_node = node.args[1]  # K N

    input_metadata: TensorMetadata = input_aten_node.meta["tensor_meta"]
    input_node_shape_torch = list(input_metadata.shape)

    weight = input_tensors[weight_aten_node.name]
    weight_metadata: TensorMetadata = weight_aten_node.meta["tensor_meta"]

    # ============== Get the parallelization factor ==============
    weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    weight_n = weight_metadata.shape[-2]

    par_m = par_config[index_vars[input_aten_node.name][-2]]
    par_k = par_config[index_vars[input_aten_node.name][-1]]
    par_n = par_config[index_vars[weight_aten_node.name][-2]]

    if par_n == 1:  # Parallelize K
        input_loaders = []

        if input_aten_node.op == "placeholder":
            # Load input
            tensor_shape_tiled = []
            for dim_size in input_node_shape_torch:
                if isinstance(dim_size, int):
                    tensor_shape_tiled.append(dim_size)
                else:
                    tensor_shape_tiled.append(DynDim(dim_size._sympy_()))

            tensor_shape_tiled[-1] = (tensor_shape_tiled[-1] // par_k) // TILE_SIZE
            tensor_shape_tiled[-2] = (tensor_shape_tiled[-2] // par_m) // TILE_SIZE

            for m_i in range(par_m):
                for k_i in range(par_k):
                    input_loaders.append(
                        DynLinearOffChipLoad(
                            input_tensor_name=f"{input_aten_node.name}_{m_i}_{k_i}",
                            tensor_shape_tiled=tuple(tensor_shape_tiled),
                            dtype=input_aten_node.meta["tensor_meta"].dtype,
                            tile_row=TILE_SIZE,
                            tile_col=TILE_SIZE,
                            par_dispatch=1,
                            mock_bf16=mock_bf16,
                        )  # [1, (M // par_m) // 16, (K // par_k) // 16]
                    )
        else:
            # mockstreamop
            raise NotImplementedError(
                f"[{node.name}] Only support placeholder input for now"
            )

        # As we only allow linear read of dynamically sized input tensors,
        # the input tensor is buffered to 1D by default

        # bufferize
        # [1, (M // par_m) // 16, (K // par_k) // 16] => [1, (M // par_m) // 16]
        bufferized_inputs = [
            Bufferize(
                graph=sub_g,
                input=input_loaders[m_i * par_k + k_i],
                rank=1,
            )
            for m_i in range(par_m)
            for k_i in range(par_k)
        ]

        # streamify (repeat 1D)
        # [1, (M // par_m) // 16] => [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16]
        formatted_input = [
            Streamify(
                graph=sub_g,
                input=bufferized_inputs[m_i * par_k + k_i],
                repeat_factor=[(weight_n // par_n) // TILE_SIZE],
                rank=1,
            )
            for m_i in range(par_m)
            for k_i in range(par_k)
        ]

        # Load weight
        # ref stream: [1, (M // par_m) // 16]
        # underlying weight: [N // par_n, K // par_k]
        # output stream: [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16]
        weight_loaders = [
            LinearOffChipLoadRef(
                graph=sub_g,
                ref=bufferized_inputs[k_i],
                underlying=input_tensors[weight_aten_node.name][n_i * par_k + k_i],
                stride=((weight_k // par_k) // TILE_SIZE, 1),
                out_shape_tiled=(
                    (weight_n // par_n) // TILE_SIZE,
                    (weight_k // par_k) // TILE_SIZE,
                ),
                tile_row=TILE_SIZE,
                tile_col=TILE_SIZE,
                par_dispatch=1,
                mock_bf16=mock_bf16,
            )
            for n_i in range(par_n)
            for k_i in range(par_k)
        ]

        # binarymapaccum (matmul): formatted_input x weight_loaders
        # input streams: [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16] x [par_m, par_k]
        # weight streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m, par_k]
        accum = [
            BinaryMapAccum(
                graph=sub_g,
                in1=formatted_input[m_i * par_k + k_i],
                in2=weight_loaders[k_i],
                fn=map_accum_fn.Matmul(weight_transposed=True),
                init_fn=init_fn.Zero(
                    shape=(TILE_SIZE, TILE_SIZE),
                    dtype=formatted_input[
                        m_i * par_k + k_i
                    ].stream.stream_dtype.tile_dtype,
                ),
                rank=1,
                write_back_mu=False,
                compute_bw=2 * TILE_SIZE * TILE_SIZE * TILE_SIZE,  # 2 MNK
            )
            for m_i in range(par_m)
            for k_i in range(par_k)
        ]

        # reduction tree
        # input streams:  [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m, par_k]
        # weight streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m]

        final_outputs = []
        for m_i in range(par_m):
            current_list = accum[m_i * par_k : (m_i + 1) * par_k]
            while len(current_list) > 1:
                next_list = []

                for i in range(0, len(current_list), 2):
                    if i + 1 < len(current_list):
                        next_list.append(
                            BinaryMap(
                                graph=sub_g,
                                in1=current_list[i],
                                in2=current_list[i + 1],
                                fn=map_fn.Add(),
                                write_back_mu=False,
                                compute_bw=TILE_SIZE * TILE_SIZE,  # 2 MNK
                            )
                        )
                    else:
                        # If odd number of elements, carry the last one forward
                        next_list.append(current_list[i])

                current_list = next_list

            final_outputs.append(current_list[0])

        assert len(final_outputs) == par_m

        # register output stream
        # output streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m]
        sub_g.set_output_streams([[final_outputs[m_i] for m_i in range(par_m)]])

        # Add to Step Graph
        step_graph.merge_graph(aten_op=node.name, subgraph=sub_g)
    elif par_k == 1:  # Parallelize N
        raise NotImplementedError(f"TODO [{node.name}]")
    else:
        raise NotImplementedError(f"[{node.name}]")


def linear(
    node: Node,
    step_graph: StepGraph,
    sub_g: SubGraph,
    index_vars: Dict[str, IndexVar],
    par_config: Dict[IndexVar, int],
    input_tensors: Dict[str, List[torch.Tensor]],
    mock_bf16: bool,
):
    """
    - Input tensor shape: _ ... _ M K (Can contain dynamic dim)
    - Weight tensor shape: N K
    """
    # TODO: support bias & cases where both K and N are tiled

    # ============== Get input nodes and shapes ==============
    input_aten_node = node.args[0]
    weight_aten_node = node.args[1]

    input_metadata: TensorMetadata = input_aten_node.meta["tensor_meta"]
    input_tensor_shape = list(input_metadata.shape)  # _ ... _ M K

    weight_metadata: TensorMetadata = weight_aten_node.meta["tensor_meta"]
    weight_tensor_shape = list(weight_metadata.shape)  # N K

    # ============== Get the parallelization factor ==============
    weight = input_tensors[weight_aten_node.name]
    weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    weight_n = weight_metadata.shape[-2]

    par_m = par_config[index_vars[input_aten_node.name][-2]]
    par_k = par_config[index_vars[input_aten_node.name][-1]]
    par_n = par_config[index_vars[weight_aten_node.name][-2]]

    # Check whether if only one of K or N is parallelized
    assert (
        par_k == 1 or par_n == 1
    ), f"[{node.name}] Only one of K or N can be parallelized"

    # Check whether the input has a dynamic dimension
    input_dynamic_dim = False
    for input_outer_dim in input_node_shape_torch[:-1]:
        if not isinstance(input_outer_dim, int):
            # print(f"input outer dim: {input_outer_dim} (type: {type(input_outer_dim)})") # torch.SymInt
            input_dynamic_dim = True
            break

    if input_dynamic_dim:
        linear_dyn_batch(
            node, step_graph, sub_g, index_vars, par_config, input_tensors, mock_bf16
        )
        return
    else:
        # M K => M N K
        # K N => M N K
        raise NotImplementedError(f"[{node.name}]")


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
