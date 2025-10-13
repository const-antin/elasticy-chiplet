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


class AtenToStepLowering:
    """Lowers ATen operations to Step parallel operations."""

    step_graph: StepGraph
    index_vars: Dict[str, List[IndexVar]]
    par_config: Dict[IndexVar, int]
    input_tensors: Dict[str, List[torch.Tensor]]
    mock_bf16: bool
    tile_size: int

    def __init__(
        self,
        index_vars: Dict[str, List[IndexVar]],
        par_config: Dict[IndexVar, int],
        input_tensors: Dict[str, List[torch.Tensor]],
        mock_bf16: bool,
        tile_size: int = 16,
    ):  # pylint: disable=too-many-positional-arguments, too-many-arguments
        self.step_graph = StepGraph()
        self.index_vars = index_vars
        self.par_config = par_config
        self.input_tensors = input_tensors
        self.mock_bf16 = mock_bf16
        self.tile_size = tile_size

    def lower_node(self, node: Node):
        """Dispatch to appropriate lowering method based on node target."""
        match node.op:
            case "placeholder":
                # Input will be instantiated by the op consuming it
                return
            case "call_function":
                match node.target:
                    case torch.ops.aten.linear.default:
                        self.linear_default(node)
                    case torch.ops.aten.silu.default:
                        self.silu_default(node)
                    case torch.ops.aten.mul.Tensor:
                        self.mul_tensor(node)
                    case _:
                        raise ValueError(f"Unsupported operation: {node.target}")
            case "output":
                pass
            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    def visit_input_placeholder(
        self,
        node: Node,  # Input Placeholder
        broadcasted_index_vars: List[IndexVar],
        ref_stream: Optional[Union[StepOps, Tuple[StepOps, int]]],
    ) -> List[Union[StepOps, Tuple[StepOps, int]]]:
        """Lower an input placeholder node
        - If the node requires a reference stream (e.g., LinearOffChipLoadRef),
          it will use the provided ref_stream.
        - We return a list as the input may be sharded for parallelization."""

        # Determine which dimension is getting broadcasted
        broadcasted_dims: List[int] = self.determine_broadcasted_dim(
            self.index_vars[node.name], broadcasted_index_vars
        )

        if len(broadcasted_dims) == 1:  # only broadcasting a single dim
            pass

        return []

    def create_mock_stream(
        self, node: Node
    ) -> List[Union[StepOps, Tuple[StepOps, int]]]:
        """This used when the input node is another ATen op instead of a placeholder."""
        return []

    def linear_default(self, node: Node):
        """
        Lower torch.ops.aten.linear.default
        - Input tensor shape: _ ... _ M K (Can contain dynamic dim)
        - Weight tensor shape: N K
        """
        # TODO: support bias & cases where both K and N are tiled

        # ============== Get input nodes and shapes ==============
        input_aten_node: Node = node.args[0]
        weight_aten_node: Node = node.args[1]

        # input_tensor_shape = input_aten_node.meta["tensor_meta"].shape  # _ ... _ M K
        # weight_tensor_shape = weight_aten_node.meta["tensor_meta"].shape  # N K

        input_stream: List[Union[StepOps, Tuple[StepOps, int]]] = []
        if input_aten_node.op == "placeholder":
            broadcasted_input_index_vars: List[IndexVar] = self.index_vars[
                input_aten_node.name
            ][:-1] + [
                self.index_vars[weight_aten_node.name][-2],
                self.index_vars[input_aten_node.name][-1],
            ]
            input_stream.extend(
                self.visit_input_placeholder(
                    input_aten_node, broadcasted_input_index_vars, None
                )
            )
        else:
            input_stream.extend(self.create_mock_stream(input_aten_node))

    #     # ============== Get the parallelization factor ==============
    #     weight = self.input_tensors[weight_aten_node.name]
    #     weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    #     weight_n = weight_metadata.shape[-2]

    #     par_m = self.par_config[self.index_vars[input_aten_node.name][-2]]
    #     par_k = self.par_config[self.index_vars[input_aten_node.name][-1]]
    #     par_n = self.par_config[self.index_vars[weight_aten_node.name][-2]]

    #     # Check whether if only one of K or N is parallelized
    #     assert (
    #         par_k == 1 or par_n == 1
    #     ), f"[{node.name}] Only one of K or N can be parallelized"

    #     # Check whether the input has a dynamic dimension
    #     input_dynamic_dim = False
    #     for input_outer_dim in input_tensor_shape[:-1]:
    #         if not isinstance(input_outer_dim, int):
    #             input_dynamic_dim = True
    #             break

    #     if input_dynamic_dim:
    #         self._linear_dyn_batch(node, sub_g)
    #     else:
    #         # M K => M N K
    #         # K N => M N K
    #         raise NotImplementedError(f"[{node.name}]")

    # def _linear_dyn_batch(self, node: Node):
    #     """
    #     - Input: Contains a dynamic dim
    #     - Weight: Static size & Only one of K or N can be parallelized
    #     """
    #     # ============== Get input nodes and shapes ==============
    #     input_aten_node: Node = node.args[0]  # _ ... _ M K
    #     weight_aten_node = node.args[1]  # K N

    #     input_metadata: TensorMetadata = input_aten_node.meta["tensor_meta"]
    #     input_node_shape_torch = list(input_metadata.shape)

    #     weight = self.input_tensors[weight_aten_node.name]
    #     weight_metadata: TensorMetadata = weight_aten_node.meta["tensor_meta"]

    #     # ============== Get the parallelization factor ==============
    #     weight_k = weight_metadata.shape[-1]  # For linear, weight is stored as [N, K]
    #     weight_n = weight_metadata.shape[-2]

    #     par_m = self.par_config[self.index_vars[input_aten_node.name][-2]]
    #     par_k = self.par_config[self.index_vars[input_aten_node.name][-1]]
    #     par_n = self.par_config[self.index_vars[weight_aten_node.name][-2]]

    #     if par_n == 1:  # Parallelize K
    #         input_loaders = []

    #         if input_aten_node.op == "placeholder":
    #             # Load input
    #             tensor_shape_tiled = []
    #             for dim_size in input_node_shape_torch:
    #                 if isinstance(dim_size, int):
    #                     tensor_shape_tiled.append(dim_size)
    #                 else:
    #                     tensor_shape_tiled.append(DynDim(dim_size._sympy_()))

    #             tensor_shape_tiled[-1] = (
    #                 tensor_shape_tiled[-1] // par_k
    #             ) // self.tile_size
    #             tensor_shape_tiled[-2] = (
    #                 tensor_shape_tiled[-2] // par_m
    #             ) // self.tile_size

    #             for m_i in range(par_m):
    #                 for k_i in range(par_k):
    #                     input_loaders.append(
    #                         DynLinearOffChipLoad(
    #                             input_tensor_name=f"{input_aten_node.name}_{m_i}_{k_i}",
    #                             tensor_shape_tiled=tuple(tensor_shape_tiled),
    #                             dtype=input_aten_node.meta["tensor_meta"].dtype,
    #                             tile_row=self.tile_size,
    #                             tile_col=self.tile_size,
    #                             par_dispatch=1,
    #                             mock_bf16=self.mock_bf16,
    #                         )  # [1, (M // par_m) // 16, (K // par_k) // 16]
    #                     )
    #         else:
    #             # mockstreamop
    #             raise NotImplementedError(
    #                 f"[{node.name}] Only support placeholder input for now"
    #             )

    #         # As we only allow linear read of dynamically sized input tensors,
    #         # the input tensor is buffered to 1D by default

    #         # bufferize
    #         # [1, (M // par_m) // 16, (K // par_k) // 16] => [1, (M // par_m) // 16]
    #         bufferized_inputs = [
    #             Bufferize(
    #                 graph=sub_g,
    #                 input=input_loaders[m_i * par_k + k_i],
    #                 rank=1,
    #             )
    #             for m_i in range(par_m)
    #             for k_i in range(par_k)
    #         ]

    #         # streamify (repeat 1D)
    #         # [1, (M // par_m) // 16] => [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16]
    #         formatted_input = [
    #             Streamify(
    #                 graph=sub_g,
    #                 input=bufferized_inputs[m_i * par_k + k_i],
    #                 repeat_factor=[(weight_n // par_n) // self.tile_size],
    #                 rank=1,
    #             )
    #             for m_i in range(par_m)
    #             for k_i in range(par_k)
    #         ]

    #         # Load weight
    #         # ref stream: [1, (M // par_m) // 16]
    #         # underlying weight: [N // par_n, K // par_k]
    #         # output stream: [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16]
    #         weight_loaders = [
    #             LinearOffChipLoadRef(
    #                 graph=sub_g,
    #                 ref=bufferized_inputs[k_i],
    #                 underlying=self.input_tensors[weight_aten_node.name][
    #                     n_i * par_k + k_i
    #                 ],
    #                 stride=((weight_k // par_k) // self.tile_size, 1),
    #                 out_shape_tiled=(
    #                     (weight_n // par_n) // self.tile_size,
    #                     (weight_k // par_k) // self.tile_size,
    #                 ),
    #                 tile_row=self.tile_size,
    #                 tile_col=self.tile_size,
    #                 par_dispatch=1,
    #                 mock_bf16=self.mock_bf16,
    #             )
    #             for n_i in range(par_n)
    #             for k_i in range(par_k)
    #         ]

    #         # binarymapaccum (matmul): formatted_input x weight_loaders
    #         # input streams: [1, (M // par_m) // 16, (N // par_n) // 16, (K // par_k) // 16] x [par_m, par_k]
    #         # weight streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m, par_k]
    #         accum = [
    #             BinaryMapAccum(
    #                 graph=sub_g,
    #                 in1=formatted_input[m_i * par_k + k_i],
    #                 in2=weight_loaders[k_i],
    #                 fn=map_accum_fn.Matmul(weight_transposed=True),
    #                 init_fn=init_fn.Zero(
    #                     shape=(self.tile_size, self.tile_size),
    #                     dtype=formatted_input[
    #                         m_i * par_k + k_i
    #                     ].stream.stream_dtype.tile_dtype,
    #                 ),
    #                 rank=1,
    #                 write_back_mu=False,
    #                 compute_bw=2
    #                 * self.tile_size
    #                 * self.tile_size
    #                 * self.tile_size,  # 2 MNK
    #             )
    #             for m_i in range(par_m)
    #             for k_i in range(par_k)
    #         ]

    #         # reduction tree
    #         # input streams:  [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m, par_k]
    #         # weight streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m]

    #         final_outputs = []
    #         for m_i in range(par_m):
    #             current_list = accum[m_i * par_k : (m_i + 1) * par_k]
    #             while len(current_list) > 1:
    #                 next_list = []

    #                 for i in range(0, len(current_list), 2):
    #                     if i + 1 < len(current_list):
    #                         next_list.append(
    #                             BinaryMap(
    #                                 graph=sub_g,
    #                                 in1=current_list[i],
    #                                 in2=current_list[i + 1],
    #                                 fn=map_fn.Add(),
    #                                 write_back_mu=False,
    #                                 compute_bw=self.tile_size * self.tile_size,  # 2 MNK
    #                             )
    #                         )
    #                     else:
    #                         # If odd number of elements, carry the last one forward
    #                         next_list.append(current_list[i])

    #                 current_list = next_list

    #             final_outputs.append(current_list[0])

    #         assert len(final_outputs) == par_m

    #         # register output stream
    #         # output streams: [1, (M // par_m) // 16, (N // par_n) // 16] x [par_m]
    #         sub_g.set_output_streams([[final_outputs[m_i] for m_i in range(par_m)]])

    #         # Add to Step Graph
    #         self.step_graph.merge_graph(aten_op=node.name, subgraph=sub_g)
    #     elif par_k == 1:  # Parallelize N
    #         raise NotImplementedError(f"TODO [{node.name}]")
    #     else:
    #         raise NotImplementedError(f"[{node.name}]")

    def silu_default(self, node: Node):
        """Lower torch.ops.aten.silu.default"""
        # Get the input shape
        input_metadata: TensorMetadata = node.args[0].meta["tensor_meta"]
        input_shape_torch = list(input_metadata.shape)

        # Generate the input stream
        input_index_var = self.index_vars[node.args[0].name]

        row_dim = input_index_var[-2]
        col_dim = input_index_var[-1]

        input_op = None
        if isinstance(self.par_config[row_dim], int) and isinstance(
            self.par_config[col_dim], int
        ):
            input_op = MockStreamOp(
                stream=Stream(
                    stream_dtype=Tile(
                        tile_dtype=Uint32(),
                        shape=(self.par_config[row_dim], self.par_config[col_dim]),
                    ),
                    shape=input_shape_torch[:-2]
                    + (
                        input_shape_torch[-2] // self.par_config[row_dim],
                        input_shape_torch[-1] // self.par_config[col_dim],
                    ),
                )
            )
        else:
            raise NotImplementedError(
                f"[{node.name}] Only support case where both row and col dimensions are tiled with static sizes"
            )

        # TODO: Compute bandwidth should be configurable
        compute_bw = self.tile_size * self.tile_size  # placeholder value

        silu_map = UnaryMap(
            graph=sub_g,
            input=input_op,
            fn=map_fn.Silu(),
            write_back_mu=False,
            compute_bw=compute_bw,
        )

        sub_g.set_input_nodes([(silu_map, 0)])
        sub_g.set_output_streams([silu_map])

    def mul_tensor(self, node: Node):
        """Lower torch.ops.aten.mul.Tensor"""
        # TODO: Implement this lowering
        raise NotImplementedError(
            f"[{node.name}] mul.Tensor lowering not yet implemented"
        )

    # ============== Helper Functions ==============
    def determine_broadcasted_dim(
        self,
        input_index_var: List[IndexVar],
        broadcasted_index_var: List[IndexVar],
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

        assert all(
            iv in broadcasted_index_var for iv in input_index_var
        ), "input_index_var must be a subset of broadcasted_index_var"

        broadcasted_dims = []

        # Iterate from the rightmost dimension
        tensor_idx = len(input_index_var) - 1

        for i, dim in enumerate(reversed(broadcasted_index_var)):
            if tensor_idx >= 0:
                if input_index_var[tensor_idx] != dim:
                    # This is a broadcasted dimension
                    broadcasted_dims.append(i)
                else:  # Move on to the next dim to compare
                    tensor_idx -= 1
            else:  # Outer dimension broadcast
                broadcasted_dims.append(i)

        return broadcasted_dims
