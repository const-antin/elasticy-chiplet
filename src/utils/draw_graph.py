from typing import Dict, Optional, Set, List, Tuple, Union
import networkx as nx
from networkx.drawing.nx_agraph import to_agraph
from pygraphviz import AGraph

import time

from step_py.dyndim import DynDim
from step_py.ops import StepOps

# Border colors by pipeline group_id (matches common test constants: 1=QK gen, 2=V gen, …).
_GROUP_ID_BORDER_COLOR: Dict[int, str] = {
    0: "#666666",  # default / ungrouped
    1: "#1f77b4",  # QK_GEN
    2: "#2ca02c",  # V_GEN
    3: "#9467bd",  # QKT
    4: "#ff7f0e",  # SOFTMAX
    5: "#d62728",  # MUL_V
    6: "#e377c2",  # LAYERNORM

    # Additional distinct, readable colors for future pipeline groups.
    7: "#8c564b",   # brown
    8: "#17becf",   # cyan
    9: "#bcbd22",   # olive
    10: "#003f5c",  # deep navy
    11: "#aec7e8",  # light blue
    12: "#98df8a",  # light green
    13: "#c5b0d5",  # light purple
    14: "#ffbb78",  # light orange
    15: "#ff9896",  # light red
}


def _group_border_color(group_id: int) -> str:
    return _GROUP_ID_BORDER_COLOR.get(group_id, "#333333")


def shape_to_str(
    shape: Tuple[Union[int, DynDim], ...], dyndim_max_length: int = 10
) -> str:
    str_shape = []
    for dim in shape:
        if isinstance(dim, DynDim):
            """Truncate string to max_length characters, adding '...' if truncated."""
            dim_str = str(dim.expr)
            if len(dim_str) <= dyndim_max_length:
                str_shape.append(dim_str)
            else:
                str_shape.append(dim_str[: dyndim_max_length - 3] + "...")
        else:
            str_shape.append(dim)

    return str(str_shape)


def save_graph_format(
    digraph: nx.DiGraph,
    output_filename: str,
    format: List[str],
    subgraph_nodes: Optional[List] = None,  # nodes to highlight as a subgraph
    add_timestamp: bool = True
):
    print(f"Visualizing the STEP GRAPH...")

    agraph: AGraph = to_agraph(digraph)

    class_color_map = {
        "OffChipLoad": "gray",
        "OffChipStore": "darkgray",
        "BinaryMap": "darkcyan",
        "BinaryMapAccum": "darkcyan",
        # "ScanInclusive": "lightseagreen",
        # "ScanExclusive": "lightseagreen",
        "Accum": "turquoise",
        # "ExpandMap": "cyan",
        # "Zip": "lemonchiffon",
        "Broadcast": "lemonchiffon",
        "Bufferize": "orange",
        # "Parallelize": "goldenrod",
        "Promote": "gold",
        "ReshapePadStream": "gold",
        # "Enumerate": "gold",
        "Flatten": "gold",
        # "Reshape": "gold",
        "RepeatStatic": "yellow",
        # "RepeatRef": "yellow",
        # "RepeatRefRank": "yellow",
        "FlatPartition": "lightcoral",
        "FlatReassemble": "indianred",
    }

    for node in digraph.nodes(data=True):
        node_id: StepOps = node[0]
        class_name = node_id.__class__.__name__

        n = agraph.get_node(node_id)
        n.attr["shape"] = "box"  # Set the node shape to a rectangle
        n.attr["style"] = "rounded,filled"  # Add rounded corners and fill color
        n.attr["fillcolor"] = (
            class_color_map[class_name] if class_name in class_color_map else "white"
        )  # Set background color
        n.attr["color"] = _group_border_color(node_id.group_id)
        n.attr["penwidth"] = "7"
        gid = f"group id: {node_id.group_id}"
        if class_name in [
            "OffChipStore",
            "PrinterContext",
            "ConsumerContext",
            "DynOffChipStore",
        ]:
            n.attr["label"] = "\n".join([str(node_id), gid])
        elif class_name in [
            "Broadcast",
            "FlatPartition",
            "Parallelize",
            "ReshapePadStream",
        ]:
            n.attr["label"] = "\n".join(
                [
                    str(node_id),
                    gid,
                    "-------------",
                    "output stream shape:",
                ]
                + [shape_to_str(out_i.shape) for out_i in node_id.stream_list]
                + ["data type:", str(node_id.stream_list[0].stream_dtype)]
            )
        elif class_name in ["EagerMerge"]:
            n.attr["label"] = "\n".join(
                [
                    str(node_id),
                    gid,
                    "-------------",
                    "output stream shape:",
                    f"data: {shape_to_str(node_id.stream_idx(0).shape)}",
                    f"sel: {shape_to_str(node_id.stream_idx(1).shape)}",
                    "data type:",
                    str(node_id.stream_idx(0).stream_dtype),
                    "sel type:",
                    str(node_id.stream_idx(1).stream_dtype),
                ]
            )
        else:
            n.attr["label"] = "\n".join(
                [
                    str(node_id),
                    gid,
                    "-------------",
                    "output stream shape:",
                    shape_to_str(node_id.stream.shape),
                    "data type:",
                    str(node_id.stream.stream_dtype),
                ]
            )

    if subgraph_nodes is not None:
        subgraph = agraph.add_subgraph(
            subgraph_nodes,
            name="cluster_preserved",
            label="Preserved Nodes",
            color="gray",
            bgcolor="lightgray",
            style="filed,dashed",
        )

    timestamp = f"_{time.strftime("%m%d%H%M%S")}" if add_timestamp else ""
    if "png" in format:
        output_file_path = f"{output_filename}{timestamp}.png"
        agraph.draw(output_file_path, prog="dot", format="png")
        print(f"finished writing the STEP GRAPH to {output_file_path}")
    if "svg" in format:
        output_file_path = f"{output_filename}{timestamp}.svg"
        agraph.draw(output_file_path, prog="dot", format="svg")
        print(f"finished writing the STEP GRAPH to {output_file_path}")
    if "dot" in format:
        output_file_path = f"{output_filename}{timestamp}.dot"
        agraph.write(output_file_path)
        print(f"finished writing the STEP GRAPH to {output_file_path}")
