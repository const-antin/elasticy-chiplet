from typing import List
import time
from torch.fx.passes.graph_drawer import FxGraphDrawer


def get_aten_op_list(gm, print_op_list: bool = False):
    print("\n===== ATen Ops in Exported Graph =====")
    aten_ops = set()
    for node in gm.graph.nodes:
        if node.op == "call_function":  # ATen ops are here
            aten_ops.add(str(node.target))

    if print_op_list:
        for op in sorted(aten_ops):
            print(op)

        print("======================================")
        print(f"Total ATen Ops: {len(aten_ops)}")

    return aten_ops


def save_aten_graph(gm, file_name: str, format: List[str]):
    time_str = time.strftime("%d%H%M%S")

    if "dot" in format:  # Change condition if needed
        output_file = f"{file_name}_{time_str}.dot"
        dot_graph = FxGraphDrawer(gm, "f").get_dot_graph()
        with open(output_file, "w") as file:
            file.write(str(dot_graph))
        print(f"Saved exported FX graph as {output_file}")

    if "png" in format:
        output_file = f"{file_name}_{time_str}.png"
        with open(output_file, "wb") as file:
            file.write(FxGraphDrawer(gm, "f").get_dot_graph().create_png())
        print(f"Saved exported FX graph as {output_file}")

    if "svg" in format:
        output_file = f"{file_name}_{time_str}.svg"
        with open(output_file, "wb") as file:
            file.write(FxGraphDrawer(gm, "f").get_dot_graph().create_svg())
        print(f"Saved exported FX graph as {output_file}")
