from networkx import MultiDiGraph
import torch
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, simulate
from step_py.functions import map_fn
from step_py.ops import *
from step_py.utility_ops import *
from itertools import count


def test_metadata_gen():
    step_graph = MultiDiGraph()

    seq_len_metadata_1d = torch.tensor([5, 4, 6, 3, 2, 7], dtype=torch.uint64)
    seq_len_metadata_2d = torch.tensor([[5, 4, 6, 3, 2, 7]], dtype=torch.uint64)
    # output shape: [1,6] => [6] (dtype: tile[1,1])
    metadata_gen = Flatten(
        graph=step_graph,
        input=MetadataGen(
            tensor=seq_len_metadata_1d,
        ),
        min_rank=0,
        max_rank=1,
    )

    out_gold = ConsumerContext(
        graph=step_graph,
        input=metadata_gen,
    )

    # output shape: [1,1,6] => [6] (dtype: tile[1,1])
    tile_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=seq_len_metadata_2d,
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    out_tile_load = PrinterContext(
        graph=step_graph,
        input=tile_load,
    )

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(
        channel_depth=1,
        functional_sim=True,
        mock_bf16=False,
        config_dict={},
    )
    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,
        hbm_config,
        sim_config,
        "/home/ginasohn/step_tl/graph.pb",
    )


def test_filter_last_tile():
    """
    Decomposition works well, where the is_equal will return
    [0, 1] false => Can be interpreated as 1 (=0+1)
    [1, 0] true  => Can be interpreated as 2 (=1+1)
    """
    step_graph = MultiDiGraph()

    # output stream: [6] (dtype: tile[1,1])
    input_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=torch.tensor([[5, 4, 6, 3, 2, 7]], dtype=torch.uint64),
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    seq_len_counter = count(start=0)

    seq_len_metadata = Broadcast(
        graph=step_graph,
        input=input_load,
        num_consumers=3,
    )

    # ======== Original implementation ========
    # input shape:  [DynB,] (tile: [1,1])
    # output shape: [DynB, DynN] (dtype: multihot)
    control_for_partition_value = FilterLastTile(
        graph=step_graph,
        input=(seq_len_metadata, next(seq_len_counter)),
    )

    output_gold = PrinterContext(
        graph=step_graph,
        input=control_for_partition_value,
    )

    # ======= New implementation ========
    counter_for_partition_key = FlatmapCounter(
        graph=step_graph,
        input=(seq_len_metadata, next(seq_len_counter)),
    )
    seq_len_expaned_for_partition_key = ExpandRef(
        graph=step_graph,
        input=ReshapePadStream(
            graph=step_graph,
            input=(seq_len_metadata, next(seq_len_counter)),
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
        ),
        ref=counter_for_partition_key,
        expand_rank=1,
    )
    get_last_tile_idx_for_partition_key = UnaryMap(
        graph=step_graph,
        input=seq_len_expaned_for_partition_key,
        fn=map_fn.SubImmediate(constant=1),
        write_back_mu=False,
        compute_bw=1024,
    )
    control_for_partition_key = BinaryMap(
        graph=step_graph,
        in1=get_last_tile_idx_for_partition_key,
        in2=counter_for_partition_key,
        fn=map_fn.IsEqual(),
        write_back_mu=False,
        compute_bw=1024,
    )
    output_new = ConsumerContext(
        graph=step_graph,
        input=control_for_partition_key,
    )

    step_graph = infer_broadcast(step_graph)

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(
        channel_depth=None,
        functional_sim=True,
        mock_bf16=False,
        config_dict={},
    )
    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,
        hbm_config,
        sim_config,
        "/home/ginasohn/step_tl/graph.pb",
    )


def test_cache_read_addr_gen():
    step_graph = MultiDiGraph()

    index_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=torch.arange(0, 6, dtype=torch.int64)
            .to(torch.uint64)
            .unsqueeze(0),
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    seq_len_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=torch.tensor([[5, 4, 6, 3, 2, 7]], dtype=torch.uint64),
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    seq_len_counter = count(start=0)
    idx_len_counter = count(start=0)

    seq_len_metadata = Broadcast(
        graph=step_graph,
        input=seq_len_load,
        num_consumers=2,
    )
    idx_metadata = Broadcast(
        graph=step_graph,
        input=index_load,
        num_consumers=2,
    )

    # ======== Original implementation ========
    v_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=(idx_metadata, next(idx_len_counter)),
        seq_len=(seq_len_metadata, next(seq_len_counter)),
        row_offset=100,
    )

    output_gold = ConsumerContext(
        graph=step_graph,
        input=v_cache_load_addr,
    )

    # ======= New implementation ========

    v_cache_load_couter = FlatmapCounter(
        graph=step_graph,
        input=(seq_len_metadata, next(seq_len_counter)),
    )
    v_cache_load_mul_offset = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=100),
        write_back_mu=False,
        compute_bw=1024,
    )
    v_cache_addr_repeat = ExpandRef(
        graph=step_graph,
        input=ReshapePadStream(
            graph=step_graph,
            input=v_cache_load_mul_offset,
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
        ),
        ref=v_cache_load_couter,
        expand_rank=1,
    )
    v_cache_load_addr_new = BinaryMap(
        graph=step_graph,
        in1=v_cache_addr_repeat,
        in2=v_cache_load_couter,
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=1024,
    )
    output_new = PrinterContext(
        graph=step_graph,
        input=v_cache_load_addr_new,
    )

    step_graph = infer_broadcast(step_graph)

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(
        channel_depth=None,
        functional_sim=True,
        mock_bf16=False,
        config_dict={},
    )
    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,
        hbm_config,
        sim_config,
        "/home/ginasohn/step_tl/graph.pb",
    )


def test_cache_write_addr_gen():
    step_graph = MultiDiGraph()

    index_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=torch.arange(0, 6, dtype=torch.int64)
            .to(torch.uint64)
            .unsqueeze(0),
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    seq_len_load = Flatten(
        graph=step_graph,
        input=LinearOffChipLoad(
            underlying=torch.tensor([[5, 4, 6, 3, 2, 7]], dtype=torch.uint64),
            stride=(6, 1),
            out_shape_tiled=(1, 6),
            tile_row=1,
            tile_col=1,
            par_dispatch=4,
        ),
        min_rank=0,
        max_rank=2,
    )

    seq_len_counter = count(start=0)
    idx_len_counter = count(start=0)

    seq_len_metadata = Broadcast(
        graph=step_graph,
        input=seq_len_load,
        num_consumers=2,
    )
    idx_metadata = Broadcast(
        graph=step_graph,
        input=index_load,
        num_consumers=2,
    )

    # ======== Original implementation ========
    v_cache_write_back_addr = BinaryMap(
        graph=step_graph,
        in1=(idx_metadata, next(idx_len_counter)),
        in2=(seq_len_metadata, next(seq_len_counter)),
        fn=map_fn.CacheWriteAddrGen(row_offset=100),
        write_back_mu=False,
        compute_bw=0,
    )

    output_gold = ConsumerContext(
        graph=step_graph,
        input=v_cache_write_back_addr,
    )

    # ======= New implementation ========
    k_cache_write_back_base_addr = UnaryMap(
        graph=step_graph,
        input=(idx_metadata, next(idx_len_counter)),
        fn=map_fn.MulImmediate(constant=100),
        write_back_mu=False,
        compute_bw=1024,
    )
    k_cache_write_back_addr = BinaryMap(
        graph=step_graph,
        in1=k_cache_write_back_base_addr,
        in2=(seq_len_metadata, next(seq_len_counter)),
        fn=map_fn.Add(),
        write_back_mu=False,
        compute_bw=1024,
    )

    output_new = PrinterContext(
        graph=step_graph,
        input=k_cache_write_back_addr,
    )

    step_graph = infer_broadcast(step_graph)

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(
        channel_depth=None,
        functional_sim=True,
        mock_bf16=False,
        config_dict={},
    )
    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,
        hbm_config,
        sim_config,
        "/home/ginasohn/step_tl/graph.pb",
    )
