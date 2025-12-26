"""
================ Spec ================
- Static Tiling
- No configuration time-multiplexing
- Can be used for both Mixtral and Qwen

This corresponds to the baseline in the configuration time-multiplexing optimization with
Static Tiles (no time-multiplexing, num_parallel_region == n_routed_experts)

================ Source ================
The baseline uses `timeshare_mem_bound/test_membound_qwen_sweep_revet.py::test_baseline_for_membound_timeshare`.

test_baseline_for_membound_timeshare (test_membound_qwen_sweep_revet.py) >
run_ws_tile_mn_mk_revet (test_weight_stationary_gemm_revet.py) >
call_ws_tile_mn_mk_gemm_reshape_revet (test_weight_stationary_gemm_revet.py) >
ws_tile_mn_mk_gemm_reshape_revet (test_weight_stationary_gemm_revet.py)

The last `ws_tile_mn_mk_gemm_reshape_revet` contains the core logic for building the
subgraph. Therefore, this file modifies this function.


================ Metric Calc ================
In the baseline, we subtract the on-chip memory consumed by unselected experts assuming
that Revet's language can express runtime-determined allocation of on-chip memory resources.
However, we found out that the on-chip memory constructs in Revet (e.g, SRAM) lacks the capability
to express run-time determined allocation of on-chip memory units, and Revet's dynamic allocation
is regarding the out-of-order alloc/free.
The language still requires a statically determined pool of on-chip memory resources.

Therefore, we will skip the on-chip memory subtraction of unselected experts when
we calculate the on-chip memory consumption here.


"""

from networkx import MultiDiGraph
import torch

from step_py.datatype import Tile, Float32
from step_py.utility_ops import *
from step_py.ops import (
    LinearOffChipLoad as OffChipLoad,
    Flatten,
    FlatPartition,
    FlatReassemble,
    Accum,
    BinaryMap,
    LinearOffChipLoadRef,
    RepeatStatic,
    UnaryMap,
    Reshape,
    BinaryMapAccum,
    ReshapePadStream,
    RetileStreamify,
)
from step_py.functions import map_accum_fn, map_fn, init_fn, accum_fn
from utils.moe import *

from end_to_end.model_configs import BaseModelConfig


def ws_tile_mn_mk_gemm_reshape_revet(
    step_graph: MultiDiGraph,
    model_config: BaseModelConfig,
    sim_config,
    batch: int,
    input_stream: Union[StepOps, Tuple[StepOps, int]],
    input_for_res_add: Union[StepOps, Tuple[StepOps, int]],
    expert_multihot: torch.Tensor,
    expert_onehot: torch.Tensor,
    expert_weights: torch.Tensor,
    w_gate_list: list[torch.Tensor],
    w_up_list: list[torch.Tensor],
    w_down_list: list[torch.Tensor],
    tile_N: int,  # M
    tile_F: int,  # Gate & Up (K), Down (N)
    mock_bf16: bool,
    par_dispatch: int,
) -> Tuple[
    Union[StepOps, Tuple[StepOps, int]],
    int,
    int,
    List[Union[StepOps, Tuple[StepOps, int]]],
]:
    # Constructs the STeP graph
    op_list = []
    allocated_comp_flops = 0
    unit_expert_on_chip = 0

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
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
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
    #   - After Reshape: [dyn_1, (Dyn + tile_N -1) // tile_N, tile_N] x n_routed_experts (tile: [1, D])
    #   - After Flatten: [(Dyn + tile_N -1) // tile_N, tile_N] x n_routed_experts (tile: [1, D])
    #   - After Accum:   [(Dyn + tile_N -1) // tile_N]         x n_routed_experts (tile: [tile_N, D])

    reshaped_expert_feature_streams = [
        Reshape(
            step_graph,
            (unchunked_expert_feature_streams, i),
            tile_N,
            0,
            write_back_mu=False,
            add_outer_dim=True,
            pad_fn=init_fn.Zero(shape=(1, D), dtype=Float32()),
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(reshaped_expert_feature_streams)

    # In this case, we don't need to specify the outermost 1 is a dynamic dim
    # as it gets flattened with the dyn dim

    flatten_streams = []
    expert_feature_streams = []
    for i in range(model_config.n_routed_experts):
        flatten_op = Flatten(
            step_graph,
            reshaped_expert_feature_streams[i],
            min_rank=1,
            max_rank=2,
        )
        flatten_streams.append(flatten_op)
        op_list.append(flatten_op)

        accum_op = Accum(
            step_graph,
            flatten_op,
            Tile(tile_dtype=Float32(), shape=(tile_N, D)),  # output type
            accum_fn.RetileRow(),
            init_fn.Empty(shape=(0, D), dtype=Float32()),
            1,
            False,
            sim_config["accum_compute_bw"],
        )
        expert_feature_streams.append(accum_op)
        op_list.append(accum_op)  # [dyn_1 * (Dyn + tile_N -1) // tile_N] of tile_N x D

    unit_expert_on_chip += expert_feature_streams[0].on_chip_requirement()

    # ------------ Stage 5: Repeat input features ------------
    # - input stream shape:   [(Dyn + tile_N -1) // tile_N] x n_routed_experts (tile: [tile_N, D])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] x n_routed_experts (tile: [tile_N, D])
    repeated_feature_streams = [
        RepeatStatic(
            step_graph,
            expert_feature_streams[i],
            repeat_factor=F // tile_F,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(repeated_feature_streams)
    unit_expert_on_chip += repeated_feature_streams[0].on_chip_requirement()

    # ------------ Stage 6: Load up parameters ------------
    # - tensor shape: [D, F]
    # - ref stream shape:    [(Dyn + tile_N -1) // tile_N]
    # - per tensor stream shape:                          [F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape: [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [D, tile_F])
    up_loads = [
        LinearOffChipLoadRef(
            graph=step_graph,
            ref=expert_feature_streams[i],
            underlying=w_up_list[i],
            stride=(1, D // D),
            out_shape_tiled=(F // tile_F, 1),
            tile_row=D,
            tile_col=tile_F,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(up_loads)
    unit_expert_on_chip += up_loads[0].on_chip_requirement()

    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F]    (tile: [D, tile_F])
    ready_up_loads = [
        Flatten(
            graph=step_graph,
            input=up_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(ready_up_loads)

    # ------------ Stage 7: Compute the up features ------------
    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, D])
    # - weight stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [D, tile_F])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
    up_feature_streams = [
        BinaryMap(
            step_graph,
            feature,
            weight,
            map_fn.Matmul(weight_transposed=False),
            False,
            sim_config["up_compute_bw"],
        )
        for feature, weight in zip(repeated_feature_streams, ready_up_loads)
    ]
    op_list.extend(up_feature_streams)
    allocated_comp_flops += sim_config["up_compute_bw"] * len(up_feature_streams)

    # ------------ Stage 8: Load gate parameters ------------
    # - tensor shape: [D, F]
    # - ref stream shape:    [(Dyn + tile_N -1) // tile_N]
    # - per tensor stream shape:                          [F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape: [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [D, tile_F])
    gate_loads = [
        LinearOffChipLoadRef(
            graph=step_graph,
            ref=expert_feature_streams[i],
            underlying=w_gate_list[i],
            stride=(1, D // D),
            out_shape_tiled=(F // tile_F, 1),
            tile_row=D,
            tile_col=tile_F,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(gate_loads)
    unit_expert_on_chip += gate_loads[0].on_chip_requirement()

    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [D, tile_F])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F]    (tile: [D, tile_F])
    ready_gate_loads = [
        Flatten(
            graph=step_graph,
            input=gate_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(ready_gate_loads)

    # ------------ Stage 8: Compute the gate features ------------
    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, D])
    # - weight stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [D, tile_F])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
    pre_act_gate_feature_streams = [
        BinaryMap(
            step_graph,
            feature,
            weight,
            map_fn.Matmul(weight_transposed=False),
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
    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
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
    # - input1 stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N1, tile_F])
    # - input2 stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
    # - output stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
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
    # - ref stream shape:    [(Dyn + tile_N -1) // tile_N]
    # - per tensor stream shape:                          [F // tile_F, 1] (tile: [tile_F, D])
    # - output stream shape: [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [tile_F, D])
    down_loads = [
        LinearOffChipLoadRef(
            graph=step_graph,
            ref=expert_feature_streams[i],
            underlying=w_down_list[i],
            stride=(D // D, 1),
            out_shape_tiled=(F // tile_F, D // D),
            tile_row=tile_F,
            tile_col=D,
            par_dispatch=par_dispatch,
            mock_bf16=mock_bf16,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(down_loads)
    unit_expert_on_chip += down_loads[0].on_chip_requirement()

    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F, 1] (tile: [tile_F, D])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_F, D])
    ready_down_loads = [
        Flatten(
            graph=step_graph,
            input=down_loads[i],
            min_rank=0,
            max_rank=1,
        )
        for i in range(model_config.n_routed_experts)
    ]
    op_list.extend(ready_down_loads)

    # ------------ Stage 12: Compute the down features ------------
    # - input stream shape:   [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_N, tile_F])
    # - weight stream shape:  [(Dyn + tile_N -1) // tile_N, F // tile_F] (tile: [tile_F, D])
    # - output stream shape:  [(Dyn + tile_N -1) // tile_N]              (tile: [tile_N, D])
    chunked_down_feature_streams = [
        BinaryMapAccum(
            step_graph,
            feature,
            weight,
            map_accum_fn.Matmul(weight_transposed=False),
            init_fn.Zero(shape=(tile_N, D), dtype=Float32()),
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
    unit_expert_on_chip += chunked_down_feature_streams[0].on_chip_requirement()

    # ------------ Stage 12.5: Partition & Retile outputs for each expert ------------
    # - input stream shape:  [(Dyn + tile_N -1) // tile_N] (tile: [tile_N, D])
    # - output stream shape: [Dyn_retile]                  (tile: [1, D])
    down_feature_streams = [
        RetileStreamify(
            graph=step_graph,
            input=chunked_down_feature_streams[i],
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
    # - input stream shape:   [1, B] (tile: [1, 1])
    # - control stream shape: [1, B]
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
        feature_select_gen_reassemble,  # [1, N]
        reassemble_rank=0,
        switch_cycles=[1 for _ in range(model_config.n_routed_experts)],
        write_back_mu=False,
    )  # [1, N, Ragged]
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

    # add

    return residual_add, unit_expert_on_chip, allocated_comp_flops, op_list
