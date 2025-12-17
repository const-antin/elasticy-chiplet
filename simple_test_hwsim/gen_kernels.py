from dataclasses import dataclass
import numpy as np
import torch
import csv
import time
from networkx import MultiDiGraph

from dyn_tiling.test_weight_stationary_hwsim_gemm import run_ws_tile_mn_mk
from dyn_tiling.test_weight_stationary_hwsim_gemm_dyn_tile import (
    run_ws_tile_mn_mk_dyn_tile,
)
from dyn_tiling.test_weight_stationary_hwsim_gemm_revet import run_ws_tile_mn_mk_revet
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from sim.hwsim_ser import serialize as hwsim_serialize
from step_py.datatype import Float32
from step_py.ops import (
    DynOffChipStore,
    FlatPartition,
    FlatReassemble,
    LinearOffChipLoad,
    LinearOffChipLoadRef,
    PromoteOuter,
    BinaryMapAccum,
    RepeatStatic,
    BinaryMap,
    OffChipStore,
    Reshape,
    Flatten,
    ReshapePadStream,
)
from step_py.functions import init_fn, map_fn, map_accum_fn
from step_py.utility_ops import SelectGen
from utils.draw_graph import save_graph_format
from utils.gold_checking import check_gold_tensor
from utils.moe import topk_to_multihot
from sim.hwsim_ser import HWSimConfig
from sim.hwsim_ser import serialize as hwsim_serialize


def test_gemm_tile():
    mock_bf16 = False

    M, K, N = 64, 128, 96

    input_tensor = torch.randn(M, K)
    liner = torch.nn.Linear(K, N, bias=False)
    weight_tensor = liner.weight.T.detach().clone().contiguous()  # [K, N]
    gold = liner(input_tensor).detach().clone().contiguous()

    tile_m = 16
    tile_k = K
    tile_n = 32

    step_graph = MultiDiGraph()

    # output sream: [1, M // tile_m, 1] (tile shape: [tile_m, tile_k])
    load_input = LinearOffChipLoad(
        underlying=input_tensor,
        stride=(K // tile_k, 1),
        out_shape_tiled=(M // tile_m, K // tile_k),
        tile_row=tile_m,
        tile_col=tile_k,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # input stream: [1, M // tile_m, 1, N // tile_n] (tile shape: [tile_m, tile_k])
    repeated_input = RepeatStatic(
        step_graph,
        load_input,
        repeat_factor=N // tile_n,
    )

    # input stream: [1, M // tile_m, 1, N // tile_n] (tile shape: [tile_m, tile_k])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_k])
    formatted_inut = Flatten(
        step_graph,
        repeated_input,
        min_rank=0,
        max_rank=1,
    )

    # output stream: [1, M // tile_m, N // tile_n, 1] (tile shape: [tile_n, tile_k])
    load_weight = LinearOffChipLoad(
        underlying=weight_tensor,
        stride=(0, 1, N // tile_n),
        out_shape_tiled=(
            M // tile_m,
            N // tile_n,
            K // tile_k,
        ),
        tile_row=tile_k,
        tile_col=tile_n,
        par_dispatch=4,
        mock_bf16=mock_bf16,
        transposed=True,
    )

    # input stream: [1, M // tile_m, N // tile_n, 1] (tile shape: [tile_n, tile_k]])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_n, tile_k])
    formatted_weight = Flatten(
        step_graph,
        load_weight,
        min_rank=0,
        max_rank=1,
    )

    # input stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_k])
    #               [1, M // tile_m, N // tile_n] (tile shape: [tile_n, tile_k])
    # output stream: [1, M // tile_m, N // tile_n] (tile shape: [tile_m, tile_n])
    gemm = BinaryMap(
        step_graph,
        formatted_inut,
        formatted_weight,
        map_fn.Matmul(weight_transposed=True),
        True,
        compute_bw=1024,
    )

    output_stream = OffChipStore(
        step_graph,
        gemm,
        par_dispatch=4,
    )

    infer_broadcast(step_graph)

    save_graph_format(
        step_graph,
        "/home/ginasohn/step_tl/simple_test_hwsim/gemm/simple_kernel_gemm",
        ["png"],
    )

    functional_sim = False

    # serialize(
    #     step_graph,
    #     f"/home/ginasohn/step_tl/graph.pb",
    #     functional_sim,
    # )

    hwsim_serialize(
        step_graph,
        f"/home/ginasohn/step_tl/simple_test_hwsim/gemm/simple_gemm_hwsim_1103.pb",
        functional_sim,
        hwsim_config=HWSimConfig(
            hw_tile_size=16,
            hex_file_dim_max=8,
            select_gen_hex_len=128 // 4,
            metadata_gen_hex_len=32 // 4,
        ),
    )

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     HBMConfig(64, 32, 2, 2, 1, 14),
    #     SimConfig(
    #         channel_depth=None,
    #         functional_sim=functional_sim,
    #         mock_bf16=mock_bf16,
    #     ),
    #     "/home/ginasohn/step_tl/graph.pb",
    # )

    if functional_sim:
        check_gold_tensor(output_stream.store_file_name, gold)
        np.save("simple_test_hwsim/gemm/output.npy", gold)


def test_partition():
    mock_bf16 = False

    # ======== Input configs ========
    B = 32
    HID = 512
    n_routed_experts = 8

    # ======== Select data generation ========
    iter = 8
    layer = 10
    expert_selection_file = f"/home/ginasohn/expert_routing/processed_mixtral/expr_per_layer/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]

    # ======== Input Tensor generation ========
    B = expert_indices.shape[0]
    torch.manual_seed(5)
    input_tensor = torch.randn(B, HID)

    # ======== Gold calculation ========
    per_expert_input = [[] for _ in range(n_routed_experts)]
    for i in range(B):
        expert_idx0 = expert_indices[i][0]
        expert_idx1 = expert_indices[i][1]

        per_expert_input[expert_idx0].append(input_tensor[i].unsqueeze(0))
        per_expert_input[expert_idx1].append(input_tensor[i].unsqueeze(0))

    for i in range(n_routed_experts):
        per_expert_input[i] = torch.cat(per_expert_input[i], dim=0)

    # ======== Step Graph generation ========
    step_graph = MultiDiGraph()

    # output stream shape: [1, B] (tile: Multihot)
    load_control = SelectGen(
        is_multihot=True,
        tensor=topk_to_multihot(expert_indices, n_routed_experts),
        n=n_routed_experts,
    )

    # output stream shape: [1, B, 1] (tile: [1, HID])
    load_input = LinearOffChipLoad(
        underlying=input_tensor,  # [B, HID]
        stride=(1, 1),
        out_shape_tiled=(B, 1),
        tile_row=1,
        tile_col=HID,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # logical tiling: [32,512] -> [32,1] (tile: [1,512])
    # physical tiling: [1,512] -> [1,32] (tile: [16,16])

    # input data stream shape: [1, B, 1] (tile: tile[1, HID])
    # input select stream shape: [1, B] (tile: multihot)
    # output stream shape: [Dyn, 1] x n_routed_experts (tile: [1, HID])
    partition = FlatPartition(
        step_graph,
        load_input,
        load_control,
        partition_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=True,
        num_consumers=n_routed_experts,
    )

    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(
        expert_indices.flatten(), minlength=n_routed_experts
    ).tolist()
    for i in range(n_routed_experts):
        # replace the stream shape based on the bincount to avoid using
        # dynoffchipstore (goal of this test is to test the partition)
        print(f"partition.stream_list[i].shape: {partition.stream_list[i].shape}")
        partition.stream_list[i].shape = (expert_counts[i], 1)

    # input stream shape: [Dyn, 1] x n_routed_experts (tile: [1, HID])
    # output stream shape: [1, Dyn, 1] x n_routed_experts (tile: [1, HID])
    expert_store = [
        OffChipStore(
            step_graph,
            PromoteOuter(step_graph, (partition, i)),
            par_dispatch=4,
            store_file_name=f"expert_{i}",
        )
        for i in range(n_routed_experts)
    ]

    infer_broadcast(step_graph)

    # save_graph_format(
    #     step_graph,
    #     "/home/ginasohn/step_tl/simple_test_hwsim/partition/simple_partition",
    #     ["png"],
    # )

    functional_sim = True
    # When you are only doing the timing simulation, you will still need the SelectGen_0.npy

    # serialize(
    #     step_graph,
    #     f"/home/ginasohn/step_tl/simple_test_hwsim/partition/simple_partition_{'full' if functional_sim else 'timing'}.pb",
    #     functional_sim,
    # )

    hwsim_serialize(
        step_graph,
        f"/home/ginasohn/step_tl/simple_test_hwsim/partition/simple_partition_1101.pb",
        functional_sim,
        hwsim_config=HWSimConfig(
            hw_tile_size=16,
            hex_file_dim_max=8,
            select_gen_hex_len=128 // 4,
            metadata_gen_hex_len=32 // 4,
        ),
    )

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     HBMConfig(64, 32, 2, 2, 1, 14),
    #     SimConfig(
    #         channel_depth=None,
    #         functional_sim=functional_sim,
    #         mock_bf16=mock_bf16,
    #     ),
    #     "/home/ginasohn/step_tl/graph.pb",
    # )

    # for i in range(n_routed_experts):
    #     check_gold_tensor(expert_store[i].store_file_name, per_expert_input[i])
    #     np.save(
    #         f"/home/ginasohn/step_tl/simple_test_hwsim/partition/expert_{i}.npy",
    #         per_expert_input[i],
    #     )


def test_reassemble():
    mock_bf16 = False

    # ======== Input configs ========
    B = 32
    HID = 512
    n_routed_experts = 8

    # ======== Select data generation ========
    iter = 8
    layer = 10
    expert_selection_file = f"/home/ginasohn/expert_routing/processed_mixtral/expr_per_layer/iter_{iter:03d}_layer_{layer:03d}.npz"
    expert_indices_npz = np.load(expert_selection_file)
    expert_indices = torch.from_numpy(
        expert_indices_npz["data"]
    )  # [B, n_activated_experts]
    # expert_counts: [n_routed_experts] (bincount across all batches)
    expert_counts = torch.bincount(
        expert_indices.flatten(), minlength=n_routed_experts
    ).tolist()

    # ======== Input Tensor generation ========
    B = expert_indices.shape[0]
    torch.manual_seed(5)
    batch_tensors = [torch.randn(1, HID) for _ in range(B)]

    per_expert_input = [[] for _ in range(n_routed_experts)]
    for i in range(B):
        expert_idx0 = expert_indices[i][0]
        expert_idx1 = expert_indices[i][1]

        per_expert_input[expert_idx0].append(batch_tensors[i])
        per_expert_input[expert_idx1].append(batch_tensors[i])

    for i in range(n_routed_experts):
        per_expert_input[i] = torch.cat(per_expert_input[i], dim=0)

    gold_tensor = (
        torch.cat([batch_tensors[i // 2] for i in range(2 * B)], dim=0)
        .detach()
        .clone()
        .contiguous()
    )

    # for i in range(n_routed_experts):
    #     print(f"per_expert_input: {per_expert_input[i][0:3]}")
    # print(f"gold_tensors: {gold_tensor[0:5]}")
    # print(f"expert_indices: {expert_indices[0:5]}")

    # ======== Step Graph generation ========
    step_graph = MultiDiGraph()

    # output stream shape: [1, B] (tile: Multihot)
    load_control = SelectGen(
        is_multihot=True,
        tensor=topk_to_multihot(expert_indices, n_routed_experts),
        n=n_routed_experts,
    )

    # output stream shape: [1, dyn, 1] (tile: [1, HID])
    input_loaders = [
        LinearOffChipLoad(
            underlying=per_expert_input[i],
            stride=(1, 1),
            out_shape_tiled=(expert_counts[i], 1),
            tile_row=1,
            tile_col=HID,
            par_dispatch=4,
            mock_bf16=mock_bf16,
        )
        for i in range(n_routed_experts)
    ]

    # input stream shape: [1, dyn, 1] (tile: [1, HID])
    # output stream shape: [dyn, 1] (tile: [1, HID])
    flattened_inputs = [
        Flatten(
            step_graph,
            load_input,
            min_rank=1,
            max_rank=2,
        )
        for load_input in input_loaders
    ]

    # input data stream shape: [dyn, 1] x n_routed_experts (tile: [1, HID])
    # input select stream shape: [1, B] (tile: multihot)
    # output stream shape: [1, B, dyn2, 1] (tile: [1, HID])
    reassemble = FlatReassemble(
        step_graph,
        flattened_inputs,
        load_control,
        reassemble_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=True,
    )
    print(f"reassemble.stream.shape: {reassemble.stream.shape}")
    reassemble.stream.shape = (
        load_control.stream.shape + (2,) + flattened_inputs[0].stream.shape[-1:]
    )
    print(f"reassemble.stream.shape: {reassemble.stream.shape}")

    # input stream shape: [1, B, 2, 1] (tile: [1, HID])
    # output stream shape: [1, B*2, 1] (tile: [1, HID])
    expert_store = OffChipStore(
        step_graph,
        Flatten(
            step_graph,
            reassemble,
            min_rank=1,
            max_rank=2,
        ),
        par_dispatch=4,
    )

    infer_broadcast(step_graph)

    # save_graph_format(
    #     step_graph,
    #     "/home/ginasohn/step_tl/simple_test_hwsim/reassemble/simple_kernel_reassemble",
    #     ["png"],
    # )

    functional_sim = False

    # serialize(
    #     step_graph,
    #     f"/home/ginasohn/step_tl/simple_test_hwsim/reassemble/simple_reassemble_{'full' if functional_sim else 'timing'}.pb",
    #     functional_sim,
    # )

    hwsim_serialize(
        step_graph,
        f"/home/ginasohn/step_tl/simple_test_hwsim/reassemble/simple_reassemble_1101.pb",
        functional_sim,
        hwsim_config=HWSimConfig(
            hw_tile_size=16,
            hex_file_dim_max=8,
            select_gen_hex_len=128 // 4,
            metadata_gen_hex_len=32 // 4,
        ),
    )

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     HBMConfig(64, 32, 2, 2, 1, 14),
    #     SimConfig(
    #         channel_depth=None,
    #         functional_sim=functional_sim,
    #         mock_bf16=mock_bf16,
    #     ),
    #     "/home/ginasohn/step_tl/graph.pb",
    # )

    # if functional_sim:
    #     check_gold_tensor(expert_store.store_file_name, gold_tensor)
    #     np.save(
    #         "/home/ginasohn/step_tl/simple_test_hwsim/reassemble/output.npy",
    #         gold_tensor,
    #     )


def test_simple_example():
    mock_bf16 = False

    # ======== Input configs ========
    B = 8
    HID = 128
    INTER = 64
    tile_hid = 32
    tile_b = 32
    n_routed_experts = 2

    # ======== Select data generation ========
    expert_indices = torch.tensor(
        [
            [0, 1],
            [1, 0],
            [0, 1],
            [1, 0],
            [1, 0],
            [1, 0],
            [0, 1],
            [1, 0],
        ]
    )
    # [B, n_activated_experts]

    # 5, 3

    # ======== Input Tensor generation ========
    torch.manual_seed(5)
    input_tensor = torch.randn(B * tile_b, HID)

    step_graph = MultiDiGraph()

    # stream shape: [1, B] (tile: Multihot)
    load_control = SelectGen(
        is_multihot=True,
        tensor=topk_to_multihot(expert_indices, n_routed_experts),
        n=n_routed_experts,
    )

    # underlying: [B*tile_b, HID]
    # output stream: [1, B, HID // tile_hid] (tile: [tile_b, tile_hid])
    load_input = LinearOffChipLoad(
        underlying=input_tensor,  # [B*tile_b, HID]
        stride=(HID // tile_hid, 1),
        out_shape_tiled=(B, HID // tile_hid),
        tile_row=tile_b,
        tile_col=tile_hid,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    # partition
    # input: [1, B, HID // tile_hid] (tile: [tile_b, tile_hid])
    # select: [1, B] (tile: multihot)
    # output: [Dyn, HID // tile_hid] x n_routed_experts (tile: [tile_b, tile_hid])
    partition = FlatPartition(
        step_graph,
        load_input,
        load_control,
        partition_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=False,
        num_consumers=n_routed_experts,
    )

    output_streams = []
    for i in range(n_routed_experts):
        # underlying weight: [HID, INTER]
        # ref (partition,i): [Dyn, HID // tile_hid]
        # output: [Dyn, HID // tile_hid, 1] (tile: [INTER, tile_hid])
        # output: [Dyn, HID // tile_hid] (tile: [INTER, tile_hid])
        weight_load = Flatten(
            graph=step_graph,
            input=LinearOffChipLoadRef(
                graph=step_graph,
                underlying=torch.randn(HID, INTER),
                ref=(partition, i),
                stride=(1, 1),
                out_shape_tiled=(HID // tile_hid, 1),
                tile_row=tile_hid,
                tile_col=INTER,
                par_dispatch=4,
                mock_bf16=mock_bf16,
                transposed=True,
                trigger_rank=1,
            ),
            min_rank=0,
            max_rank=1,
        )

        # input: [Dyn, HID // tile_hid] x n_routed_experts (tile: [tile_b, tile_hid])
        # weight: [Dyn, HID // tile_hid] (tile: [INTER, tile_hid])
        # output: [Dyn] x n_routed_experts (tile: [tile_b, INTER])
        # output: [Dyn, 1] x n_routed_experts (tile: [tile_b, INTER])
        matmul = ReshapePadStream(
            graph=step_graph,
            input=BinaryMapAccum(
                graph=step_graph,
                in1=(partition, i),
                in2=weight_load,
                fn=map_accum_fn.Matmul(weight_transposed=True),
                init_fn=init_fn.Zero(shape=(tile_b, INTER), dtype=Float32()),
                rank=1,
                write_back_mu=False,
                compute_bw=1024,
            ),
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
        )
        output_streams.append(matmul)

    # input: [Dyn, 1] x n_routed_experts (tile: [tile_b, INTER])
    # select: [1, B] (tile: multihot)
    # output: [1, B, dyn, 1] (tile: [tile_b, INTER])
    # output: [1, B, 1, 1] (tile: [tile_b, INTER])
    reassemble = FlatReassemble(
        graph=step_graph,
        inputs=output_streams,
        control=load_control,
        reassemble_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=True,
    )
    reassemble.stream.shape = (
        reassemble.stream.shape[:-2] + (1,) + reassemble.stream.shape[-1:]
    )

    flatten_out = Flatten(
        graph=step_graph,
        input=reassemble,
        min_rank=0,
        max_rank=1,
    )

    store = OffChipStore(
        step_graph,
        flatten_out,
        par_dispatch=4,
        store_file_name=f"expert_matmul_{i}",
    )

    infer_broadcast(step_graph)

    save_graph_format(
        step_graph,
        "/home/ginasohn/step_tl/simple_test_hwsim/paper_plot/simple_plot",
        ["png"],
    )

    # serialize(
    #     step_graph,
    #     f"/home/ginasohn/step_tl/simple_test_hwsim/partition/simple_partition_{'full' if functional_sim else 'timing'}.pb",
    #     functional_sim,
    # )

    hwsim_serialize(
        step_graph,
        f"/home/ginasohn/step_tl/simple_test_hwsim/paper_plot/simple_plot_example.pb",
        False,
        hwsim_config=HWSimConfig(
            hw_tile_size=16,
            hex_file_dim_max=8,
            select_gen_hex_len=128 // 4,
            metadata_gen_hex_len=32 // 4,
        ),
    )

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     HBMConfig(64, 32, 2, 2, 1, 14),
    #     SimConfig(
    #         channel_depth=None,
    #         functional_sim=False,
    #         mock_bf16=mock_bf16,
    #     ),
    #     "/home/ginasohn/step_tl/graph.pb",
    # )
