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

    _input_nodes: dict[
        str, List[StepOps]
    ]  # name of the source aten op -> list of destination ops for each output
    # The destination ops can contain MockStreamOp where the aten_op_name is the name of the source aten op.
    # The MockStreamOp will contain the ATen op name, which will be used to index the
    # eval_table in the StepGraph class to replace the input field with
    # the actual stream (Union[StepOps, Tuple[StepOps, int]]) using the replace_input method.
    _edges: List[Tuple[StepOps, StepOps]]  # List of edges in the subgraph
    _output_streams: List[
        List[Union[StepOps, Tuple[StepOps, int]]]
    ]  # The nodes that produces the output streams
    # We use a tuple as there are ATen operators that output multiple tensors.
    # Each element in the tuple is also a tuple to express parallelization.

    def __init__(self):
        self._input_nodes: dict[str, List[StepOps]] = {}
        self._edges: List[Tuple[StepOps, StepOps]] = []
        self._output_streams: List[List[Union[StepOps, Tuple[StepOps, int]]]] = []

    def add_edge(self, src: StepOps, dst: StepOps):
        if isinstance(src, MockStreamOp):
            if src._aten_op_name not in self._input_nodes:
                self._input_nodes[src._aten_op_name] = [dst]
            else:
                self._input_nodes[src._aten_op_name].append(dst)
        else:
            self._edges.append((src, dst))

    def set_output_streams(
        self, output_streams: List[List[Union[StepOps, Tuple[StepOps, int]]]]
    ):
        self._output_streams = output_streams

    def set_input_nodes(self, input_nodes: dict[str, List[StepOps]]):
        self._input_nodes = input_nodes

    @property
    def output_streams(self) -> List[List[Union[StepOps, Tuple[StepOps, int]]]]:
        return self._output_streams

    @property
    def input_nodes(self) -> dict[str, List[StepOps]]:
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
    outputs: dict[str, List[StepOps]]
    # For every subgraph in `self.subgraphs`, ops in the `input_nodes` will have MockStreamOp
    # as one of their inputs, whhich will be resolved using the eval_table.
    # Same for ops in `self.outputs`.

    def __init__(self):
        self.inputs: Set[StepOps] = set()
        self.subgraphs: dict[str, SubGraph] = {}
        self.eval_table: dict[str, List[List[Union[StepOps, Tuple[StepOps, int]]]]] = {}
        self.bypass: dict[str, Tuple[str, Optional[int]]] = {}
        self.outputs: dict[str, List[StepOps]] = {}

    def merge_graph(self, subgraph: SubGraph, aten_op: str):
        self.eval_table[aten_op] = subgraph.output_streams
        self.subgraphs[aten_op] = subgraph

    def register_output(self, outputs: dict[str, List[StepOps]]):
        self.outputs.update(outputs)

    def resolve_placeholders(
        self, src_aten_op: str, nodes: List[StepOps]
    ) -> List[Tuple[StepOps, StepOps]]:
        output_stream_idx = 0
        new_edges = []

        old_input_list = []
        for idx, node_i in enumerate(nodes):
            mock_stream = None
            for input_stream in node_i.input_list:
                input_stream: Union[StepOps, Tuple[StepOps, int]]

                if isinstance(input_stream, MockStreamOp):
                    mock_stream = input_stream

                    break

            assert (
                mock_stream is not None
            ), "Expected at least one MockStreamOp in the input list"

            old_input_list.append(mock_stream)

            if idx == 0:
                output_stream_idx = mock_stream._output_idx

            assert (
                input_stream._output_idx == output_stream_idx
            ), "Expected all nodesd to have the same output stream index"

        new_input_list: List[Union[StepOps, Tuple[StepOps, int]]] = self.eval_table[
            src_aten_op
        ][output_stream_idx]

        for node_with_placeholder, new_input_stream, mock_stream_op in zip(
            nodes, new_input_list, old_input_list
        ):
            node_with_placeholder: StepOps
            new_input_stream: Union[StepOps, Tuple[StepOps, int]]
            mock_stream_op: MockStreamOp

            # Replace the MockStreamOp with the actual stream
            node_with_placeholder.replace_input(
                org_input=mock_stream_op, new_input=new_input_stream
            )

            new_input_node = (
                new_input_stream
                if isinstance(new_input_stream, StepOps)
                else new_input_stream[0]
            )
            new_edges.append((new_input_node, node_with_placeholder))

        return new_edges

    def construct_graph(self) -> MultiDiGraph:
        graph = MultiDiGraph()

        edges_to_add = []

        for aten_op, subgraph in self.subgraphs.items():
            # Connect the subgraph with the existing nodes in the graph
            for src_aten_op, input_node_list in subgraph.input_nodes.items():
                input_node_list: List[StepOps]
                new_edges = self.resolve_placeholders(src_aten_op, input_node_list)
                # no need to delete edge from MockStreamOp to the input node as we don't
                # add an edge if the src is a MockStreamOp (refer to `add_edge` method in `SubGraph` class)
                edges_to_add.extend(new_edges)

            edges_to_add.extend(subgraph.edges)

        for src_aten_op, output_node_list in self.outputs.items():
            output_node_list: List[StepOps]
            new_edges = self.resolve_placeholders(src_aten_op, output_node_list)
            edges_to_add.extend(new_edges)

        graph.add_edges_from(edges_to_add)

        return graph

    def get_dyn_output_name(self) -> List[str]:
        return [
            output.store_file_name
            for output in self.outputs
            if isinstance(output, DynOffChipStore)
        ]
