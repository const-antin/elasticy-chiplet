from typing import List
import torch
import time
import io
import contextlib
from torch.fx.passes.graph_drawer import FxGraphDrawer


def visualize_aten_graph(
    program: torch.export.ExportedProgram,
    print_op_set: bool = False,
    graph_format: List[str] = ["tabular", "png"],
    graph_name: str = "aten_graph",
):
    gm = program.graph_module
    print("\n===== ATen Ops in Exported Graph =====")
    aten_ops = set()
    for node in gm.graph.nodes:
        if node.op == "call_function":
            aten_ops.add(str(node.target))

    if print_op_set:
        for op in sorted(aten_ops):
            print(op)
        print("======================================")
        print(f"Total ATen Ops: {len(aten_ops)}")

    # Print graph structure
    if "tabular" in graph_format:
        try:
            buffer = io.StringIO()
            with contextlib.redirect_stdout(buffer):
                gm.graph.print_tabular()
            tabular_output = buffer.getvalue()

            # Save tabular output to a timestamped text file
            timestamp = time.strftime("%m%d_%H%M%S")
            tabular_file = f"{graph_name}_{timestamp}.txt"
            with open(tabular_file, "w") as f:
                f.write(tabular_output)
            print(f"\u2713 Saved tabular graph as {tabular_file}")
        except Exception as tab_error:
            print(f"\u2717 Could not save tabular: {tab_error}")
            # Fall back to direct printing if capture failed
            gm.graph.print_tabular()

    # Save graph as PNG
    if "png" in graph_format:
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            output_file = f"{graph_name}_{timestamp}.png"

            with open(output_file, "wb") as file:
                file.write(
                    FxGraphDrawer(gm, "moe_exportable").get_dot_graph().create_png()
                )

            print(f"✓ Saved exported graph as {output_file}")
        except Exception as png_error:
            print(f"✗ Could not save PNG: {png_error}")
            print(
                "  (You may need to install graphviz: apt-get install graphviz or brew install graphviz)"
            )

    # Save as DOT file (intermediate format)
    if "dot" in graph_format:
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            dot_file = f"{graph_name}_{timestamp}.dot"
            dot_content = (
                FxGraphDrawer(gm, "moe_exportable").get_dot_graph().to_string()
            )
            with open(dot_file, "w") as file:
                file.write(dot_content)
            print(f"✓ Saved DOT graph as {dot_file}")
        except Exception as dot_error:
            print(f"✗ Could not save DOT: {dot_error}")

    # Save as SVG as well (optional)
    if "svg" in graph_format:
        try:
            timestamp = time.strftime("%m%d_%H%M%S")
            svg_file = f"{graph_name}_{timestamp}.svg"
            with open(svg_file, "wb") as file:
                file.write(
                    FxGraphDrawer(gm, "moe_exportable").get_dot_graph().create_svg()
                )
            print(f"✓ Saved exported graph as {svg_file}")
        except Exception as svg_error:
            print(f"✗ Could not save SVG: {svg_error}")
