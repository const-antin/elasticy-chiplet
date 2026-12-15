"""STeP artifact Gated MLP benchmark (Slide 62 & 64, SimpleExample D=256, F=512).

Shapes:
  - input:  [M, 256]    Float32 (base M=64; override via STEP_ARTIFACT_M env var)
  - w_gate: [256, 512]  Float32
  - w_up:   [256, 512]  Float32
  - w_down: [512, 256]  Float32
  - output: [M, 256]    Float32

Tiling: m=16, k=256, n=32, n_down=256.
Graph matches Slide 62 exactly (NO Silu activation; two separate OffChipLoads
for input X feeding gate and up projections; non-transposed weight tiles).
"""

from __future__ import annotations

import os
import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import init_fn, map_accum_fn, map_fn
from step_py.ops import (
    BinaryMap,
    BinaryMapAccum,
    LinearOffChipLoad,
    OffChipStore,
)

OUTPUT_STEM = "step_artifact_gated_mlp"
DEFAULT_SEED = 42

D = 256
F = 512
TILE_M = 16
TILE_K = 256
TILE_N = 32
TILE_N_DOWN = 256
PAR_DISPATCH = 4
COMP_BW = 4096


def build_graph(seed: int = DEFAULT_SEED, M: int | None = None) -> MultiDiGraph:
    """Build the Slide 62 Gated MLP STeP graph for batch/sequence length M."""
    if M is None:
        M = int(os.environ.get("STEP_ARTIFACT_M", "64"))
    if M <= 0 or M % TILE_M != 0:
        raise ValueError(f"M must be a positive multiple of {TILE_M}, got {M}")

    torch.manual_seed(seed)
    np.random.seed(seed)

    m_tiles = M // TILE_M
    n_down_tiles = D // TILE_N_DOWN  # 1
    f_tiles = F // TILE_N            # 16
    k_tiles = D // TILE_K            # 1

    x_tensor = torch.randn(M, D, dtype=torch.float32)
    w_gate = torch.randn(D, F, dtype=torch.float32)
    w_up = torch.randn(D, F, dtype=torch.float32)
    w_down = torch.randn(F, D, dtype=torch.float32)

    step_graph: MultiDiGraph = MultiDiGraph()

    # Gate projection: X [M, 256] @ w_gate [256, 512] -> [1, M/16, 1, 16] of (16, 32)
    x_gate = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(k_tiles, 0, 0, 1),
        out_shape_tiled=(m_tiles, n_down_tiles, f_tiles, k_tiles),
        tile_row=TILE_M,
        tile_col=TILE_K,
        par_dispatch=PAR_DISPATCH,
    )
    w_gate_load = LinearOffChipLoad(
        underlying=w_gate,
        stride=(0, 0, 1, f_tiles),
        out_shape_tiled=(m_tiles, n_down_tiles, f_tiles, k_tiles),
        tile_row=TILE_K,
        tile_col=TILE_N,
        par_dispatch=PAR_DISPATCH,
    )
    gate = BinaryMapAccum(
        graph=step_graph,
        in1=x_gate,
        in2=w_gate_load,
        fn=map_accum_fn.Matmul(weight_transposed=False),
        init_fn=init_fn.Zero(shape=(TILE_M, TILE_N), dtype=Float32()),
        rank=1,
        write_back_mu=False,
        compute_bw=COMP_BW,
    )

    # Up projection: separate X load (OffChipLoad_3) @ w_up [256, 512] -> [1, M/16, 1, 16] of (16, 32)
    x_up = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(k_tiles, 0, 0, 1),
        out_shape_tiled=(m_tiles, n_down_tiles, f_tiles, k_tiles),
        tile_row=TILE_M,
        tile_col=TILE_K,
        par_dispatch=PAR_DISPATCH,
    )
    w_up_load = LinearOffChipLoad(
        underlying=w_up,
        stride=(0, 0, 1, f_tiles),
        out_shape_tiled=(m_tiles, n_down_tiles, f_tiles, k_tiles),
        tile_row=TILE_K,
        tile_col=TILE_N,
        par_dispatch=PAR_DISPATCH,
    )
    up = BinaryMapAccum(
        graph=step_graph,
        in1=x_up,
        in2=w_up_load,
        fn=map_accum_fn.Matmul(weight_transposed=False),
        init_fn=init_fn.Zero(shape=(TILE_M, TILE_N), dtype=Float32()),
        rank=1,
        write_back_mu=False,
        compute_bw=COMP_BW,
    )

    # Elementwise multiply (NO Silu, matching Slide 48 & Slide 62)
    proj = BinaryMap(
        graph=step_graph,
        in1=gate,
        in2=up,
        fn=map_fn.Mul(),
        write_back_mu=False,
        compute_bw=COMP_BW,
    )

    # Down projection: proj [1, M/16, 1, 16] @ w_down [512, 256] -> [1, M/16, 1] of (16, 256)
    w_down_load = LinearOffChipLoad(
        underlying=w_down,
        stride=(0, 1, n_down_tiles),
        out_shape_tiled=(m_tiles, n_down_tiles, f_tiles),
        tile_row=TILE_N,
        tile_col=TILE_N_DOWN,
        par_dispatch=PAR_DISPATCH,
    )
    down = BinaryMapAccum(
        graph=step_graph,
        in1=proj,
        in2=w_down_load,
        fn=map_accum_fn.Matmul(weight_transposed=False),
        init_fn=init_fn.Zero(shape=(TILE_M, TILE_N_DOWN), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=COMP_BW,
    )

    OffChipStore(
        graph=step_graph,
        input=down,
        par_dispatch=PAR_DISPATCH,
        store_file_name="output",
    )

    return infer_broadcast(step_graph)
