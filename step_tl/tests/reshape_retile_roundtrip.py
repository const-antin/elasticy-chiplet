import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, simulate
from step_py.ops import *
from step_py.functions import map_accum_fn, map_fn, init_fn, accum_fn
from utils.gold_checking import check_gold_tensor


def test_reshape_retile_roundtrip():
    torch.manual_seed(0)

    # Create step graph
    step_graph = MultiDiGraph()

    # Create input tensor
    tile_row = 1
    tile_col = 32
    input_tensor = torch.randn(3, 3 * 16, 9 * tile_col)

    # OffChipLoad
    # [1,3,3*16,9] (tile: [1,32])
    input_stream = LinearOffChipLoad(
        underlying=input_tensor,
        stride=(3 * 16 * 9, 9, 1),
        out_shape_tiled=(3, 3 * 16, 9),
        tile_row=tile_row,
        tile_col=tile_col,
        par_dispatch=1,
    )

    # Reshape
    # input stream shape:  [1,3,3*16,9]   (tile: [1,32])
    # output stream shape (data): [1,3,3*16,3,4] (tile: [1,32])
    # output stream shape (mask): [1,3,3*16,3,4] (tile: [1,1])
    reshape = ReshapePadStream(
        graph=step_graph,
        input=input_stream,
        chunk_size=4,
        reshape_rank=0,
        write_back_mu=False,
        add_outer_dim=False,
        pad_fn=init_fn.Zero(shape=(1, 32), dtype=Float32()),
    )

    # Accum (RetileRow)
    # input stream shape:  [1,3,3*16,3,4] (tile: [1,32])
    # output stream shape: [1,3,3*16,3]   (tile: [4,32])
    data_accum = Accum(
        step_graph,
        (reshape, 0),
        Tile(tile_dtype=Float32(), shape=(4, 32)),  # output type
        accum_fn.RetileRow(),
        init_fn.Empty(shape=(0, 32), dtype=Float32()),
        1,
        False,
        1024,
    )

    # input stream shape:  [1,3,3*16,3,4] (tile: [1,1])
    # output stream shape: [1,3,3*16,3]   (tile: [4,1])
    mask_accum = Accum(
        step_graph,
        (reshape, 1),
        Tile(tile_dtype=Bool(), shape=(4, 1)),  # output type
        accum_fn.RetileRow(),
        init_fn.Empty(shape=(0, 1), dtype=Bool()),
        1,
        False,
        1024,
    )

    # FlatmapFilterRowStreamify
    # input stream shape (data): [1,3,3*16,3] (tile: [4,32])
    # input stream shape (mask): [1,3,3*16,3] (tile: [4,1])
    # output stream shape:       [1,3,3*16,9] (tile: [1,32])
    flatmap_filter_row_streamify = FlatmapFilterRowStreamify(
        step_graph,
        data_accum,
        mask_accum,
    )

    # as we know the input stream shape, we substitue the symbol
    flatmap_filter_row_streamify.stream.shape = (1, 3, 3 * 16, 9)

    # OffChipStore
    output_store = OffChipStore(
        step_graph,
        flatmap_filter_row_streamify,
        par_dispatch=1,
        store_file_name="output",
    )

    step_graph = infer_broadcast(step_graph)

    # Simulate
    cycles = 0
    duration_ms = 0
    duration_s = 0

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(channel_depth=2, functional_sim=True, mock_bf16=False)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "/home/ginasohn/step_tl/graph.pb",
    )

    # Gold Check
    check_gold_tensor(output_store.store_file_name, input_tensor, delete_npy=True)
