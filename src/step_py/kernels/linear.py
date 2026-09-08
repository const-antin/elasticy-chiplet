from dataclasses import dataclass
from abc import ABC
from math import prod
from typing import List, Union, Tuple

from networkx import MultiDiGraph
import torch

from step_py.datatype import Stream, Float32
from step_py.functions import map_accum_fn, map_fn, init_fn
from step_py.ops import LinearOffChipLoad
from step_py.ops import (
    Reshape,
    Bufferize,
    Streamify,
    BinaryMap,
    BinaryMapAccum,
    Broadcast,
    Flatten,
    Parallelize,
    StaticReassemble,
)
from step_py.utility_ops import *


@dataclass
class LinearTileConfig:
    m: int
    k: int
    n: int


LinearInput = Union[torch.Tensor, StepOps, Tuple[StepOps, int]]


def Linear_Spatial(
    step_graph: MultiDiGraph,
    input: torch.Tensor,
    weight: torch.Tensor,
    tile_config: LinearTileConfig,
    comp_bw: int,
    write_back_mu: bool,
    grid_rows: int = 2,
    grid_cols: int = 2,
    par_dispatch: int = 1,
    weight_transposed: bool = True,
    group_id: int = 0,
    share_weight_readers: bool = False,
) -> StepOps:
    """Explicit K-by-N spatial grid for ``input @ weight.T`` (default layout).

    Rows partition K; columns partition N. Every cell owns a contiguous weight
    shard and its own LinearOffChipLoad/address reader. Activations travel right
    through two-output broadcasts; partial products accumulate down each column.
    Only the bottom outputs are reassembled. All hardware parallel factors are 1.

    Grid dimensions are arbitrary positive integers, subject to exact shard and
    tile divisibility. Batch dimensions are retained. This entry point accepts
    tensor inputs, like the existing TP kernels. It defines graph connectivity,
    not physical placement constraints or persistent on-chip weight residency:
    each cell's reader reuses weight addresses for successive activation rows.

    With share_weight_readers=True, keep the same compute grid but use one
    reader per column. Its K-shard tiles are interleaved and explicitly routed
    to grid rows by Parallelize. No per-cell address reader is then required.
    """
    for name, value in [('grid_rows', grid_rows), ('grid_cols', grid_cols),
                        ('tile m', tile_config.m), ('tile k', tile_config.k),
                        ('tile n', tile_config.n), ('comp_bw', comp_bw)]:
        if isinstance(value, bool) or not isinstance(value, int) or value < 1:
            raise ValueError(f'{name} must be a positive integer')
    if not isinstance(input, torch.Tensor) or not isinstance(weight, torch.Tensor):
        raise TypeError('Linear_Spatial requires tensor input and weight')
    if input.ndim < 2 or weight.ndim != 2:
        raise ValueError('input must have rank >= 2 and weight must have rank 2')
    n, k = weight.shape if weight_transposed else reversed(weight.shape)
    if any(d < 1 for d in input.shape) or min(n, k) < 1:
        raise ValueError('tensor dimensions must be nonempty')
    if input.shape[-1] != k:
        raise ValueError('input and weight K dimensions must match')
    if k % (grid_rows * tile_config.k) or n % (grid_cols * tile_config.n):
        raise ValueError('K and N must divide evenly into tile-aligned grid shards')
    if input.shape[-2] % tile_config.m:
        raise ValueError('M must be divisible by tile m')

    shard_k, shard_n = k // grid_rows, n // grid_cols
    kt, nt = shard_k // tile_config.k, shard_n // tile_config.n
    outer = tuple(input.shape[:-2]) + (input.shape[-2] // tile_config.m,)
    strides = []
    stride = k // tile_config.k
    for extent in reversed(outer):
        strides.append(stride)
        stride *= extent
    strides.reverse()

    def restore(stream, shape):
        # Rank-zero routing survives hardware downtiling. Rebuild every static
        # outer axis afterwards, including the leading singleton store axis.
        # Split innermost axes from outside in: hwsim's downtiler supports
        # rank-zero reshapes, not repeatedly splitting the outermost axis.
        for axis in range(len(shape) - 1):
            stream = Reshape(
                step_graph, stream, chunk_size=prod(shape[axis + 1:]),
                reshape_rank=0, write_back_mu=False, group_id=group_id)
        return stream

    activation_shape = (1,) + outer + (nt, kt)
    if grid_rows == 1:
        source = LinearOffChipLoad(
            input, stride=tuple(strides) + (0, 1), out_shape_tiled=outer + (nt, kt),
            tile_row=tile_config.m, tile_col=tile_config.k,
            par_dispatch=par_dispatch, parallel_factor=1, group_id=group_id)
        row_inputs = [source]
    else:
        # Interleave grid rows at tile granularity, not whole GEMM granularity:
        # [batch..., Mtiles, local_Ntiles, local_Ktiles, grid_row].
        source = LinearOffChipLoad(
            input, stride=tuple(strides) + (0, 1, kt),
            out_shape_tiled=outer + (nt, kt, grid_rows),
            tile_row=tile_config.m, tile_col=tile_config.k,
            par_dispatch=par_dispatch, parallel_factor=1, group_id=group_id)
        flat = Flatten(step_graph, source, 0, get_stream(source).rank, group_id=group_id)
        split = Parallelize(step_graph, flat, parallelize_rank=0,
                            num_consumers=grid_rows, group_id=group_id)
        row_inputs = [restore((split, r), activation_shape) for r in range(grid_rows)]

    column_weights = []
    if share_weight_readers and grid_rows > 1:
        for c in range(grid_cols):
            shard = (weight[c*shard_n:(c+1)*shard_n, :] if weight_transposed
                     else weight[:, c*shard_n:(c+1)*shard_n])
            source_w = LinearOffChipLoad(
                shard.contiguous(),
                stride=(0,) * len(outer) + ((k // tile_config.k, 1, kt)
                                          if weight_transposed else (1, nt, kt * nt)),
                out_shape_tiled=outer + (nt, kt, grid_rows),
                tile_row=tile_config.n if weight_transposed else tile_config.k,
                tile_col=tile_config.k if weight_transposed else tile_config.n,
                par_dispatch=par_dispatch, parallel_factor=1, group_id=group_id)
            flat_w = Flatten(step_graph, source_w, 0, get_stream(source_w).rank, group_id=group_id)
            split_w = Parallelize(step_graph, flat_w, parallelize_rank=0,
                                  num_consumers=grid_rows, group_id=group_id)
            column_weights.append([restore((split_w, r), activation_shape) for r in range(grid_rows)])

    bottoms = [None] * grid_cols
    for r in range(grid_rows):
        horizontal = row_inputs[r]
        for c in range(grid_cols):
            if c < grid_cols - 1:
                taps = Broadcast(step_graph, horizontal, num_consumers=2, group_id=group_id)
                activation, horizontal = (taps, 0), (taps, 1)
            else:
                activation = horizontal
            if weight_transposed:
                shard = weight[c*shard_n:(c+1)*shard_n, r*shard_k:(r+1)*shard_k]
            else:
                shard = weight[r*shard_k:(r+1)*shard_k, c*shard_n:(c+1)*shard_n]
            reader = column_weights[c][r] if column_weights else LinearOffChipLoad(
                shard.contiguous(), stride=(0,) * len(outer) + ((kt, 1) if weight_transposed else (1, nt)),
                out_shape_tiled=outer + (nt, kt),
                tile_row=tile_config.n if weight_transposed else tile_config.k,
                tile_col=tile_config.k if weight_transposed else tile_config.n,
                par_dispatch=par_dispatch, parallel_factor=1, group_id=group_id)
            partial = BinaryMapAccum(
                step_graph, activation, reader,
                fn=map_accum_fn.Matmul(weight_transposed=weight_transposed),
                init_fn=init_fn.Zero(shape=(tile_config.m, tile_config.n), dtype=Float32()),
                rank=1, write_back_mu=write_back_mu,
                compute_bw=comp_bw, parallel_factor=1, group_id=group_id)
            bottoms[c] = partial if r == 0 else BinaryMap(
                step_graph, bottoms[c], partial, fn=map_fn.Add(),
                write_back_mu=write_back_mu, compute_bw=comp_bw, group_id=group_id)

    if grid_cols == 1:
        return bottoms[0]
    flat_outputs = [Flatten(step_graph, stream, 1, get_stream(stream).rank, group_id=group_id)
                    for stream in bottoms]
    # Preserve the local N axis: rank-one reassembly drains each column's
    # complete N block. switch_cycles specifies latency, not a tile count.
    merged = StaticReassemble(step_graph, flat_outputs, merge_rank=1,
                              switch_cycles=[1] * grid_cols,
                              write_back_mu=write_back_mu, group_id=group_id)
    merged = Flatten(step_graph, merged, 0, get_stream(merged).rank, group_id=group_id)
    return restore(merged, (1,) + outer + (n // tile_config.n,))


def Linear(
    step_graph: MultiDiGraph,
    input: Union[LinearInput, List[LinearInput]],
    weight: torch.Tensor,
    tile_config: LinearTileConfig,
    comp_bw: int,
    write_back_mu: bool,
    par_dispatch: int = 4,
    weight_transposed: bool = True,
    load_parallel_factor: int = 1,
    matmul_parallel_factor: int = 1,
    group_id: int = 0,
    mock_bf16: bool = False,
) -> Union[StepOps, List[StepOps]]:
    """
    Tiled linear (matmul + accumulate).

    weight_transposed=True  → weight shape [N, K] (hwsim-compatible, default)
    weight_transposed=False → weight shape [K, N]

    A list of inputs produces a list of outputs in the same order. All inputs
    share one weight load and must have identical tiled outer dimensions.
    """
    # ================= (Load) & Format the input stream =================
    inputs = input if isinstance(input, list) else [input]
    if not inputs:
        raise ValueError("input list must not be empty")

    formatted_inputs = []
    input_outer_dims = []

    weight_tensor_shape = tuple(weight.shape)
    assert len(weight_tensor_shape) == 2
    if weight_transposed:
        N = weight_tensor_shape[0]
        K = weight_tensor_shape[1]
    else:
        K = weight_tensor_shape[0]
        N = weight_tensor_shape[1]

    for input_item in inputs:
        if isinstance(input_item, torch.Tensor):
            # Loading from off-chip
            input_tensor_shape = tuple(input_item.shape)
            assert len(input_tensor_shape) >= 2
            formatted_input = LinearOffChipLoad(
                underlying=input_item,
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
                mock_bf16=mock_bf16,
                parallel_factor=load_parallel_factor,
                group_id=group_id,
            )
            outer_dims = input_tensor_shape[:-2] + (
                input_tensor_shape[-2] // tile_config.m,
            )

        elif isinstance(input_item, (StepOps, Tuple)):
            outer_dims = get_stream(input_item).shape[1:-1]
            if N == tile_config.n:  # TileM / TileMK (Not tiling N)
                formatted_input = Reshape(
                    graph=step_graph,
                    input=input_item,
                    chunk_size=1,
                    reshape_rank=1,
                    write_back_mu=False,
                    group_id=group_id,
                )
            else:  # TileMN / TileMNK (N is tiled)
                buff_rank = 1
                buff = Bufferize(step_graph, input_item, buff_rank, group_id=group_id)
                formatted_input = Streamify(
                    step_graph,
                    buff,
                    [N // tile_config.n],
                    buff_rank,
                    group_id=group_id,
                )
        else:
            raise TypeError(f"Unsupported Linear input type: {type(input_item)}")

        formatted_inputs.append(formatted_input)
        input_outer_dims.append(outer_dims)

    outer_dims = input_outer_dims[0]
    if any(dims != outer_dims for dims in input_outer_dims[1:]):
        raise ValueError("all Linear inputs must have identical tiled outer dimensions")
    first_stream = get_stream(formatted_inputs[0])
    if any(
        get_stream(formatted_input).shape != first_stream.shape
        or get_stream(formatted_input).stream_dtype != first_stream.stream_dtype
        for formatted_input in formatted_inputs[1:]
    ):
        raise ValueError("all Linear inputs must have identical tiled stream shapes")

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
            mock_bf16=mock_bf16,
            parallel_factor=load_parallel_factor,
            group_id=group_id,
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
            mock_bf16=mock_bf16,
            parallel_factor=load_parallel_factor,
            group_id=group_id,
        )
    print(f"Weight shape: {formatted_weight.stream.shape}")

    # ================= Computation =================
    results = [
        BinaryMapAccum(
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
            group_id=group_id,
        )
        for formatted_input in formatted_inputs
    ]

    return results if isinstance(input, list) else results[0]


def Linear_TP_Row(
    step_graph: MultiDiGraph,
    input: Union[torch.Tensor, StepOps, Tuple[StepOps, int]],
    weight: torch.Tensor,
    tile_config: LinearTileConfig,
    comp_bw: int,
    write_back_mu: bool,
    tp_degree: int,
    par_dispatch: int = 1,
    weight_transposed: bool = True,
    load_parallel_factor: int = 1,
    matmul_parallel_factor: int = 1,
    group_id: int = 0,
) -> StepOps:
    """
    Row-parallel tiled linear.

    The K dimension is split evenly across ``tp_degree`` branches. Each
    branch computes a partial [M, N] result and the partials are summed with
    a balanced tree of element-wise add nodes.

    weight_transposed=True  → weight shape [N, K] (hwsim-compatible, default)
    weight_transposed=False → weight shape [K, N]
    """
    if (
        not isinstance(tp_degree, int)
        or isinstance(tp_degree, bool)
        or tp_degree <= 0
    ):
        raise ValueError("tp_degree must be a positive integer")

    if tp_degree == 1:
        return Linear(
            step_graph=step_graph,
            input=input,
            weight=weight,
            tile_config=tile_config,
            comp_bw=comp_bw,
            write_back_mu=write_back_mu,
            par_dispatch=par_dispatch,
            weight_transposed=weight_transposed,
            load_parallel_factor=load_parallel_factor,
            matmul_parallel_factor=matmul_parallel_factor,
            group_id=group_id,
        )

    if not isinstance(input, torch.Tensor):
        raise NotImplementedError(
            "Linear_TP_Row currently requires a torch.Tensor input when tp_degree > 1"
        )

    if weight.ndim != 2:
        raise ValueError("weight must be a rank-2 tensor")
    if input.ndim < 2:
        raise ValueError("input must have at least two dimensions")

    if weight_transposed:
        n, k = weight.shape
        weight_shard_dim = 1
    else:
        k, n = weight.shape
        weight_shard_dim = 0

    if input.shape[-1] != k:
        raise ValueError(
            f"input K dimension ({input.shape[-1]}) must match weight K dimension ({k})"
        )
    if k % tp_degree != 0:
        raise ValueError(f"K ({k}) must be divisible by tp_degree ({tp_degree})")

    shard_k = k // tp_degree
    if shard_k % tile_config.k != 0:
        raise ValueError(
            f"K shard size ({shard_k}) must be divisible by tile k ({tile_config.k})"
        )
    if input.shape[-2] % tile_config.m != 0:
        raise ValueError("input M dimension must be divisible by tile m")
    if n % tile_config.n != 0:
        raise ValueError("weight N dimension must be divisible by tile n")

    weight_shards = torch.chunk(weight, tp_degree, dim=weight_shard_dim)
    partial_results = []
    input_shape = tuple(input.shape)
    outer_dims = input_shape[:-2] + (input_shape[-2] // tile_config.m,)
    full_k_tiles = k // tile_config.k
    shard_k_tiles = shard_k // tile_config.k
    n_tiles = n // tile_config.n
    input_outer_strides = []
    running_stride = full_k_tiles
    for dim in reversed(outer_dims):
        input_outer_strides.append(running_stride)
        running_stride *= dim
    input_outer_strides.reverse()

    formatted_input = LinearOffChipLoad(
        underlying=input,
        stride=(shard_k_tiles,) + tuple(input_outer_strides) + (0, 1),
        out_shape_tiled=(tp_degree,)
        + outer_dims
        + (n_tiles, shard_k_tiles),
        tile_row=tile_config.m,
        tile_col=tile_config.k,
        par_dispatch=par_dispatch,
        parallel_factor=load_parallel_factor,
        group_id=group_id,
    )
    input_rank = get_stream(formatted_input).rank
    flattened_input = Flatten(
        graph=step_graph,
        input=formatted_input,
        min_rank=input_rank - 1,
        max_rank=input_rank,
        group_id=group_id,
    )
    parallelized_input = Parallelize(
        graph=step_graph,
        input=flattened_input,
        parallelize_rank=get_stream(flattened_input).rank,
        num_consumers=tp_degree,
        group_id=group_id,
    )

    for shard_idx, weight_shard in enumerate(weight_shards):
        weight_shard = weight_shard.contiguous()

        formatted_weight = LinearOffChipLoad(
            underlying=weight_shard,
            stride=(0,) * len(outer_dims)
            + ((shard_k_tiles, 1) if weight_transposed else (1, n_tiles)),
            out_shape_tiled=outer_dims + (n_tiles, shard_k_tiles),
            tile_row=tile_config.n if weight_transposed else tile_config.k,
            tile_col=tile_config.k if weight_transposed else tile_config.n,
            par_dispatch=par_dispatch,
            parallel_factor=load_parallel_factor,
            group_id=group_id,
        )

        partial_result = BinaryMapAccum(
            graph=step_graph,
            in1=(parallelized_input, shard_idx),
            in2=formatted_weight,
            fn=map_accum_fn.Matmul(weight_transposed=weight_transposed),
            init_fn=init_fn.Zero(
                shape=(tile_config.m, tile_config.n),
                dtype=Float32(),
            ),
            rank=1,
            write_back_mu=write_back_mu if tp_degree == 1 else True,
            compute_bw=comp_bw,
            group_id=group_id,
            parallel_factor=matmul_parallel_factor,
        )
        if tp_degree > 1:
            buffer_rank = get_stream(partial_result).rank
            buffered_result = Bufferize(
                step_graph,
                partial_result,
                rank=buffer_rank,
                group_id=group_id,
            )
            partial_result = Streamify(
                step_graph,
                buffered_result,
                repeat_factor=[],
                rank=buffer_rank,
                group_id=group_id,
            )
        partial_results.append(partial_result)

    while len(partial_results) > 1:
        next_level = []
        for idx in range(0, len(partial_results), 2):
            if idx + 1 == len(partial_results):
                next_level.append(partial_results[idx])
                continue
            next_level.append(
                BinaryMap(
                    graph=step_graph,
                    in1=partial_results[idx],
                    in2=partial_results[idx + 1],
                    fn=map_fn.Add(),
                    write_back_mu=(
                        write_back_mu if len(partial_results) == 2 else False
                    ),
                    compute_bw=comp_bw,
                    group_id=group_id,
                )
            )
        partial_results = next_level

    return partial_results[0]

def Linear_TP_Column(
    step_graph: MultiDiGraph,
    input: Union[torch.Tensor, StepOps, Tuple[StepOps, int]],
    weight: torch.Tensor,
    tile_config: LinearTileConfig,
    comp_bw: int,
    write_back_mu: bool,
    tp_degree: int,
    par_dispatch: int = 1,
    weight_transposed: bool = True,
    load_parallel_factor: int = 1,
    matmul_parallel_factor: int = 1,
    group_id: int = 0,
) -> StepOps:
    """
    Column-parallel tiled linear.

    The N dimension is split evenly across ``tp_degree`` branches. The full
    input is loaded once and broadcast to every branch. The N-sharded branch
    outputs are reassembled in column order into one full-width output stream.
    """
    if (
        not isinstance(tp_degree, int)
        or isinstance(tp_degree, bool)
        or tp_degree <= 0
    ):
        raise ValueError("tp_degree must be a positive integer")

    if tp_degree == 1:
        return Linear(
            step_graph=step_graph,
            input=input,
            weight=weight,
            tile_config=tile_config,
            comp_bw=comp_bw,
            write_back_mu=write_back_mu,
            par_dispatch=par_dispatch,
            weight_transposed=weight_transposed,
            load_parallel_factor=load_parallel_factor,
            matmul_parallel_factor=matmul_parallel_factor,
            group_id=group_id,
        )

    if not isinstance(input, torch.Tensor):
        raise NotImplementedError(
            "Linear_TP_Column currently requires a torch.Tensor input"
        )
    if weight.ndim != 2:
        raise ValueError("weight must be a rank-2 tensor")
    if input.ndim < 2:
        raise ValueError("input must have at least two dimensions")

    if weight_transposed:
        n, k = weight.shape
        weight_shard_dim = 0
    else:
        k, n = weight.shape
        weight_shard_dim = 1

    if input.shape[-1] != k:
        raise ValueError(
            f"input K dimension ({input.shape[-1]}) must match weight K dimension ({k})"
        )
    if n % tp_degree != 0:
        raise ValueError(f"N ({n}) must be divisible by tp_degree ({tp_degree})")

    shard_n = n // tp_degree
    if shard_n % tile_config.n != 0:
        raise ValueError(
            f"N shard size ({shard_n}) must be divisible by tile n ({tile_config.n})"
        )
    if k % tile_config.k != 0:
        raise ValueError("weight K dimension must be divisible by tile k")
    if input.shape[-2] % tile_config.m != 0:
        raise ValueError("input M dimension must be divisible by tile m")

    input_shape = tuple(input.shape)
    outer_dims = input_shape[:-2] + (input_shape[-2] // tile_config.m,)
    k_tiles = k // tile_config.k
    shard_n_tiles = shard_n // tile_config.n
    input_outer_strides = []
    running_stride = k_tiles
    for dim in reversed(outer_dims):
        input_outer_strides.append(running_stride)
        running_stride *= dim
    input_outer_strides.reverse()

    formatted_input = LinearOffChipLoad(
        underlying=input,
        stride=tuple(input_outer_strides) + (0, 1),
        out_shape_tiled=outer_dims + (shard_n_tiles, k_tiles),
        tile_row=tile_config.m,
        tile_col=tile_config.k,
        par_dispatch=par_dispatch,
        parallel_factor=load_parallel_factor,
        group_id=group_id,
    )
    broadcast_input = Broadcast(
        graph=step_graph,
        input=formatted_input,
        num_consumers=tp_degree,
        group_id=group_id,
    )

    results = []
    weight_shards = torch.chunk(weight, tp_degree, dim=weight_shard_dim)
    for shard_idx, weight_shard in enumerate(weight_shards):
        weight_shard = weight_shard.contiguous()
        formatted_weight = LinearOffChipLoad(
            underlying=weight_shard,
            stride=(0,) * len(outer_dims)
            + ((k_tiles, 1) if weight_transposed else (1, shard_n_tiles)),
            out_shape_tiled=outer_dims + (shard_n_tiles, k_tiles),
            tile_row=tile_config.n if weight_transposed else tile_config.k,
            tile_col=tile_config.k if weight_transposed else tile_config.n,
            par_dispatch=par_dispatch,
            parallel_factor=load_parallel_factor,
            group_id=group_id,
        )
        results.append(
            BinaryMapAccum(
                graph=step_graph,
                in1=(broadcast_input, shard_idx),
                in2=formatted_weight,
                fn=map_accum_fn.Matmul(weight_transposed=weight_transposed),
                init_fn=init_fn.Zero(
                    shape=(tile_config.m, tile_config.n),
                    dtype=Float32(),
                ),
                rank=1,
                write_back_mu=write_back_mu,
                compute_bw=comp_bw,
                group_id=group_id,
                parallel_factor=matmul_parallel_factor,
            )
        )

    if tp_degree == 1:
        return results[0]

    shard_rank = get_stream(results[0]).rank
    flattened_shards = [
        Flatten(
            graph=step_graph,
            input=result,
            min_rank=1,
            max_rank=shard_rank,
            group_id=group_id,
        )
        for result in results
    ]
    reassembled = StaticReassemble(
        graph=step_graph,
        inputs=flattened_shards,
        merge_rank=1,
        switch_cycles=[1] * tp_degree,
        write_back_mu=False,
        group_id=group_id,
    )
    flattened_output = Flatten(
        graph=step_graph,
        input=reassembled,
        min_rank=0,
        max_rank=1,
        group_id=group_id,
    )

    # Reassembly temporarily flattens every outer dimension into the row axis.
    # Returning that shape directly would turn [..., M, K] into [... * M, N],
    # destroying batch and other higher-order dimensions. First restore the
    # full N dimension, then split the flattened row axis back into outer_dims.
    full_n_tiles = n // tile_config.n
    output = Reshape(
        graph=step_graph,
        input=flattened_output,
        chunk_size=full_n_tiles,
        reshape_rank=0,
        write_back_mu=write_back_mu if len(outer_dims) == 1 else False,
        add_outer_dim=True,
        group_id=group_id,
    )
    for reshape_rank, outer_dim in enumerate(reversed(outer_dims[1:]), start=1):
        output = Reshape(
            graph=step_graph,
            input=output,
            chunk_size=outer_dim,
            reshape_rank=reshape_rank,
            write_back_mu=(
                write_back_mu if reshape_rank == len(outer_dims) - 1 else False
            ),
            group_id=group_id,
        )

    return output
