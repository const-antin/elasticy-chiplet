import torch
import time
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.datatype import Float32
from step_py.ops import (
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


def test_simple_example():
    mock_bf16 = False

    # ======== Input configs ========
    B = 10
    HID = 64
    INTER = 256
    tile_inter = 64
    n_tile_inter = INTER // tile_inter
    tile_b = 1
    n_routed_experts = 2

    # ======== Select data generation ========
    expert_indices = torch.tensor(
        [
            [0, 1],
            [1, 0],
            [1, 0],
            [0, 1],
            [0, 1],
            [1, 0],
            [0, 1],
            [1, 0],
            [0, 1],
            [0, 1],
        ]
    )

    # [B, n_activated_experts]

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

    # output stream: [1, B, 1] (tile: [1, HID])
    # underlying: [B, HID]
    load_input = LinearOffChipLoad(
        underlying=input_tensor,  # [B, HID]
        stride=(HID // HID, 1),
        out_shape_tiled=(B, HID // HID),
        tile_row=1,
        tile_col=HID,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    """
    Overview:
    
    # Input stream: [1, B, 1] (tile: [1, HID])  - I can pull out the flatten but to show how partition rank works, I think this is better
    # Select stream: [1, B] (tile: multihot)

    # ---------- Partition ----------
    # [Dyn, 1]                      (tile: [1,HID])
    # ---------- flatten ----------
    # [Dyn]                         (tile: [1,HID])
    # ---------- reshape----------
    # [Dyn // tile_b, tile_b]       (tile: [1,HID])
    # ---------- Accum (1d, retile_row) ----------
    # [Dyn // tile_b]               (tile: [tile_b,HID])

    # ********** LinearOffChipLoadRef **********
    # [Dyn // tile_b] + [1, n_tile_inter] (tile: [HID, tile_inter])
    # ********** Flatten (1,2) **********
    # [Dyn // tile_b, n_tile_inter] (tile: [HID, tile_inter])

    # ---------- Reshape, Expand (=repeat static) ----------
    # [Dyn // tile_b, n_tile_inter] (tile: [tile_b,HID])

    # -*-*-*-*-* Map (matmul) -*-*-*-*-*
    # [Dyn // tile_b, n_tile_inter] (tile: [tile_b, HID] * [HID, tile_inter] = [tile_b, tile_inter])

    # ---------- accum (add) ----------
    # [Dyn // tile_b] (tile: [tile_b, tile_inter])

    # ---------- Flatmap (fn = retilestreamify) ----------
    # [Dyn] (tile: [1, tile_inter])

    # ---------- Reassemble ----------
    # [B, 1] (tile: [1, tile_inter])
    """

    # partition
    # input: [1, B, 1] (tile: [1, HID])
    # select: [1, B] (tile: multihot)
    # output: [Dyn, 1] x n_routed_experts (tile: [1, HID])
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
        # ref (partition,i): [Dyn, 1]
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

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        HBMConfig(64, 32, 2, 2, 1, 14),
        SimConfig(
            channel_depth=None,
            functional_sim=False,
            mock_bf16=mock_bf16,
        ),
        "/home/ginasohn/step_tl/graph.pb",
    )
