from typing import List, Tuple, Union

import torch
from networkx import MultiDiGraph

from step_py.functions import map_fn
from step_py.ops import (
    BinaryMap,
    Broadcast,
    Flatten,
    Parallelize,
    ReshapePadStream,
    RetileStreamify,
    StaticReassemble,
    StepOps,
    get_stream,
)


def infer_broadcast_with_ownership(graph):
    """Insert shared broadcasts with the explicit ownership of their producer."""
    from rewrite.broadcast import infer_broadcast
    existing = set(graph)
    graph = infer_broadcast(graph)
    for node in graph:
        if node not in existing and isinstance(node, Broadcast):
            producer = node.input[0] if isinstance(node.input, tuple) else node.input
            owner = producer.chiplet_placement
            if owner is not None:
                node.on_chiplet(domain=owner.domain, shard=owner.shard)
    return graph


def _restore_flattened_shape(graph, input, shape, group_id):
    restored = input
    for chunk_size in reversed(shape[1:]):
        restored = ReshapePadStream(
            graph=graph,
            input=restored,
            chunk_size=chunk_size,
            reshape_rank=get_stream(restored).rank,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
            group_id=group_id,
        )
    if get_stream(restored).shape != shape:
        raise ValueError("cannot restore flattened cache-shard stream shape")
    return restored


def validate_cache_tp_degree(head_dim: int, degree: int, name: str) -> int:
    if not isinstance(degree, int) or isinstance(degree, bool) or not 1 <= degree <= 4:
        raise ValueError(f"{name} tensor-parallel degree must be an integer from 1 to 4")
    if head_dim % degree != 0:
        raise ValueError(f"{name} tensor-parallel degree must divide head_dim")

    shard_width = head_dim // degree
    if shard_width % 16 != 0:
        raise ValueError(f"{name} shard width must be a multiple of 16")
    return shard_width


def shard_stream_columns(
    graph: MultiDiGraph,
    input: Union[StepOps, Tuple[StepOps, int]],
    degree: int,
    group_id: int = 0,
) -> List[Union[StepOps, Tuple[StepOps, int]]]:
    stream = get_stream(input)
    tile = stream.stream_dtype
    shard_width = validate_cache_tp_degree(tile.shape[1], degree, "stream")
    if degree == 1:
        return [input]
    tiled = RetileStreamify(
        graph=graph,
        input=input,
        split_row=False,
        chunk=shard_width,
        group_id=group_id,
    )
    flattened = Flatten(
        graph=graph,
        input=tiled,
        min_rank=0,
        max_rank=get_stream(tiled).rank,
        group_id=group_id,
    )
    split = Parallelize(
        graph=graph,
        input=flattened,
        parallelize_rank=0,
        num_consumers=degree,
        group_id=group_id,
    )
    return [
        _restore_flattened_shape(graph, (split, idx), stream.shape, group_id)
        for idx in range(degree)
    ]


def shard_cache_tensor(tensor: torch.Tensor, degree: int) -> List[torch.Tensor]:
    validate_cache_tp_degree(tensor.shape[-1], degree, "cache")
    return [shard.contiguous() for shard in torch.chunk(tensor, degree, dim=-1)]


def balanced_add(
    graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    compute_bw: int,
    group_id: int,
    chiplet_domain=None,
    chiplet_shard=0,
) -> Union[StepOps, Tuple[StepOps, int]]:
    partials = inputs
    while len(partials) > 1:
        next_level = []
        for idx in range(0, len(partials), 2):
            if idx + 1 == len(partials):
                next_level.append(partials[idx])
                continue
            summed = BinaryMap(
                graph=graph,
                in1=partials[idx],
                in2=partials[idx + 1],
                fn=map_fn.Add(),
                write_back_mu=False,
                compute_bw=compute_bw,
                group_id=group_id,
            )
            if chiplet_domain is not None:
                summed.on_chiplet(domain=chiplet_domain, shard=chiplet_shard)
            next_level.append(summed)
        partials = next_level
    return partials[0]


def reassemble_column_outputs(
    graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    group_id: int,
) -> Union[StepOps, Tuple[StepOps, int]]:
    if len(inputs) == 1:
        return inputs[0]
    input_stream = get_stream(inputs[0])
    flattened = [
        Flatten(
            graph=graph,
            input=input,
            min_rank=0,
            max_rank=input_stream.rank,
            group_id=group_id,
        )
        for input in inputs
    ]
    merged = StaticReassemble(
        graph=graph,
        inputs=flattened,
        merge_rank=0,
        switch_cycles=[1] * len(flattened),
        group_id=group_id,
    )
    output_shape = input_stream.shape[:-1] + (
        input_stream.shape[-1] * len(inputs),
    )
    return _restore_flattened_shape(graph, merged, output_shape, group_id)
