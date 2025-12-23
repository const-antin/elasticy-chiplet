from typing import Tuple, Union, List, Dict

import torch
from networkx import MultiDiGraph

from step_py.ops import (
    StepOps,
)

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
    result_dict: Dict,
) -> Union[StepOps, Tuple[StepOps, int]]:

    # call build_dyn_tile_timemultiplex_graph
    output_stream: Union[StepOps, Tuple[StepOps, int]]
    subgraph_nodes: List[StepOps]

    if isinstance(model_config, (Qwen30B, SmallerQwen30B)):
        output_stream, _, _, _, subgraph_nodes = build_dyn_tile_timemultiplex_graph(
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
    elif isinstance(model_config, (Mixtral8x7B, SmallerMixtral8x7B)):
        output_stream, _, _, subgraph_nodes = ws_tile_mn_mk_gemm_reshape_dyn_tile(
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

    # Calculate the metrics
    # result_dict[] =...

    return output_stream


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
    result_dict: Dict,
) -> Union[StepOps, Tuple[StepOps, int]]:
    output_stream, _, _ = ws_tile_mn_mk_gemm_reshape_revet(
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

    return output_stream
