from dataclasses import dataclass
from abc import ABC
from typing import Union, Tuple

from networkx import MultiDiGraph
import torch

from step_py.datatype import Stream, Float32
from step_py.functions import map_accum_fn, map_fn, init_fn
from step_py.ops import LinearOffChipLoad as OffChipLoad
from step_py.ops import Reshape, Bufferize, Streamify, BinaryMapAccum
from step_py.utility_ops import *


@dataclass
class LinearTileConfig:
    m: int
    k: int
    n: int


def Linear(
    step_graph: MultiDiGraph,
    input: Union[torch.Tensor, StepOps, Tuple[StepOps, int]],
    weight: torch.Tensor,
    tile_config: LinearTileConfig,
    comp_bw: int,
    write_back_mu: bool,
    par_dispatch: int = 4,
    weight_transposed: bool = True,
    load_parallel_factor: int = 1,
    matmul_parallel_factor: int = 1,
    group_id: int = 0,
) -> StepOps:
    """
    Tiled linear (matmul + accumulate).

    weight_transposed=True  → weight shape [N, K] (hwsim-compatible, default)
    weight_transposed=False → weight shape [K, N]
    """
    # ================= (Load) & Format the input stream =================
    formatted_input = None
    outer_dims = ()

    weight_tensor_shape = tuple(weight.shape)
    assert len(weight_tensor_shape) == 2
    if weight_transposed:
        N = weight_tensor_shape[0]
        K = weight_tensor_shape[1]
    else:
        K = weight_tensor_shape[0]
        N = weight_tensor_shape[1]

    if isinstance(input, torch.Tensor):
        # Loading from off-chip
        input_tensor_shape = tuple(input.shape)
        assert len(input_tensor_shape) >= 2
        formatted_input = LinearOffChipLoad(
            underlying=input,
            stride=(K // tile_config.k, 0, 1),
            out_shape_tiled=input_tensor_shape[:-2]
            + (
                input_tensor_shape[-2] // tile_config.m,
                N // tile_config.n,
                input_tensor_shape[-1] // tile_config.k,
            ),
            tile_row=tile_config.m,
            tile_col=tile_config.k,
            par_dispatch=par_dispatch,
            parallel_factor=load_parallel_factor,
            group_id=group_id
        )
        outer_dims = input_tensor_shape[:-2] + (
            input_tensor_shape[-2] // tile_config.m,
        )

    elif isinstance(input, (StepOps, Tuple)):
        outer_dims = get_stream(input).shape[1:-1]
        if N == tile_config.n:  # TileM / TileMK (Not tiling N)
            formatted_input = Reshape(
                graph=step_graph,
                input=input,
                chunk_size=1,
                reshape_rank=1,
                write_back_mu=False,
                group_id=group_id
            )
        else:  # TileMN / TileMNK (N is tiled)
            buff_rank = 1
            buff = Bufferize(step_graph, input, buff_rank, group_id=group_id)
            formatted_input = Streamify(
                step_graph, buff, [N // tile_config.n], buff_rank, group_id=group_id
            )

    # ================= Load weight =================

    if weight_transposed:
        formatted_weight = LinearOffChipLoad(
            underlying=weight,
            stride=(0,) * len(outer_dims) + (1, N // tile_config.n),
            out_shape_tiled=outer_dims  # type:ignore
            + (
                N // tile_config.n,
                K // tile_config.k,
            ),
            tile_row=tile_config.n,
            tile_col=tile_config.k,
            par_dispatch=par_dispatch,
            parallel_factor=load_parallel_factor,
        )
    else:
        formatted_weight = LinearOffChipLoad(
            underlying=weight,
            stride=(0,) * len(outer_dims) + (1, N // tile_config.n),
            out_shape_tiled=outer_dims  # type:ignore
            + (
                N // tile_config.n,
                K // tile_config.k,
            ),
            tile_row=tile_config.k,
            tile_col=tile_config.n,
            par_dispatch=par_dispatch,
            parallel_factor=load_parallel_factor,
        )
    # tensor: [K, N]
    # stream: [M // tile_m, N // tile_n, K // tile_k]
    # tile: [tile_n, tile_k]
    formatted_weight = OffChipLoad(
        underlying=weight,
        stride=(0,) * len(outer_dims) + (1, N // tile_config.n),
        out_shape_tiled=outer_dims  # type:ignore
        + (
            N // tile_config.n,
            K // tile_config.k,
        ),
        tile_row=tile_config.k,
        tile_col=tile_config.n,
        transposed=True,
        par_dispatch=par_dispatch,
        group_id=group_id
    )
    print(f"Weight shape: {formatted_weight.stream.shape}")

    # ================= Computation =================
    result = BinaryMapAccum(
        graph=step_graph,
        in1=formatted_input,
        in2=formatted_weight,
        fn=map_accum_fn.Matmul(weight_transposed=weight_transposed),
        init_fn=init_fn.Zero(
            shape=(tile_config.m, tile_config.n),
            dtype=Float32(),
        ),
        rank=1,
        write_back_mu=write_back_mu,
        compute_bw=comp_bw,
        group_id=group_id
    )

    return result
