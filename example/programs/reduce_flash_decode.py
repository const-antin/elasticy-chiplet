"""Temporal and spatial FlashDecode with a shared STeP body."""
from __future__ import annotations

from typing import Optional, Sequence, Tuple, Union
from networkx import MultiDiGraph

from step_py.functions import map_fn
from step_py.ops import BinaryMap, Reduce, Scan, StreamRef, TakeLast, UnaryMap

from step_py.kernels.online_softmax import (
    SOFTMAX_INIT, merge_partials, reduce_block_partials, reduce_blocks, softmax_merge,
)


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
    tuple_baseline: bool = False,
) -> Union[StreamRef, Tuple[StreamRef, StreamRef, StreamRef]]:
    """Fold scores and V directly, or benchmark precomputed block summaries."""
    reduce = reduce_block_partials if tuple_baseline else reduce_blocks
    m_out, l_out, o_out = reduce(
        graph, scores, values, seq_len_tiles, group_id=group_id_attn, compute_bw=compute_bw,
        chunk_factor=chunk_factor,
    )
    if return_partial:
        return (m_out, l_out, o_out)

    return BinaryMap(graph, o_out, l_out, map_fn.Div(), True, compute_bw, group_id=group_id_norm)


def build_flashdecode_scan_tail(
    graph: MultiDiGraph,
    scores: StreamRef,
    values: StreamRef,
    seq_len_tiles: StreamRef,
    *,
    chunk_factor: int = 1,
    group_id_attn: int = 2,
    group_id_norm: int = 3,
    compute_bw: int = 256,
) -> StreamRef:
    """Deal KV blocks before the maximum Scan, then merge the C summaries.

    All three Scans keep the original input order. Each position j belongs
    to context j % C, so its scale compares maxima from the same context.
    """
    gid = group_id_attn

    def binary(g, a, b, fn, source=None):
        return BinaryMap(g, a, b, fn, False, compute_bw, group_id=gid, st_from_input=source)

    def unary(x, fn):
        return UnaryMap(graph, x, fn, False, compute_bw, group_id=gid)

    def scan(inputs, body, seed):
        return Scan.from_body(graph, inputs, body, seed, ctr=seq_len_tiles,
                              compute_bw=compute_bw, group_id=gid, chunk_factor=chunk_factor)

    def maximum(g, state, elements):
        return binary(g, state[0], elements[0], map_fn.Max(), 1)

    def update(g, state, elements):
        value, scale = elements
        scaled = binary(g, state[0], scale, map_fn.Mul(), 1)
        return binary(g, scaled, value, map_fn.Add(), 1)

    maxima = scan((unary(scores, map_fn.RowWiseMax()),), maximum, SOFTMAX_INIT[0])
    prior, current = (maxima, 1), (maxima, 0)
    scale = unary(binary(graph, prior, current, map_fn.Sub(), 1), map_fn.Exp())
    weights = unary(binary(graph, scores, current, map_fn.Sub(), 0), map_fn.Exp())
    mass = unary(weights, map_fn.RowWiseSum())
    numerator = binary(graph, weights, values, map_fn.Matmul(weight_transposed=True), 0)
    denom = scan((mass, scale), update, 0.0)
    accum = scan((numerator, scale), update, 0.0)
    finals = tuple(TakeLast(graph, (op, 0), group_id=gid) for op in (maxima, denom, accum))

    def merge(g, state, inputs):
        return softmax_merge(g, state, inputs, compute_bw=compute_bw)

    # Serialize the merge just as the epilogue of a chunked tuple Reduce does.
    _, total, weighted = Reduce.from_body(
        graph, finals, merge, SOFTMAX_INIT, commutative=True, chunk_factor=1, group_id=gid)
    return BinaryMap(graph, weighted, total, map_fn.Div(), True, compute_bw, group_id=group_id_norm)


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
