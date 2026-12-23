"""Temporal and spatial FlashDecode with a shared STeP body."""
from __future__ import annotations

from typing import Optional, Sequence, Tuple, Union
from networkx import MultiDiGraph

from step_py.functions import map_fn
from step_py.ops import BinaryMap, UnaryMap, StreamRef

from step_py.kernels.online_softmax import merge_partials, reduce_blocks


def build_flashdecode_reduce_tail(
    graph: MultiDiGraph,
    scores: StreamRef,
    values: StreamRef,
    seq_len_tiles: Optional[StreamRef],
    *,
    return_partial: bool = False,
    group_id_attn: int = 2,
    group_id_norm: int = 3,
    compute_bw: int = 256,
    chunk_factor: Optional[int] = None,
) -> Union[StreamRef, Tuple[StreamRef, StreamRef, StreamRef]]:
    """Feed-forward per-block `(m_j, l_j, O_j)` followed by one `Reduce`."""
    m_out, l_out, o_out = reduce_blocks(
        graph, scores, values, seq_len_tiles, group_id=group_id_attn, compute_bw=compute_bw,
        chunk_factor=chunk_factor,
    )
    if return_partial:
        return (m_out, l_out, o_out)

    return BinaryMap(graph, o_out, l_out, map_fn.Div(), True, compute_bw, group_id=group_id_norm)


def build_spatial_flashdecode_reduce(
    graph: MultiDiGraph,
    shard_partials: Sequence[Tuple[StreamRef, StreamRef, StreamRef]],
    *,
    topology: str = "tree",
    group_id_merge: int = 3,
    group_id_norm: int = 6,
    compute_bw: int = 256,
) -> StreamRef:
    """Wire spatial merges explicitly. Only local KV streams need Reduce."""
    if not shard_partials or topology not in ("tree", "linear"):
        raise ValueError("Expected shard partials and a tree or linear topology")

    def merge(a, b):
        return merge_partials(
            a, b,
            lambda x, y, fn: BinaryMap(graph, x, y, fn, False, compute_bw,
                                       group_id=group_id_merge, st_from_input=0),
            lambda x, fn: UnaryMap(graph, x, fn, False, compute_bw, group_id=group_id_merge),
        )

    level = list(shard_partials)
    if topology == "linear":
        state = level.pop()
        for partial in reversed(level):
            state = merge(partial, state)
    else:
        while len(level) > 1:
            level = [merge(level[i], level[i + 1]) if i + 1 < len(level) else level[i]
                     for i in range(0, len(level), 2)]
        state = level[0]
    _, l_glob, o_glob = state
    return BinaryMap(graph, o_glob, l_glob, map_fn.Div(), True, compute_bw, group_id=group_id_norm)
