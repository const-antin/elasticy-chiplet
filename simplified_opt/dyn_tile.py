import torch
import time
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.datatype import Bool, DynTile, Float32, Tile
from step_py.ops import (
    FlatPartition,
    FlatReassemble,
    FlatmapFilterRowStreamify,
    LinearOffChipLoad,
    LinearOffChipLoadRef,
    PromoteOuter,
    RepeatStatic,
    BinaryMap,
    Accum,
    RetileStreamify,
    OffChipStore,
    Flatten,
    ReshapePadStream,
)
from step_py.functions import init_fn, map_fn, map_accum_fn, accum_fn
from step_py.utility_ops import ConsumerContext, PrinterContext, SelectGen
from utils.draw_graph import save_graph_format
from utils.gold_checking import check_gold_tensor
from utils.moe import topk_to_multihot


def test_simple_dyn_tiling():
    mock_bf16 = False

    # ======== Input configs ========
    B = 10
    HID = 64
    INTER = 256
    tile_inter = 64
    n_tile_inter = INTER // tile_inter
    hw_tile_min = 2
    n_routed_experts = 2

    # ======== Select data generation ========
    expert_indices = torch.tensor(
        [
            [1],
            [0],
            [0],
            [1],
            [1],
            [0],
            [1],
            [0],
            [1],
            [1],
        ]
    )

    # [B, n_activated_experts]

    # ======== Input Tensor generation ========
    torch.manual_seed(5)
    input_tensor = torch.randn(B, HID)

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

    ######################## Overview ########################

    # Input stream: [1, B, 1] (tile: [1, HID])  - I can pull out the flatten but to show how partition rank works, I think this is better
    # Select stream: [1, B] (tile: multihot)

    # ---------- Partition ----------
    # [Dyn, 1]                      (tile: [1,HID])

    # ---------- flatten ----------
    # [Dyn]                         (tile: [1,HID])

    # ---------- reshape----------
    # [Dyn // hw_tile_min, hw_tile_min]                         (tile: [1,HID])
    # ---------- flatten ----------
    # [(Dyn + hw_tile_min - 1) // hw_tile_min * hw_tile_min]    (tile: [1,HID])
    # ---------- Promote ----------
    # [1, (Dyn + hw_tile_min - 1) // hw_tile_min * hw_tile_min]    (tile: [1,HID])
    # For simplicity, we will use round(Dyn) instead of (Dyn + hw_tile_min - 1) // hw_tile_min * hw_tile_min
    # ---------- PromoteOuter----------
    # [1, round(Dyn)]       (tile: [1,HID])

    # ---------- Accum (1d, retile_row) ----------
    # [1]               (tile: [round(Dyn),HID])

    # ********** LinearOffChipLoadRef **********
    # [1] + [1, n_tile_inter] (tile: [HID, tile_inter])
    # ********** Flatten (0,1) **********
    # [1, n_tile_inter] (tile: [HID, tile_inter])

    # ---------- Reshape, Expand (=repeat static) ----------
    # [1, n_tile_inter] (tile: [round(Dyn),HID])

    # -*-*-*-*-* Map (Dynmatmul) -*-*-*-*-*
    # [1, n_tile_inter] (tile: [round(Dyn), HID] * [HID, tile_inter] = [round(Dyn), tile_inter])

    # ---------- accum (retilecol) ----------
    # [1] (tile: [round(Dyn), INTER])

    # ---------- Flatmap (fn = retilestreamify) ----------
    # [round(Dyn)] (tile: [1, INTER])

    # ---------- Reassemble ----------
    # [B, 1] (tile: [1, INTER])
    ##########################################################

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
        # ---------- flatten ----------
        # input:  [Dyn,1] (tile: [1,HID])
        # output: [Dyn]   (tile: [1,HID])
        flatten_input = Flatten(
            graph=step_graph,
            input=(partition, i),
            min_rank=0,
            max_rank=1,
        )

        # ---------- reshape----------
        # input:  [Dyn]                                    (tile: [1,HID])
        # output: [(Dyn + hw_tile_min -1) // hw_tile_min, hw_tile_min]   (tile: [1,HID])
        reshape_to_tile = ReshapePadStream(
            graph=step_graph,
            input=flatten_input,
            chunk_size=hw_tile_min,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=init_fn.Zero(shape=(1, HID), dtype=Float32()),
            have_pad_stream=True,
        )
        # ---------- Flatten & PromoteOuter ----------
        # input: [(Dyn + hw_tile_min -1) // hw_tile_min, hw_tile_min]   (tile: [1,HID])
        # output: [1, round(Dyn)]    (tile: [1,HID])
        # Note) For simplicity, we will use round(Dyn) instead of (Dyn + hw_tile_min - 1) // hw_tile_min * hw_tile_min
        reshape_to_tile_flat = PromoteOuter(
            graph=step_graph,
            input=Flatten(
                graph=step_graph,
                input=reshape_to_tile.data_tuple(),
                min_rank=0,
                max_rank=1,
            ),
        )
        reshape_to_tile_flat_mask = PromoteOuter(
            graph=step_graph,
            input=Flatten(
                graph=step_graph,
                input=reshape_to_tile.pad_tuple(),
                min_rank=0,
                max_rank=1,
            ),
        )

        # ---------- Accum (1d, retile_row) ----------
        # input:  [1, round(Dyn)]   (tile: [1,HID])
        # output: [1]               (tile: [round(Dyn),HID])
        retile_row_accum = Accum(
            graph=step_graph,
            input=reshape_to_tile_flat,
            output_stream_dtype=DynTile(
                tile_dtype=Float32(), shape=(reshape_to_tile_flat.stream.shape[-1], HID)
            ),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, HID), dtype=Float32()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        retile_row_accum_pad = Accum(
            graph=step_graph,
            input=reshape_to_tile_flat_mask,
            output_stream_dtype=DynTile(
                tile_dtype=Bool(), shape=(reshape_to_tile_flat_mask.stream.shape[-1], 1)
            ),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, 1), dtype=Bool()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # ********** LinearOffChipLoadRef **********
        # input (ref):  [1]
        # output:       [1, 1, n_tile_inter] (tile: [HID, tile_inter])
        # (underlying weight: [HID, INTER])
        weight_load = LinearOffChipLoadRef(
            graph=step_graph,
            ref=retile_row_accum,
            underlying=torch.randn(HID, INTER),
            stride=(INTER // tile_inter, 1),
            out_shape_tiled=(HID // HID, INTER // tile_inter),
            tile_row=HID,
            tile_col=tile_inter,
            par_dispatch=4,
        )

        # ********** Flatten  **********
        # input:  [1, 1, n_tile_inter] (tile: [HID, tile_inter])
        # output: [1, n_tile_inter]    (tile: [HID, tile_inter])
        flatten_weight = Flatten(
            graph=step_graph,
            input=weight_load,
            min_rank=0,
            max_rank=1,
        )

        # ---------- Reshape, Expand ----------
        # input:  [1]               (tile: [round(Dyn),HID])
        # output: [1, n_tile_inter] (tile: [round(Dyn),HID])
        # Here, as an syntactic sugar, we use RepeatStatic which is equivalent to Reshape + ExpandStatic
        repeat_input = RepeatStatic(
            graph=step_graph, input=retile_row_accum, repeat_factor=n_tile_inter
        )

        # -*-*-*-*-* Map (matmul) -*-*-*-*-*
        # in1: [1, n_tile_inter] (tile: [round(Dyn),HID])
        # in2: [1, n_tile_inter] (tile: [HID, tile_inter])
        # out: [1, n_tile_inter] (tile: [round(Dyn), tile_inter])
        matmul_map = BinaryMap(
            graph=step_graph,
            in1=repeat_input,
            in2=flatten_weight,
            fn=map_fn.DynMatmul(),
            write_back_mu=False,
            compute_bw=1024,
        )

        # ---------- accum (retilecol) ----------
        # input:  [1, n_tile_inter] (tile: [round(Dyn), tile_inter])
        # output: [1]               (tile: [round(Dyn), INTER])
        retile_col_accum = Accum(
            graph=step_graph,
            input=matmul_map,
            output_stream_dtype=DynTile(
                tile_dtype=Float32(),
                shape=(reshape_to_tile_flat.stream.shape[-1], INTER),
            ),
            fn=accum_fn.RetileCol(),
            init_fn=init_fn.DynEmpty(
                shape=(reshape_to_tile_flat.stream.shape[-1], 0), dtype=Float32()
            ),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # ---------- Flatmap (fn = retilestreamify) ----------
        # input:  [1]   (tile: [round(Dyn), INTER])
        # output: [Dyn] (tile: [1, INTER])
        retile_streamify = FlatmapFilterRowStreamify(
            graph=step_graph,
            input=retile_col_accum,
            mask=retile_row_accum_pad,
        )

        # Replace the Dyndim using the information we already know for more accurate
        # off-chip traffic and on-chip memory usage.
        # In our case, we can use the Dyndim in the output of the partition stream
        retile_streamify.stream.shape = (partition.stream_list[i].shape[0],)

        # # Before retile_streamify shape: (FlatmapFilterRowStreamify_11_dyn,)
        # # After retile_streamify shape: (SelectGen_0_000,)

        output_streams.append(retile_streamify)

    # ---------- Reassemble ----------
    # input:  [Dyn]             (tile: [1, INTER])
    # select: [1, B] (tile: multihot)
    # output: [1, B, 1] (tile: [1, INTER])
    reassemble = FlatReassemble(
        graph=step_graph,
        inputs=output_streams,
        control=load_control,
        reassemble_rank=0,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=True,
    )
    reassemble.stream.shape = reassemble.stream.shape[:-1] + (1,)
    # Note) In the most general form, the output has a shape of [1,B,1]
    # However, since we know the select stream is a one-hot vector, we can replace the
    # dynamic inner dim to 1 for more accurate off-chip traffic and on-chip memory usage.
    # Similar logic also applies for MoEs.

    store = OffChipStore(
        step_graph,
        reassemble,
        par_dispatch=4,
    )

    infer_broadcast(step_graph)

    save_graph_format(
        step_graph,
        "/home/ginasohn/step_tl/simplified_opt/basecase",
        ["png"],
    )

    # serialize(
    #     step_graph,
    #     "/home/ginasohn/step_tl/simplified_opt/dyn_tile_graph.pb",
    #     False,
    # )

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        HBMConfig(64, 32, 2, 2, 1, 14),
        SimConfig(
            channel_depth=None,
            functional_sim=True,
            mock_bf16=mock_bf16,
        ),
        "/home/ginasohn/step_tl/graph.pb",
    )
