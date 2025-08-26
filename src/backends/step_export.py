from typing import Dict

import torch
from torch import Node
from graph.dim import IndexVar
from torch.fx.graph_module import GraphModule
from torch.fx import Node
from torch.fx.passes.shape_prop import TensorMetadata


def compile_step(
    gm: GraphModule,
    index_vars: Dict[str, IndexVar],
):
    for node in gm.graph.nodes:
        node: Node

        match node.op:
            case "placeholder":
                # print(f"{node.name}: {index_vars[node.name]}")
                pass
            case "call_function":
                match node.target:
                    case torch.ops.aten.linear.default:
                        # TODO: support bias
                        # propagate index vars
                        if node.name not in index_vars:
                            in_name = node.args[0].name
                            w_name = node.args[1].name
                            assert (
                                in_name in index_vars
                            ), f"[{node.name}] Index variable for {in_name} not fully propagated"
                            assert (
                                w_name in index_vars
                            ), f"[{node.name}] Index variable for {w_name} not fully propagated"

                            index_vars[node.name] = (
                                index_vars[in_name][:-1] + index_vars[w_name][-1:]
                            )
                    case torch.ops.aten.mul.Tensor:
                        if node.name not in index_vars:
                            # TODO: support broadcasting (for now, we assume the shapes are the same)
                            in0_name = node.args[0].name
                            in1_name = node.args[1].name
                            assert (
                                in0_name in index_vars
                            ), f"[{node.name}] Index variable for {in0_name} not fully propagated"
                            assert (
                                in1_name in index_vars
                            ), f"[{node.name}] Index variable for {in1_name} not fully propagated"

                            assert (
                                index_vars[in0_name] == index_vars[in1_name]
                            ), f"[{node.name}] Index variables for {in0_name} and {in1_name} are different"

                            index_vars[node.name] = index_vars[in0_name]
                    case torch.ops.aten.silu.default:
                        if node.name not in index_vars:
                            assert (
                                node.args[0].name in index_vars
                            ), f"[{node.name}] Index variable for {node.args[0].name} not fully propagated"

                            index_vars[node.name] = index_vars[node.args[0].name]
                    case _:
                        raise ValueError(f"Unsupported operation: {node.target}")
            case "output":
                pass
            case _:
                raise ValueError(
                    f"Unsupported operation: {node.op} (only placeholder, call_function, output supported)"
                )

    for key, value in index_vars.items():
        print(f"{key}: {value}")
