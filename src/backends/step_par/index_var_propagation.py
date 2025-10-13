"""Index variable propagation for tracking tensor dimensions across graph operations."""

from typing import Dict, List
from graph.dim import IndexVar
from torch import Node
import torch


class IndexVarPropagation:
    """Tracks the propagation of index variables through computational graph nodes.

    This class maintains a mapping from node names to their associated index variables,
    which represent the dimensions of tensors at each node in the computation graph.
    It's used during graph lowering to track how tensor dimensions transform through
    operations and apply parallelization and tiling schedules.

    Attributes:
        index_vars: Dictionary mapping node names to lists of IndexVars that
            correspond to each dimension of the tensor at that node.

    TODO:
        We assume the index variables of the inputs are all evaluates by the time
        we need to propagate the index variables to the output of a node.
        If this assumption does not hold, we error out, but this can be relaxed
        in the future by visiting the input nodes recursively in such cases.
    """

    def __init__(self, placeholder_index_vars: Dict[str, List[IndexVar]]):
        """Initialize the IndexVarPropagation with placeholder mappings.

        Args:
            placeholder_index_vars: Initial mapping from placeholder node names
                (typically input tensors and weights) to their associated IndexVars.
                This establishes the index variables for the graph's input nodes.
        """
        self.index_vars: Dict[str, List[IndexVar]] = dict(placeholder_index_vars)

    def is_propagated(self, node_name: str) -> bool:
        """Check if index variables have been propagated for a given node."""
        return node_name in self.index_vars

    def propagate(self, node: Node):
        """Propagate index variables through the given node based on its operation type."""
        match node.target:
            case torch.ops.aten.linear.default:
                self.linear_default(node)
            case torch.ops.aten.mul.Tensor:
                self._broadcastable_binary(node)
            case torch.ops.aten.silu.default:
                self._unary_elementwise(node)

    def _broadcastable_binary(self, node: Node):
        """TODO: support broadcasting (for now, we assume the shapes are the same)
        https://docs.pytorch.org/docs/stable/notes/broadcasting.html"""
        in0_name = node.args[0].name
        in1_name = node.args[1].name
        assert (
            in0_name in self.index_vars
        ), f"[{node.name}] Index variable for {in0_name} not fully propagated"
        assert (
            in1_name in self.index_vars
        ), f"[{node.name}] Index variable for {in1_name} not fully propagated"

        assert (
            self.index_vars[in0_name] == self.index_vars[in1_name]
        ), f"[{node.name}] Index variables for {in0_name} and {in1_name} are different.\
            This will be relaxed once the broadcasting logic is added."

        self.index_vars[node.name] = self.index_vars[in0_name]

    def _unary_elementwise(self, node: Node):
        """Unary elementwise operation that do not change the tensor shape"""
        in_name = node.args[0].name
        assert (
            in_name in self.index_vars
        ), f"[{node.name}] Index variable for {in_name} not fully propagated"

        self.index_vars[node.name] = self.index_vars[in_name]

    def linear_default(self, node: Node):
        """torch.ops.aten.linear.default"""
        in_name = node.args[0].name
        w_name = node.args[1].name
        assert (
            in_name in self.index_vars
        ), f"[{node.name}] Index variable for {in_name} not fully propagated"
        assert (
            w_name in self.index_vars
        ), f"[{node.name}] Index variable for {w_name} not fully propagated"

        # Note the linear op stores the weight as [N, K]
        self.index_vars[node.name] = self.index_vars[in_name][:-1] + [
            self.index_vars[w_name][-2]
        ]
