from typing import Tuple, Union, List, Dict

import sympy

import torch
from networkx import MultiDiGraph

from step_py.ops import (
    StepOps,
)

from end_to_end import ResultDict, MoeMetric
from end_to_end.model_configs import *
from end_to_end.moe.dynamic_timemultiplex import build_dyn_tile_timemultiplex_graph
from end_to_end.moe.dynamic_no_timemultiplex import ws_tile_mn_mk_gemm_reshape_dyn_tile
from end_to_end.moe.static_no_timemultiplex import ws_tile_mn_mk_gemm_reshape_revet


def build_and_calculate_dyn_moe_metric(
    step_graph: MultiDiGraph,
    # Input streams
    input_stream: Union[StepOps, Tuple[StepOps, int]],  # [1,64] (tile: [1,HID])
    input_for_res_add: Union[StepOps, Tuple[StepOps, int]],  # [4] (tile: [16,HID])
    # Tensors
    expert_multihot: torch.Tensor,
    expert_onehot: torch.Tensor,
    expert_weights: torch.Tensor,
    w_gate_list: torch.Tensor,
    w_up_list: torch.Tensor,
    w_down_list: torch.Tensor,
    # Configs
    model_config: BaseModelConfig,
    sim_config,
    # Tile / Input infos
    batch: int,
    round_N: int,  # M
    tile_F: int,  # Gate & Up (K), Down (N)
    n_par_region: int,
    # Metrics
    result_dict: ResultDict,
) -> Union[StepOps, Tuple[StepOps, int]]:

    result_dict["moe_metric"] = MoeMetric()

    if isinstance(model_config, (Qwen30B, SmallerQwen30B)):
        output_stream, _, _, allocated_comp_flops, subgraph_nodes = (
            build_dyn_tile_timemultiplex_graph(
                step_graph=step_graph,
                input_stream=input_stream,
                input_for_res_add=input_for_res_add,
                expert_multihot=expert_multihot,
                expert_onehot=expert_onehot,
                expert_weights=expert_weights,
                w_gate_list=w_gate_list,
                w_up_list=w_up_list,
                w_down_list=w_down_list,
                model_config=model_config,
                sim_config=sim_config,
                batch=batch,
                round_N=round_N,
                tile_F=tile_F,
                n_par_region=n_par_region,
            )
        )

        total_off_chip_traffic = sympy.Integer(0)
        total_on_chip_requirement = sympy.Integer(0)

        for node in subgraph_nodes:
            if isinstance(node, StepOps):
                # if node.off_chip_traffic() != 0:
                #     off_chip_traffic_list[
                #         f"{node.__class__.__name__}_{node.instance_id}"
                #     ] = node.off_chip_traffic()
                total_off_chip_traffic = sympy.Add(
                    total_off_chip_traffic, node.off_chip_traffic()
                )
                total_on_chip_requirement = sympy.Add(
                    total_on_chip_requirement, node.on_chip_requirement()
                )
            else:
                raise ValueError(f"Node {node} in the graph is not a StepOps")

        # ============== On-chip memory requirement ==============
        # print(f"total_on_chip_requirement: {total_on_chip_requirement}")

        free_symbols = sorted(total_on_chip_requirement.free_symbols, key=str)
        sub_dict = {
            symbol: value
            for symbol, value in zip(free_symbols, sim_config["expert_counts"])
        }

        on_chip_requirement_val = total_on_chip_requirement.subs(sub_dict)
        print(f"on_chip_requirement_val: {on_chip_requirement_val} (bytes)")
        result_dict["moe_metric"]["on_chip_mem_byte"] = int(on_chip_requirement_val)

        # ============== Off-chip memory traffic ==============
        # print(f"total_off_chip_traffic: {total_off_chip_traffic}")

        free_symbols = sorted(total_off_chip_traffic.free_symbols, key=str)
        sub_dict = {
            symbol: value
            for symbol, value in zip(free_symbols, sim_config["expert_counts"])
        }

        off_chip_traffic_val = total_off_chip_traffic.subs(sub_dict)
        print(f"off_chip_traffic_val: {off_chip_traffic_val} (bytes)")
        result_dict["moe_metric"]["off_chip_traffic_byte"] = int(off_chip_traffic_val)

        # ============== FLOP calculation ==============
        result_dict["moe_metric"]["flops"] = (
            (
                2 * batch * model_config.dim * model_config.moe_inter_dim * 3
            )  # 3 (Linear layers)
            + batch * model_config.moe_inter_dim  # 1 (Element-wise mult)
            + (
                8 * batch * model_config.dim * model_config.moe_inter_dim
            )  # silu_flops: 1(neg)+4(exp)+1(add)+1(div)+1(mul)= 8 FLOPs per element
        )

        # ============== Allocated FLOPs ==============
        result_dict["moe_metric"]["allocated_flops"] = allocated_comp_flops

        return output_stream
    elif isinstance(model_config, (Mixtral8x7B, SmallerMixtral8x7B)):
        output_stream, _, allocated_comp_flops, subgraph_nodes = (
            ws_tile_mn_mk_gemm_reshape_dyn_tile(
                step_graph,
                model_config,
                sim_config,
                batch,
                input_stream,
                input_for_res_add,
                expert_multihot,
                expert_onehot,
                expert_weights,
                w_gate_list,
                w_up_list,
                w_down_list,
                round_N,
                tile_F,
                sim_config["mock_bf16"],
                sim_config["par_dispatch"],
            )
        )

        total_off_chip_traffic = sympy.Integer(0)
        total_on_chip_requirement = sympy.Integer(0)

        for node in subgraph_nodes:
            if isinstance(node, StepOps):
                # if node.off_chip_traffic() != 0:
                #     off_chip_traffic_list[
                #         f"{node.__class__.__name__}_{node.instance_id}"
                #     ] = node.off_chip_traffic()
                total_off_chip_traffic = sympy.Add(
                    total_off_chip_traffic, node.off_chip_traffic()
                )
                total_on_chip_requirement = sympy.Add(
                    total_on_chip_requirement, node.on_chip_requirement()
                )
            else:
                raise ValueError(f"Node {node} in the graph is not a StepOps")

        # ============== On-chip memory requirement ==============
        # print(f"total_on_chip_requirement: {total_on_chip_requirement}")

        free_symbols = sorted(total_on_chip_requirement.free_symbols, key=str)

        sub_dict = {
            symbol: value
            for symbol, value in zip(free_symbols, sim_config["expert_counts"])
        }

        on_chip_requirement_val = total_on_chip_requirement.subs(sub_dict)
        result_dict["moe_metric"]["on_chip_mem_byte"] = int(on_chip_requirement_val)

        # ============== Off-chip memory traffic ==============
        # Contains symbols as we pad the batch dimension for each expert
        free_symbols = sorted(total_off_chip_traffic.free_symbols, key=str)

        sub_dict = {
            symbol: value
            for symbol, value in zip(free_symbols, sim_config["expert_counts"])
        }

        off_chip_traffic_val = total_off_chip_traffic.subs(sub_dict)
        # print(f"off_chip_traffic_val: {off_chip_traffic_val} (bytes)")
        result_dict["moe_metric"]["off_chip_traffic_byte"] = int(off_chip_traffic_val)

        # ============== FLOP calculation ==============
        result_dict["moe_metric"]["flops"] = (
            (
                2 * batch * model_config.dim * model_config.moe_inter_dim * 3
            )  # 3 (Linear layers)
            + batch * model_config.moe_inter_dim  # 1 (Element-wise mult)
            + (
                8 * batch * model_config.dim * model_config.moe_inter_dim
            )  # silu_flops: 1(neg)+4(exp)+1(add)+1(div)+1(mul)= 8 FLOPs per element
        )

        # ============== Allocated FLOPs ==============
        result_dict["moe_metric"]["allocated_flops"] = allocated_comp_flops

        return output_stream
    else:
        raise NotImplementedError(
            f"Dyn timemultiplex MOE metric calculation not implemented for {model_config}"
        )


def build_and_calculate_static_moe_metric(
    step_graph: MultiDiGraph,
    # Input streams
    input_stream: Union[StepOps, Tuple[StepOps, int]],  # [1,64] (tile: [1,HID])
    input_for_res_add: Union[StepOps, Tuple[StepOps, int]],  # [4] (tile: [16,HID])
    # Tensors
    expert_multihot: torch.Tensor,
    expert_onehot: torch.Tensor,
    expert_weights: torch.Tensor,
    w_gate_list: torch.Tensor,
    w_up_list: torch.Tensor,
    w_down_list: torch.Tensor,
    # Configs
    model_config: BaseModelConfig,
    sim_config,
    # Tile / Input infos
    batch: int,
    tile_N: int,
    tile_F: int,  # Gate & Up (K), Down (N)
    # Metrics
    result_dict: ResultDict,
) -> Union[StepOps, Tuple[StepOps, int]]:
    output_stream, _, allocated_comp_flops, subgraph_nodes = (
        ws_tile_mn_mk_gemm_reshape_revet(
            step_graph=step_graph,
            model_config=model_config,
            sim_config=sim_config,
            batch=batch,
            input_stream=input_stream,
            input_for_res_add=input_for_res_add,
            expert_multihot=expert_multihot,
            expert_onehot=expert_onehot,
            expert_weights=expert_weights,
            w_gate_list=w_gate_list,
            w_up_list=w_up_list,
            w_down_list=w_down_list,
            tile_N=tile_N,
            tile_F=tile_F,
            mock_bf16=sim_config["mock_bf16"],
            par_dispatch=sim_config["par_dispatch"],
        )
    )

    total_off_chip_traffic = sympy.Integer(0)
    total_on_chip_requirement = sympy.Integer(0)

    # off_chip_traffic_list = {}
    for node in subgraph_nodes:
        if isinstance(node, StepOps):
            # if node.off_chip_traffic() != 0:
            #     off_chip_traffic_list[
            #         f"{node.__class__.__name__}_{node.instance_id}"
            #     ] = node.off_chip_traffic()
            total_off_chip_traffic = sympy.Add(
                total_off_chip_traffic, node.off_chip_traffic()
            )
            total_on_chip_requirement = sympy.Add(
                total_on_chip_requirement, node.on_chip_requirement()
            )
        else:
            raise ValueError(f"Node {node} in the graph is not a StepOps")

    result_dict["moe_metric"] = MoeMetric()

    # FLOP calculation
    result_dict["moe_metric"]["flops"] = (
        (
            2 * batch * model_config.dim * model_config.moe_inter_dim * 3
        )  # 3 (Linear layers)
        + batch * model_config.moe_inter_dim  # 1 (Element-wise mult)
        + (
            8 * batch * model_config.dim * model_config.moe_inter_dim
        )  # silu_flops: 1(neg)+4(exp)+1(add)+1(div)+1(mul)= 8 FLOPs per element
    )

    # On-chip memory requirement: For static tiling, this is an integer
    print(f"total_on_chip_requirement: {total_on_chip_requirement}")
    result_dict["moe_metric"]["on_chip_mem_byte"] = int(total_on_chip_requirement)

    # Off-chip memory traffic: Contains symbols as we pad the batch dimension for each expert
    free_symbols = sorted(total_off_chip_traffic.free_symbols, key=str)
    # print(f"total_off_chip_traffic: {total_off_chip_traffic}")
    # print(f"total_off_chip_traffic symbols: {free_symbols}")
    # print(f"total number of symbols: {len(free_symbols)}")

    sub_dict = {
        symbol: value
        for symbol, value in zip(free_symbols, sim_config["expert_counts"])
    }

    off_chip_traffic_val = total_off_chip_traffic.subs(sub_dict)
    print(f"off_chip_traffic_val: {off_chip_traffic_val} (bytes)")
    result_dict["moe_metric"]["off_chip_traffic_byte"] = int(off_chip_traffic_val)

    result_dict["moe_metric"]["allocated_flops"] = allocated_comp_flops

    return output_stream
