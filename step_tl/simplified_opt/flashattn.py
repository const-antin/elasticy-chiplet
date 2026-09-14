from types import NoneType
from networkx import MultiDiGraph
from typing import Dict, Union, Tuple, List
from itertools import count

from step_py.functions import accum_fn, map_accum_fn, map_fn, init_fn
from step_py.ops import *
from step_py.utility_ops import *


def build_flashattn_graph(
    par_region_idx: int,
    step_graph: MultiDiGraph,
    model_config,
    query: Union[
        StepOps, Tuple[StepOps, int]
    ],  # [DynB,1]  (tile: [query_per_kvhead,D])
    k_cache_underlying: torch.Tensor,
    idx_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    seq_len_metadata: Union[StepOps, Tuple[StepOps, int]],  # Broadcast node
    cache_row_offset_tiled: int,
    tile_N: int,
    par_dispatch: int,
    mock_bf16: bool,
    compute_bw: Dict[str, int],
    channel_dict: Dict[int, int],
) -> Tuple[Union[StepOps, Tuple[StepOps, int]], Dict[int, int], StepOps]:
    """
    Dimensions:
    - DynB: batch dimension (= dimension for requests routed to this region) (dynamic regular)
    - D: head dimension (static)
    - DynN: tiled sequence length dimension (dynamic ragged)


    Tile sizes:
    - D: tile size for the head dimension (static)
         (As it is a static dim, we use an integer for both the dimension and tile size)
    - tileN: tile size for the sequence length dimension (static)


    Inputs:
    - query:    [DynB]       (tile: [query_per_kvhead,D])
    - key:      [DynB]       (tile: [1,D])
    - value:    [DynB]       (tile: [1,D])
    - K cache:  [DynB, DynN] (tile: [tileN,D])
    - v cache:  [DynB, DynN] (tile: [tileN,D])

    - idx_metadata:     [DynB] (tile: [1,1])
        - contains the index of the incoming q,k,v
        - Used in three places (i.e., the length of the list should be 3)
            - Address generation for writing back the tile with the new key and value appended to the KV cache (2 - one each for K and V)
            - Address generation for writing back the output (1)

    - seq_len_metadata: [DynB] (tile: [1,1])
        - contains the number of tiles for each request (the tile number considers having space for appending the new key, value)
        - Used in four places (i.e., the length of the list should be query_per_kvhead)
            - Selection stream for the partition used to append to the last tile (2 - one each for K and V)
            - Address generation for writing back the tile with the new key and value appended to the KV cache (2 - one each for K and V)


    Outputs:
    - output:   [DynB, DynN] (tile: [query_per_kvhead,D])
    """

    # idx_len_counter = count(start=0)
    # seq_len_counter = count(start=0)
    # print(next(counter))  # 0
    # print(next(counter))  # 1

    # ------------ Stage 1: Load K cache------------
    # input shape (idx): [DynB] (tile: [1,1])
    # input shape (seq_len): [DynB] (tile: [1,1])
    # output shape: [DynB, DynN] (tile: [1,1])
    k_cache_load_addr = CacheReadAddrGen(
        graph=step_graph,
        idx=idx_metadata,  # (idx_metadata, next(idx_len_counter)),
        seq_len=seq_len_metadata,  # (seq_len_metadata, next(seq_len_counter)),
        row_offset=cache_row_offset_tiled,
    )

    # input shape: [DynB, DynN] (tile: [1,1])
    # output shape: [DynB, DynN] (tile: [tileN,D])
    k_cache = RandomOffChipLoad(
        graph=step_graph,
        underlying=k_cache_underlying,
        raddr=k_cache_load_addr,
        tile_row=tile_N,
        tile_col=model_config.head_dim,
        base_addr_byte=0,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
    )

    # ------------ Stage 7: Format query ------------
    # input shape:  [DynB, 1]    (tile: [query_per_kvhead,D])
    # output shape: [DynB, DynN] (tile: [query_per_kvhead,D])
    expanded_query = ExpandRef(
        graph=step_graph,
        input=query,
        ref=k_cache,
        expand_rank=1,
    )

    # ------------ Stage 8: QKT ------------
    # input1 shape: [DynB, DynN] (tile: [query_per_kvhead,D])
    # input2 shape: [DynB, DynN] (tile: [tileN,D])
    # output shape: [DynB,] (tile: [query_per_kvhead,tileN])
    qkt = BinaryMapAccum(
        graph=step_graph,
        in1=expanded_query,
        in2=k_cache,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(
            shape=(model_config.query_per_kvhead, tile_N),
            dtype=Float32(),
        ),
        rank=1,
        write_back_mu=False,
        compute_bw=compute_bw["qkt"],
    )

    return k_cache, channel_dict, qkt
