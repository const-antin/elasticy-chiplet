"""
Spec
- Dynamic Tiling
- Configuration time-multiplexing
- Can be used for both Mixtral and Qwen. But we don't use it for Qwen as it won't improve
  the utilization due to the low number of experts.

This corresponds to the optimized points in the configuration time-multiplexing optimization
(time-multiplexing, num_parallel_region == 64 or 32 etc.)

For the paper, we used `timeshare_mem_bound/test_membound_qwen_sweep_dyn_tile.py::test_baseline_for_membound_timeshare`.

It calles
test_timeshare_mn_mk_gemm_reshape_dyn_tile (test_membound_qwen_sweep_dyn_tile.py) >
run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile (test_membound_qwen_sweep_dyn_tile.py) >
call_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile (test_membound_qwen_sweep_dyn_tile.py) >
timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile (test_membound_qwen_sweep_dyn_tile.py)

The last `timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile` contains the core logic for building the
subgraph. Therefore, this file modifies this function.


"""

from typing import Tuple, Union, List, Dict

import torch
from networkx import MultiDiGraph

from step_py.ops import (
    StepOps,
    ReshapePadStream,
    FlatPartition,
    FlatReassemble,
    Accum,
    BinaryMap,
    UnaryMap,
    RepeatStatic,
    RetileStreamify,
    BinaryMapAccum,
    RandomOffChipLoad,
    EagerMerge,
    Flatten,
    Reshape,
)
from step_py.ops import LinearOffChipLoad as OffChipLoad
from step_py.utility_ops import SelectGen, ExpertAddrGen
from step_py.functions import map_fn, init_fn, accum_fn, map_accum_fn
from step_py.datatype import Float32, Tile, DynTile

from end_to_end.model_configs import BaseModelConfig


def build_dyn_tile_timemultiplex_graph(
    step_graph: MultiDiGraph,
    # Input streams
    input_stream: Union[StepOps, Tuple[StepOps, int]],
    input_for_res_add: Union[StepOps, Tuple[StepOps, int]],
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
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], int, int, int, List[StepOps]]:
    """
    Constructs the STeP graph
    """
    op_list = []

    allocated_comp_flops = 0
    per_expert_accum_unit_on_chip = 0
    expert_region_unit_on_chip = 0

    assert model_config.n_routed_experts % n_par_region == 0
    expert_per_region = model_config.n_routed_experts // n_par_region

    F = model_config.moe_inter_dim
    D = model_config.dim

    # ------------ Stage 1: Load input tensor ------------
    # - tensor shape: [B, D]
    # - stream shape: [1, B] (tile: [1, D])
    flatten_in_load = input_stream

    # ------------ Stage 2: Generate the selection stream ------------
    # - tensor shape: [B, n_routed_experts]
    # - stream shape: [1, B] (tile: Multihot)
    feature_select_gen = SelectGen(
        is_multihot=True, tensor=expert_multihot, n=model_config.n_routed_experts
    )
    op_list.append(feature_select_gen)

    # - tensor shape: [B, n_activated_experts, n_routed_experts]
    # - stream shape: [1, B, n_activated_experts] (tile: Multihot)
    weight_select_gen = SelectGen(
        is_multihot=True, tensor=expert_onehot, n=model_config.n_routed_experts
    )
    op_list.append(weight_select_gen)

    # ------------ Stage 3: Load the weights for expert weighted sum ------------
    # - tensor shape: [B, n_activated_experts]
    # - stream shape: [1, B, n_activated_experts] (tile: [1, 1])
    weights_load = OffChipLoad(
        underlying=expert_weights,
        stride=(model_config.n_activated_experts, 1),
        out_shape_tiled=(batch, model_config.n_activated_experts),
        tile_row=1,
        tile_col=1,
        par_dispatch=sim_config["par_dispatch"],
        mock_bf16=sim_config["mock_bf16"],
    )
    op_list.append(weights_load)

    # ------------ Stage 4: Partition the input feature stream ------------
    # - input stream shape:   [1, B]
    # - control stream shape: [1, B]
    # - partition_rank: 0
    # - output stream: [Dyn] x n_routed_experts (tile: [1, D])
    unchunked_expert_feature_streams = FlatPartition(
        step_graph,
        flatten_in_load,  # [1, B]
        feature_select_gen,  # [1, B]
        partition_rank=0,
        switch_cycles=[1 for _ in range(model_config.n_routed_experts)],
        write_back_mu=False,
        num_consumers=model_config.n_routed_experts,
    )
    op_list.append(unchunked_expert_feature_streams)

    # - input stream shape: [Dyn] x n_routed_experts (tile: [1, D])
    # - output stream:
    #   - after reshape: [dyn_1, ((Dyn + round_N -1) // round_N),  round_N] x n_routed_experts (tile: [1, D])
    #   - after flatten: [dyn_1, ((Dyn + round_N -1) // round_N) * round_N] x n_routed_experts (tile: [1, D])
    reshape_ops = []
    round_to_16 = []
    for i in range(model_config.n_routed_experts):
        reshape_op = Reshape(
            step_graph,
            (unchunked_expert_feature_streams, i),
            round_N,
            0,
            write_back_mu=False,
            add_outer_dim=True,
            pad_fn=init_fn.Zero(shape=(1, D), dtype=Float32()),
        )
        reshape_ops.append(reshape_op)
        op_list.append(reshape_op)

        flatten_op = Flatten(
            step_graph,
            reshape_op,
            min_rank=0,
            max_rank=1,
        )
        round_to_16.append(flatten_op)
        op_list.append(flatten_op)

    # In this case, we don't need to specify the outermost 1 is a dynamic dim
    # as it gets flattened with the dyn dim

    # - input stream shape: [dyn_1, ((Dyn + round_N -1) // round_N) * round_N] x n_routed_experts (tile: [1, D])
    # - output stream: [dyn_1] x n_routed_experts (tile: [((Dyn + round_N -1) // round_N) * round_N, D])

    expert_feature_streams = [
        Accum(
            step_graph,
            stream_i,
            DynTile(
                tile_dtype=Float32(), shape=(stream_i.stream.shape[1], D)
            ),  # output type
            accum_fn.RetileRow(),
            init_fn.Empty(shape=(0, D), dtype=Float32()),
            1,
            False,
            1024,
        )
        for stream_i in round_to_16
    ]
    op_list.extend(expert_feature_streams)

    # ------------ Stage 5: Reroute input features ------------
    # 5.1: Merge the input features
    # - input stream shape:   [dyn_1] x n_routed_experts (tile: [Dyn, D])
    # - output stream shape: (data) [Σdyn_1] x n_par_region (tile: [Dyn, D])
    #                        (sel)  [Σdyn_1] x n_par_region (dtype: Multihot)
    merged_feature_streams = [
        EagerMerge(
            step_graph,
            expert_feature_streams[i * expert_per_region : (i + 1) * expert_per_region],
            input_rank=0,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(merged_feature_streams)

    # 5.2: Repeat the input features
    # - input stream shape:   [Σdyn_1]              x n_par_region (tile: [Dyn', D])
    # - output stream shape:  [Σdyn_1, F // tile_F] x n_par_region (tile: [Dyn', D])
    repeated_feature_streams = [
        RepeatStatic(
            graph=step_graph,
            input=merged_feature_streams[i].data_tuple(),
            repeat_factor=F // tile_F,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(repeated_feature_streams)

    # 5.3: Generate addresses for expert loading
    # - input stream shape:   [Σdyn_1]                 x n_par_region (dtype: Multihot)
    # - output stream shape:  [Σdyn_1, F // tile_F, 1] x n_par_region (dtype: u64)
    expert_addr_gen = [
        ExpertAddrGen(
            graph=step_graph,
            input=merged_feature_streams[i].select_tuple(),
            num_tile_per_expert=F // tile_F,
            expert_addr_base=0,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(expert_addr_gen)

    # ------------ Stage 6: Load up parameters ------------
    # - tensor shape: [D, F]
    # - raddr stream shape:  [Σdyn_1, F // tile_F, 1]
    # - output stream shape: [Σdyn_1, F // tile_F, 1] (tile: [D, tile_F])
    up_loads = [
        RandomOffChipLoad(
            graph=step_graph,
            raddr=expert_addr_gen[i],
            underlying=w_up_list[i],
            tile_row=D,
            tile_col=tile_F,
            base_addr_byte=0,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
        )
        for i in range(n_par_region)
    ]
    op_list.extend(up_loads)

    expert_region_unit_on_chip += up_loads[0].on_chip_requirement()

    # - input stream shape:   [Σdyn_1, F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape:  [Σdyn_1, F // tile_F]    (tile: [D, tile_F])
    ready_up_loads = [
        Flatten(
            graph=step_graph,
            input=up_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(ready_up_loads)

    # ------------ Stage 7: Compute the up features ------------
    # - input stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', D])
    # - weight stream shape:  [Σdyn_1, F // tile_F] (tile: [D, tile_F])
    # - output stream shape:  [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    up_feature_streams = [
        BinaryMap(
            step_graph,
            feature,
            weight,
            map_fn.DynMatmul(weight_transposed=False),
            False,
            sim_config["up_compute_bw"],
        )
        for feature, weight in zip(repeated_feature_streams, ready_up_loads)
    ]
    op_list.extend(up_feature_streams)
    allocated_comp_flops += sim_config["up_compute_bw"] * len(up_feature_streams)

    # ------------ Stage 8: Load gate parameters ------------
    # - tensor shape: [D, F]
    # - raddr stream shape:  [Σdyn_1, F // tile_F, 1]
    # - output stream shape: [Σdyn_1, F // tile_F, 1] (tile: [D, tile_F])
    gate_loads = [
        RandomOffChipLoad(
            graph=step_graph,
            raddr=expert_addr_gen[i],
            underlying=w_gate_list[i],
            tile_row=D,
            tile_col=tile_F,
            base_addr_byte=0,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
        )
        for i in range(n_par_region)
    ]
    op_list.extend(gate_loads)
    expert_region_unit_on_chip += gate_loads[0].on_chip_requirement()

    # - input stream shape:   [Σdyn_1, F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape:  [Σdyn_1, F // tile_F]    (tile: [D, tile_F])
    ready_gate_loads = [
        Flatten(
            graph=step_graph,
            input=gate_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(ready_gate_loads)

    # ------------ Stage 8: Compute the gate features ------------
    # - input stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', D])
    # - weight stream shape:  [Σdyn_1, F // tile_F] (tile: [D, tile_F])
    # - output stream shape:  [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    pre_act_gate_feature_streams = [
        BinaryMap(
            step_graph,
            feature,
            weight,
            map_fn.DynMatmul(weight_transposed=False),
            False,
            sim_config["gate_compute_bw"],
        )
        for feature, weight in zip(repeated_feature_streams, ready_gate_loads)
    ]
    op_list.extend(pre_act_gate_feature_streams)
    allocated_comp_flops += sim_config["gate_compute_bw"] * len(
        pre_act_gate_feature_streams
    )

    # ------------ Stage 9: Compute the activation ------------
    # - input stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    # - output stream shape:  [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    gate_feature_streams = [
        UnaryMap(
            graph=step_graph,
            input=feature,
            fn=map_fn.Silu(),
            write_back_mu=False,
            compute_bw=sim_config["act_fn_compute_bw"],
        )
        for feature in pre_act_gate_feature_streams
    ]
    op_list.extend(gate_feature_streams)
    allocated_comp_flops += sim_config["act_fn_compute_bw"] * len(gate_feature_streams)

    # ------------ Stage 10: Compute the projected features ------------
    # - input1 stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    # - input2 stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    # - output stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    projected_feature_streams = [
        BinaryMap(
            step_graph,
            up_feature,
            gate_feature,
            map_fn.Mul(),
            False,
            sim_config["mult_compute_bw"],
        )
        for up_feature, gate_feature in zip(up_feature_streams, gate_feature_streams)
    ]
    op_list.extend(projected_feature_streams)
    allocated_comp_flops += sim_config["mult_compute_bw"] * len(
        projected_feature_streams
    )

    # ------------ Stage 11: Load down parameters ------------
    # - tensor shape: [F, D]
    # - raddr stream shape:  [Σdyn_1, F // tile_F, 1]
    # - output stream shape: [Σdyn_1, F // tile_F, 1] (tile: [tile_F, D])
    down_loads = [
        RandomOffChipLoad(
            graph=step_graph,
            raddr=expert_addr_gen[i],
            underlying=w_down_list[i],
            tile_row=tile_F,
            tile_col=D,
            base_addr_byte=0,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
        )
        for i in range(n_par_region)
    ]
    op_list.extend(down_loads)

    expert_region_unit_on_chip += down_loads[0].on_chip_requirement()

    # - input stream shape:   [Σdyn_1, F // tile_F, 1] (tile: [tile_F, D])
    # - output stream shape:  [Σdyn_1, F // tile_F] (tile: [tile_F, D])
    ready_down_loads = [
        Flatten(
            graph=step_graph,
            input=down_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(ready_down_loads)

    # ------------ Stage 12: Compute the down features ------------
    # - input stream shape:   [Σdyn_1, F // tile_F] (tile: [Dyn', tile_F])
    # - weight stream shape:  [Σdyn_1, F // tile_F] (tile: [tile_F, D])
    # - output stream shape:  [Σdyn_1]              (tile: [Dyn', D])
    chunked_down_feature_streams = [
        BinaryMapAccum(
            step_graph,
            feature,
            weight,
            map_accum_fn.DynMatmul(weight_transposed=False),
            init_fn.Empty(shape=(0, D), dtype=Float32()),
            1,
            False,
            sim_config["down_compute_bw"],
        )
        for feature, weight in zip(projected_feature_streams, ready_down_loads)
    ]
    op_list.extend(chunked_down_feature_streams)
    allocated_comp_flops += sim_config["down_compute_bw"] * len(
        chunked_down_feature_streams
    )
    # expert_region_unit_on_chip += chunked_down_feature_streams[0].on_chip_requirement()

    # ------------ Additional Stage for Redistributing the experts -----------
    # - output stream shape:  [Σdyn_1] x n_par_region (tile: [Dyn', D])
    # - control stream shape: [Σdyn_1] x n_par_region (dtype: Multihot)
    # - output stream shape:  [dyn_1] x n_routed_experts (tile: [Dyn', D])
    per_expert_results = [
        FlatPartition(
            graph=step_graph,
            input=chunked_down_feature_streams[i],
            control=merged_feature_streams[i].select_tuple(),
            partition_rank=0,
            switch_cycles=[1 for _ in range(expert_per_region)],
            write_back_mu=False,
            num_consumers=expert_per_region,
        )
        for i in range(n_par_region)
    ]
    op_list.extend(per_expert_results)

    for region_i in range(n_par_region):
        for expert_i in range(expert_per_region):
            per_expert_results[region_i].stream_idx(expert_i).stream_dtype = (
                expert_feature_streams[
                    region_i * expert_per_region + expert_i
                ].stream.stream_dtype
            )
            per_expert_results[region_i].stream_idx(expert_i).shape = (
                expert_feature_streams[
                    region_i * expert_per_region + expert_i
                ].stream.shape
            )

    # ------------ Stage 12.5: Partition & Retile outputs for each expert ------------
    # - input stream shape:  [dyn_1] (tile: [Dyn, D])
    # - output stream shape: [dyn_1] (tile: [1, D])
    down_feature_streams = [
        RetileStreamify(
            graph=step_graph,
            input=(per_expert_results[i // expert_per_region], i % expert_per_region),
            split_row=True,
            filter_mask=True,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(down_feature_streams)

    # Replace the Dyndim with the actual value
    for partitioned_stream, retiled_stream in zip(
        unchunked_expert_feature_streams.stream_list, down_feature_streams
    ):
        dyn_i = partitioned_stream.shape[0]
        retiled_stream.stream.shape = (dyn_i,)

    # ------------ Stage 13: Partition the scalar weights ------------
    # - input stream shape:   [1, B, n_activated experts] (tile: [1, 1])
    # - control stream shape: [1, B, n_activated_experts]
    # - partition_rank: 0
    # - output stream: [Dyn] x n_routed_experts (tile: [1, 1])

    expert_weight_streams = FlatPartition(
        step_graph,
        weights_load,
        weight_select_gen,
        partition_rank=0,
        switch_cycles=[1 for _ in range(model_config.n_routed_experts)],
        write_back_mu=False,
        num_consumers=model_config.n_routed_experts,
    )
    op_list.append(expert_weight_streams)

    # ------------ Stage 14: Compute the weighted features ------------
    # - input1 stream shape:   [Dyn] (tile: [1, 1])
    # - input2 stream shape:   [Dyn] (tile: [1, D])
    # - output stream shape:   [Dyn] (tile: [1, D])
    weighted_feature_streams = [
        BinaryMap(
            step_graph,
            (expert_weight_streams, i),
            down_feature_streams[i],
            map_fn.Mul(),
            False,
            sim_config["weight_scale_compute_bw"],
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(weighted_feature_streams)
    allocated_comp_flops += sim_config["weight_scale_compute_bw"] * len(
        weighted_feature_streams
    )

    # ------------ Stage 15: Reassemble the weighted features ------------
    # Reassemble
    feature_select_gen_reassemble = SelectGen(
        is_multihot=True, tensor=expert_multihot, n=model_config.n_routed_experts
    )
    op_list.append(feature_select_gen_reassemble)

    reassembled_stream = FlatReassemble(
        step_graph,
        weighted_feature_streams,  # [Dyn] # type: ignore (Cannot infer type of weighted_feature_streams properly)
        feature_select_gen_reassemble,  # [1, B]
        reassemble_rank=0,
        switch_cycles=[1 for _ in range(model_config.n_routed_experts)],
        write_back_mu=False,
    )  # [1, B, Ragged]
    op_list.append(reassembled_stream)

    # ------------ Stage 16: Accumulate the reassembled features ------------
    accumed_stream = Accum(
        step_graph,
        reassembled_stream,  # [1, N, Ragged]
        Tile(tile_dtype=Float32(), shape=(1, D)),
        accum_fn.Add(),
        init_fn.Zero(shape=(1, D), dtype=Float32()),
        1,
        False,
        sim_config["accum_compute_bw"],
    )  # [1, B] (tile: [1, D])
    op_list.append(accumed_stream)

    allocated_comp_flops += sim_config["accum_compute_bw"]

    # [1,64] (tile: [1,HID])
    # [64]
    # [4,16] (tile: [1,HID])
    flatten_accumed = Flatten(step_graph, accumed_stream, 0, 1)
    op_list.append(flatten_accumed)

    reshape_moe_output = ReshapePadStream(
        graph=step_graph,
        input=flatten_accumed,
        chunk_size=16,
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=init_fn.Zero(shape=(1, model_config.hidden_dim), dtype=Float32()),
        have_pad_stream=False,
    )
    op_list.append(reshape_moe_output)

    pack_output = Accum(
        graph=step_graph,
        input=reshape_moe_output,
        output_stream_dtype=Tile(Float32(), (16, model_config.hidden_dim)),
        fn=accum_fn.RetileRow(),
        init_fn=init_fn.Empty(shape=(0, model_config.hidden_dim), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
    )
    op_list.append(pack_output)

    # [4] (tile: [16,HID])
    residual_add = BinaryMap(
        graph=step_graph,
        in1=pack_output,
        in2=input_for_res_add,
        fn=map_fn.Add(),
        write_back_mu=True,
        compute_bw=sim_config["compute_bw"]["exp"],
    )
    op_list.append(residual_add)
    allocated_comp_flops += sim_config["compute_bw"]["exp"]

    return (
        residual_add,
        per_expert_accum_unit_on_chip,
        expert_region_unit_on_chip,
        allocated_comp_flops,
        op_list,
    )
