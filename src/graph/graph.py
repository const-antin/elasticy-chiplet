from typing import Set, Tuple, Optional, List, Union
from step_py.ops import MockStreamOp, StepOps


class SubGraph:
    """
    The class expressing the STeP graph for each ATen node.
    There will be an instance of this class corresponding to each ATen node which will
    together consist the entire STeP graph (class `StepGraph`) of a model.
    """

    _input_nodes: Set[
        Tuple[StepOps, int]
    ]  # Ops that take in streams from other subgraphs.
    # The int is the index in the args
    # The fields that specify the input streams from other subgraphs (e.g., _input, ref)
    # will be replaced by the actual `Union[StepOps, Tuple[StepOps, int]]` when subgraphs
    # are merged together via `StepGraph.construct_graph`
    _edges: List[Tuple[StepOps, StepOps]]  # List of edges in the subgraph
    _output_streams: Tuple[
        Union[StepOps, Tuple[StepOps, int]], ...
    ]  # The nodes that produces the output streams
    # We use a tuple as there are ATen operators that output multiple tensors

    def __init__(self):
        self._input_nodes: Set[Tuple[StepOps, int]] = set()
        self._edges: List[Tuple[StepOps, StepOps]] = []
        self._output_streams: Tuple[StepOps, ...] = ()

    def add_edge(self, src: StepOps, dst: StepOps):
        if isinstance(src, MockStreamOp):
            self._input_nodes.add(dst)
        else:
            self._edges.append((src, dst))

    def set_output_streams(
        self, output_streams: Tuple[Union[StepOps, Tuple[StepOps, int]], ...]
    ):
        self._output_streams = output_streams

    def set_input_nodes(self, input_nodes: Set[Tuple[StepOps, int]]):
        self._input_nodes = input_nodes

    @property
    def output_streams(self) -> Tuple[Union[StepOps, Tuple[StepOps, int]], ...]:
        return self._output_streams

    @property
    def input_nodes(self) -> Set[StepOps]:
        return self._input_nodes

    @property
    def edges(self) -> List[Tuple[StepOps, StepOps]]:
        return self._edges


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
        str, Tuple[Union[StepOps, Tuple[StepOps, int]], ...]
    ]  # A dictionary that encodes the nodes in the STeP subgraph that streams out
    # the results for every evaluated ATen nodes.
    bypass: dict[str, Tuple[str, Optional[int]]]
    outputs: Set[StepOps]

    def __init__(self):
        self.inputs: Set[StepOps] = set()
        self.subgraphs: dict[str, SubGraph] = {}
        self.eval_table: dict[str, Tuple[Union[StepOps, Tuple[StepOps, int]], ...]] = {}
        self.bypass: dict[str, Tuple[str, Optional[int]]] = {}
        self.outputs: Set[StepOps] = set()

    def merge_graph(self, subgraph: SubGraph, aten_op: str):
        self.eval_table[aten_op] = subgraph.output_streams
        self.subgraphs[aten_op] = subgraph
