from typing import Set, Tuple, Optional, List
from step_py.ops import StepOps


class SubGraph:
    """
    The class expressing the STeP graph for each ATen node.
    There will be an instance of this class corresponding to each ATen node which will
    together consist the entire STeP graph (class `StepGraph`) of a model.
    """

    _input_nodes: Set[StepOps]  # Ops that have `InputPlaceholder` as its input
    _edges: List[Tuple[StepOps, StepOps]]  # List of edges in the subgraph
    _output_nodes: Optional[
        Tuple[StepOps, ...]
    ]  # The nodes that produces the output streams
    # We use a tuple as there are ATen operators that output multiple tensors

    def __init__(self):
        self._input_nodes: Set[StepOps] = set()
        self._edges: List[Tuple[StepOps, StepOps]] = []
        self._output_nodes: Optional[Tuple[StepOps, ...]] = None


class StepGraph:
    """
    The class expressing the STeP graph for a model.

    The graph is captured by storing STeP subgraphs for each ATen node in the graph
    and a table encoding the connection between the subgraphs.
    One can construct a DiGraph from this information through the `construct_graph`
    function.
    """

    inputs: Set[StepOps]
    subgraphs: dict[str, SubGraph]  # A dictionary of {ATen op : STeP subgraph}
    eval_table: dict[
        str, Tuple[StepOps, ...]
    ]  # A dictionary that encodes the nodes in the STeP subgraph that streams out
    # the results for every evaluated ATen nodes.
    bypass: dict[str, Tuple[str, Optional[int]]]
    outputs: Set[StepOps]

    def __init__(self):
        self.inputs: Set[StepOps] = set()
        self.subgraphs: dict[str, SubGraph] = {}
        self.eval_table: dict[str, Tuple[GraphNode, ...]] = {}
        self.bypass: dict[str, Tuple[str, Optional[int]]] = {}
        self.outputs: Set[Output] = set()
