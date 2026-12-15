"""STeP Artifact Attention Core benchmark (Slide 65 & 67).

Shapes:
  Q:      [B, 4, 64]   (Float32), tile (4, 64),  stream [1, B, 1]
  K:      [B, 64, 64]  (Float32), tile (16, 64), stream [1, B, 4]
  V:      [B, 64, 64]  (Float32), tile (16, 64), stream [1, B, 4]
  output: [B, 4, 64]   (Float32), tile (4, 64),  stream [1, B, 1]

Batch size B defaults to 4 (Slide 65 base) and can be overridden via the
STEP_ATTENTION_B environment variable or the `batch` argument.
"""

import os
import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32, Tile
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import (
    Accum,
    BinaryMap,
    BinaryMapAccum,
    LinearOffChipLoad,
    OffChipStore,
    RepeatRef,
    Reshape,
    UnaryMap,
)

OUTPUT_STEM = "step_artifact_attention_core"
DEFAULT_SEED = 42

Q_PER_KV = 4
HEAD_DIM = 64
SEQ_LEN = 64
TILE_N = 16
N_TILES = SEQ_LEN // TILE_N  # 4
COMPUTE_BW = 2048
PAR_DISPATCH = 4


def build_graph(seed: int = DEFAULT_SEED, batch: int | None = None) -> MultiDiGraph:
    """Build the Attention Core STeP graph matching Slide 65."""
    torch.manual_seed(seed)
    np.random.seed(seed)

    b = int(os.environ.get("STEP_ATTENTION_B", "4")) if batch is None else int(batch)
    if b <= 0:
        raise ValueError(f"batch must be positive, got {b}")

    q_tensor = torch.randn(b, Q_PER_KV, HEAD_DIM, dtype=torch.float32)
    k_tensor = torch.randn(b, SEQ_LEN, HEAD_DIM, dtype=torch.float32)
    v_tensor = torch.randn(b, SEQ_LEN, HEAD_DIM, dtype=torch.float32)

    step_graph = MultiDiGraph()

    # OffChipLoad_0 (Q): [1, B], Tile(Float32, (4, 64))
    # (Using RepeatRef instead of ExpandRef because Elasticy's compiler
    # does not yet implement ExpandRef in downtiler / eliminate_streamify;
    # RepeatRef produces the identical [1, B, 4] stream driven by K.)
    load_q = LinearOffChipLoad(
        underlying=q_tensor,
        stride=(1,),
        out_shape_tiled=(b,),
        tile_row=Q_PER_KV,
        tile_col=HEAD_DIM,
        par_dispatch=PAR_DISPATCH,
    )

    # OffChipLoad_1 (K): [1, B, 4], Tile(Float32, (16, 64))
    load_k = LinearOffChipLoad(
        underlying=k_tensor,
        stride=(N_TILES, 1),
        out_shape_tiled=(b, N_TILES),
        tile_row=TILE_N,
        tile_col=HEAD_DIM,
        par_dispatch=PAR_DISPATCH,
    )

    # OffChipLoad_2 (V): [1, B, 4], Tile(Float32, (16, 64))
    load_v = LinearOffChipLoad(
        underlying=v_tensor,
        stride=(N_TILES, 1),
        out_shape_tiled=(b, N_TILES),
        tile_row=TILE_N,
        tile_col=HEAD_DIM,
        par_dispatch=PAR_DISPATCH,
    )

    # RepeatRef_3 (semantic equivalent of ExpandRef_3): [1, B, 4], Tile(Float32, (4, 64))
    expanded_q = RepeatRef(
        graph=step_graph,
        input=load_q,
        ref=load_k,
    )

    # BinaryMap_4 (Matmul, weight_transposed=True): [1, B, 4], Tile(Float32, (4, 16))
    qkt = BinaryMap(
        graph=step_graph,
        in1=expanded_q,
        in2=load_k,
        fn=map_fn.Matmul(weight_transposed=True),
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # UnaryMap_5 (Exp): [1, B, 4], Tile(Float32, (4, 16))
    exp_qkt = UnaryMap(
        graph=step_graph,
        input=qkt,
        fn=map_fn.Exp(),
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # BinaryMapAccum_6 (Matmul, Exp * V): [1, B], Tile(Float32, (4, 64))
    mult_v = BinaryMapAccum(
        graph=step_graph,
        in1=exp_qkt,
        in2=load_v,
        fn=map_accum_fn.Matmul(),
        init_fn=init_fn.Zero(shape=(Q_PER_KV, HEAD_DIM), dtype=Float32()),
        rank=1,
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # Accum_7 (1D, Add): [1, B], Tile(Float32, (4, 16))
    tile_wise_rowsum = Accum(
        graph=step_graph,
        input=exp_qkt,
        output_stream_dtype=Tile(tile_dtype=Float32(), shape=(Q_PER_KV, TILE_N)),
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(Q_PER_KV, TILE_N), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # UnaryMap_8 (RowWiseSum): [1, B], Tile(Float32, (4, 1))
    intra_tile_rowsum = UnaryMap(
        graph=step_graph,
        input=tile_wise_rowsum,
        fn=map_fn.RowWiseSum(),
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # BinaryMap_9 (Div): [1, B], Tile(Float32, (4, 64))
    softmax = BinaryMap(
        graph=step_graph,
        in1=mult_v,
        in2=intra_tile_rowsum,
        fn=map_fn.Div(),
        write_back_mu=False,
        compute_bw=COMPUTE_BW,
    )

    # Reshape_10 (0D, chunk: 1): [1, B, 1], Tile(Float32, (4, 64))
    reshaped = Reshape(
        graph=step_graph,
        input=softmax,
        chunk_size=1,
        reshape_rank=0,
        write_back_mu=True,
    )

    # OffChipStore_11
    OffChipStore(
        graph=step_graph,
        input=reshaped,
        par_dispatch=PAR_DISPATCH,
        store_file_name="output",
    )

    return infer_broadcast(step_graph)
