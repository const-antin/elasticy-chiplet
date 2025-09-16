from typing import Set, Tuple, Optional, List, Union

from networkx import MultiDiGraph
from step_py.ops import DynOffChipStore, MockStreamOp, StepOps


class SubGraph:
    """
    The class expressing the STeP graph for each ATen node.
    There will be an instance of this class corresponding to each ATen node which will
    together consist the entire STeP graph (class `StepGraph`) of a model.

    Steps to construct a SubGraph:
    1. Pass in an SubGraph instance to each op.
        This will call the add_edge method of the SubGraph instance to add the edge.
    2. Once the ops are all added to the SubGraph, set the input nodes using the set_input_nodes method.
    3. Set the output streams using the set_output_streams method.
    """

    _input_nodes: List[StepOps]
    # Ops that contain MockStreamOp in the list returned by the input_list method
    # The MockStreamOp will contain the ATen op name, which will be used to index the
    # Dict[str, Union[StepOps, Tuple[StepOps, int]]] structure in the StepGraph class
    # to replace the input field with the actual stream (Union[StepOps, Tuple[StepOps, int]])
    # using the replace_input method.
    _edges: List[Tuple[StepOps, StepOps]]  # List of edges in the subgraph
    _output_streams: List[
        List[Union[StepOps, Tuple[StepOps, int]]]
    ]  # The nodes that produces the output streams
    # We use a tuple as there are ATen operators that output multiple tensors.
    # Each element in the tuple is also a tuple to express parallelization.

    def __init__(self):
        self._input_nodes: List[StepOps] = ()
        self._edges: List[Tuple[StepOps, StepOps]] = []
        self._output_streams: List[List[Union[StepOps, Tuple[StepOps, int]]]] = []

    def add_edge(self, src: StepOps, dst: StepOps):
        if isinstance(src, MockStreamOp):
            self._input_nodes.append(dst)
        else:
            self._edges.append((src, dst))

    def set_output_streams(
        self, output_streams: List[List[Union[StepOps, Tuple[StepOps, int]]]]
    ):
        self._output_streams = output_streams

    def set_input_nodes(self, input_nodes: List[StepOps]):
        self._input_nodes = input_nodes

    @property
    def output_streams(self) -> List[List[Union[StepOps, Tuple[StepOps, int]]]]:
        return self._output_streams

    @property
    def input_nodes(self) -> List[StepOps]:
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
        str, List[List[Union[StepOps, Tuple[StepOps, int]]]]
    ]  # A dictionary that encodes the nodes in the STeP subgraph that streams out
    # the results for every evaluated ATen nodes.
    bypass: dict[str, Tuple[str, Optional[int]]]
    outputs: List[StepOps]
    # For every subgraph in `self.subgraphs`, ops in the `input_nodes` will have MockStreamOp
    # as one of their inputs, whhich will be resolved using the eval_table.
    # Same for ops in `self.outputs`.

    def __init__(self):
        self.inputs: Set[StepOps] = set()
        self.subgraphs: dict[str, SubGraph] = {}
        self.eval_table: dict[str, List[List[Union[StepOps, Tuple[StepOps, int]]]]] = {}
        self.bypass: dict[str, Tuple[str, Optional[int]]] = {}
        self.outputs: List[StepOps] = []

    def merge_graph(self, subgraph: SubGraph, aten_op: str):
        self.eval_table[aten_op] = subgraph.output_streams
        self.subgraphs[aten_op] = subgraph

    def register_output(self, outputs: List[StepOps]):
        self.outputs.extend(outputs)

    def resolve_placeholders(self, node: StepOps) -> List[Tuple[StepOps, StepOps]]:
        new_edges = []
        for input_stream in node.input_list:
            if isinstance(input_stream, MockStreamOp):
                # Look up the eval_table for the ATen op name
                eval_table_entry = self.eval_table[input_stream._aten_op_name][0]

                # Replace the MockStreamOp with the actual stream
                node.replace_input(org_input=input_stream, new_input=eval_table_entry)
                new_edges.append((eval_table_entry, node))

        return new_edges

    def construct_graph(self) -> MultiDiGraph:
        graph = MultiDiGraph()

        edges_to_add = []

        for subgraph in self.subgraphs.values():
            # Connect the subgraph with the existing nodes in the graph
            for input_node in subgraph.input_nodes:
                new_edges = self.resolve_placeholders(input_node)
                # no need to delete edge from MockStreamOp to the input node as we don't
                # add an edge if the src is a MockStreamOp (refer to `add_edge` method in `SubGraph` class)
                edges_to_add.extend(new_edges)

            edges_to_add.extend(subgraph.edges)

        for output in self.outputs:
            new_edges = self.resolve_placeholders(output)
            edges_to_add.extend(new_edges)

        graph.add_edges_from(edges_to_add)

        return graph

    def get_dyn_output_name(self) -> List[str]:
        return [
            output.store_file_name
            for output in self.outputs
            if isinstance(output, DynOffChipStore)
        ]
