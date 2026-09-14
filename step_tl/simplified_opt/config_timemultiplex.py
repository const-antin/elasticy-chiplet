import torch
import time
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.datatype import Bool, DynTile, Float32, Tile
from step_py.ops import (
    EagerMerge,
    FlatPartition,
    FlatReassemble,
    FlatmapCounter,
    FlatmapFilterRowStreamify,
    LinearOffChipLoad,
    LinearOffChipLoadRef,
    PromoteOuter,
    RandomOffChipLoad,
    RepeatStatic,
    BinaryMap,
    Accum,
    RetileStreamify,
    OffChipStore,
    Flatten,
    ReshapePadStream,
    UnaryMap,
)
from step_py.functions import init_fn, map_fn, map_accum_fn, accum_fn
from step_py.utility_ops import (
    ConsumerContext,
    ExpertAddrGen,
    MetadataGen,
    PrinterContext,
    SelectGen,
)
from utils.draw_graph import save_graph_format
from utils.gold_checking import check_gold_tensor
from utils.moe import topk_to_multihot


def test_simple_config_time_multiplex():
    mock_bf16 = False

    # ======== Input configs ========
    B = 10
    HID = 64
    INTER = 256
    tile_inter = 64
    n_tile_inter = INTER // tile_inter
    tile_b = 4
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

    ################## Overview ##################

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

    ############# [Start] Newly Added & Changed Part #############
    # EagerMerge: Collecting the per-expert computation FCFS
    # [Dyn // tile_b] => [Σ(Dyn // tile_b)] (tile: [tile_b,HID])

    # LinearOffChipLoadRef => Address Generation + RandomOffChipLoad
    # Map (to select (Multihot -> scalar))
    # Map (mul offset)
    # FlatmapEnumerate (n_tile_inter)
    # BinaryMap (add)
    # UnaryMap (add base_addr)
    # = ExpertAddrGen

    # RandomOffChipLoad: [Σ(Dyn // tile_b)] => [Σ(Dyn // tile_b), n_tile_inter] (tile: [HID, tile_inter])
    # data: [2, HID, INTER]

    ############# [End] Newly Added & Changed Part #############

    # ---------- Reshape, Expand (=repeat static) ----------
    # [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b,HID])
    # from EagerMerge data

    # -*-*-*-*-* Map (matmul) -*-*-*-*-*
    # [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b, HID] * [HID, tile_inter] = [tile_b, tile_inter])

    # ---------- accum (retilecol) ----------
    # [Σ(Dyn // tile_b)] (tile: [tile_b, INTER])

    # ---------- Flatmap (fn = retilestreamify) ----------
    # [Dyn] (tile: [1, INTER])

    # ---------- Reassemble ----------
    # [B, 1] (tile: [1, INTER])
    #############################################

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

    per_expert_streams = []
    retile_mask_list = []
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
        # output: [Dyn // tile_b, tile_b]   (tile: [1,HID])
        # Note) For simplicity, we express ((Dyn + tile_b - 1) // tile_b) as (Dyn // tile_b)
        reshape_to_tile = ReshapePadStream(
            graph=step_graph,
            input=flatten_input,
            chunk_size=tile_b,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=init_fn.Zero(shape=(1, HID), dtype=Float32()),
            have_pad_stream=True,
        )

        # ---------- Accum (1d, retile_row) ----------
        # input:  [Dyn // tile_b, tile_b]    (tile: [1,HID])
        # output: [Dyn // tile_b]            (tile: [tile_b,HID])
        retile_row_accum = Accum(
            graph=step_graph,
            input=reshape_to_tile.data_tuple(),
            output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_b, HID)),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, HID), dtype=Float32()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # input:  [Dyn // tile_b, tile_b]    (tile: [1,1])
        # output: [Dyn // tile_b]            (tile: [tile_b,1])
        retile_row_accum_pad = Accum(
            graph=step_graph,
            input=reshape_to_tile.pad_tuple(),
            output_stream_dtype=Tile(tile_dtype=Bool(), shape=(tile_b, 1)),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, 1), dtype=Bool()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )
        retile_mask_list.append(retile_row_accum_pad)

        per_expert_streams.append(retile_row_accum)

    ############# [Start] Newly Added & Changed Part #############
    # input: [Dyn // tile_b] x n_routed_experts (tile: [tile_b,HID])
    # output: (data)   [Σ(Dyn // tile_b)] (tile: [tile_b,HID])
    #         (select) [Σ(Dyn // tile_b)] (dtype: Multihot)
    eager_merge = EagerMerge(
        graph=step_graph,
        inputs=per_expert_streams,
        input_rank=per_expert_streams[0].stream.rank,
    )

    # input:  [Σ(Dyn // tile_b)]    (dtype: Multihot)
    # output:  [Σ(Dyn // tile_b)]   (dtype: u64)
    expert_offset = UnaryMap(
        graph=step_graph,
        input=UnaryMap(
            graph=step_graph,
            input=eager_merge.select_tuple(),
            fn=map_fn.SelectToScalar(),
            write_back_mu=False,
            compute_bw=1024,
        ),
        fn=map_fn.MulImmediate(constant=n_tile_inter),
        write_back_mu=False,
        compute_bw=1024,
    )

    # input:   [Σ(Dyn // tile_b)]                 (dtype: u64)
    # output:  [Σ(Dyn // tile_b), n_tile_inter]   (dtype: u64)
    repeated_expert_offset = RepeatStatic(
        graph=step_graph,
        input=expert_offset,
        repeat_factor=n_tile_inter,
    )

    # input:  [Σ(Dyn // tile_b)]   (dtype: u64)
    # output: [Σ(Dyn // tile_b), n_tile_inter] (tile: u64)
    tile_idx_stream = FlatmapCounter(
        graph=step_graph,
        input=UnaryMap(
            graph=step_graph,
            input=expert_offset,
            fn=map_fn.ToConstInt(constant=n_tile_inter),
            write_back_mu=False,
            compute_bw=1024,
        ),
    )
    tile_idx_stream.stream.shape = expert_offset.stream.shape + (n_tile_inter,)

    # in1, in2: [Σ(Dyn // tile_b), n_tile_inter] (tile: u64)
    # output:   [Σ(Dyn // tile_b), n_tile_inter] (tile: u64)
    addr_stream = BinaryMap(
        graph=step_graph,
        in1=repeated_expert_offset,
        in2=tile_idx_stream,
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=1024,
    )

    weight_load = RandomOffChipLoad(
        graph=step_graph,
        underlying=torch.randn(n_routed_experts, HID, INTER),
        raddr=addr_stream,
        tile_row=HID,
        tile_col=tile_inter,
        base_addr_byte=0,
        par_dispatch=4,
        mock_bf16=mock_bf16,
    )

    ############# [End] Newly Added & Changed Part #############

    # ---------- Reshape, Expand ----------
    # input:  [Σ(Dyn // tile_b)]               (tile: [tile_b,HID])
    # output: [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b,HID])
    # Here, as an syntactic sugar, we use RepeatStatic which is equivalent to Reshape + ExpandStatic
    repeat_input = RepeatStatic(
        graph=step_graph, input=eager_merge.data_tuple(), repeat_factor=n_tile_inter
    )

    # -*-*-*-*-* Map (matmul) -*-*-*-*-*
    # in1: [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b,HID])
    # in2: [Σ(Dyn // tile_b), n_tile_inter] (tile: [HID, tile_inter])
    # out: [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b, tile_inter])
    matmul_map = BinaryMap(
        graph=step_graph,
        in1=repeat_input,
        in2=weight_load,
        fn=map_fn.Matmul(),
        write_back_mu=False,
        compute_bw=1024,
    )

    ############# [Start] Newly Added & Changed Part #############
    # input:  [Σ(Dyn // tile_b), n_tile_inter] (tile: [tile_b, tile_inter])
    # select: [Σ(Dyn // tile_b)]               (dtype: Multihot)
    # output: [Dyn // tile_b, n_tile_inter] x n_routed_experts (tile: [tile_b, tile_inter])
    split_to_per_expert = FlatPartition(
        graph=step_graph,
        input=matmul_map,
        control=eager_merge.select_tuple(),
        partition_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=False,
        num_consumers=n_routed_experts,
    )
    ############# [End] Newly Added & Changed Part #############

    output_streams = []
    for i in range(n_routed_experts):
        # ---------- accum (retilecol) ----------
        # input:  [Dyn // tile_b, n_tile_inter] (tile: [tile_b, tile_inter])
        # output: [Dyn // tile_b]               (tile: [tile_b, INTER])
        retile_col_accum = Accum(
            graph=step_graph,
            input=(split_to_per_expert, i),
            output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_b, INTER)),
            fn=accum_fn.RetileCol(),
            init_fn=init_fn.Empty(shape=(tile_b, 0), dtype=Float32()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # ---------- Flatmap (fn = retilestreamify) ----------
        # input: (data)  [Dyn // tile_b]   (tile: [tile_b, INTER])
        # input: (mask)  [Dyn // tile_b]   (tile: [tile_b, 1])
        # output: [Dyn]             (tile: [1, INTER])
        retile_streamify = FlatmapFilterRowStreamify(
            graph=step_graph,
            input=retile_col_accum,
            mask=retile_mask_list[i],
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

    # save_graph_format(
    #     step_graph,
    #     "/home/ginasohn/step_tl/simplified_opt/config_timemultiplex",
    #     ["png"],
    # )

    # serialize(
    #     step_graph,
    #     "/home/ginasohn/step_tl/step-perf/graph.pb",
    #     False,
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
