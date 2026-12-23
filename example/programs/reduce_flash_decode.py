"""FlashDecode expressed with canonical, shape-generic `CombineProgram` + `Reduce`.

No `Scan`, no `TakeLast`, no `t_st`, no hardcoded shapes, and no hand-written
chunk-merge or spatial-tree epilogues.
"""
from __future__ import annotations

from typing import Optional, Sequence, Tuple, Union
from networkx import MultiDiGraph

from step_py.functions import map_fn
from step_py.ops import BinaryMap, UnaryMap
from programs.reduce_op import CombineProgram, Reduce, StreamRef, add, exp, maximum, mul, sub

# Lowest finite BF16 value (neutral for max, survives hardware Select seed encoding).
SOFTMAX_MAX_NEUTRAL = -3.3895313892515355e38


def online_softmax_combine() -> CombineProgram:
    """Shape-generic commutative monoid on `(m, l, O)`.

    Works for any query-group row count `R` and any head dimension `D` without
    naming either dimension in the combine graph.
    """
    def combine(a, b):
        (ma, la, oa), (mb, lb, ob) = a, b
        m = maximum(ma, mb)
        wa = exp(sub(ma, m))
        wb = exp(sub(mb, m))
        return (m, add(mul(wa, la), mul(wb, lb)), add(mul(wa, oa), mul(wb, ob)))

    return CombineProgram.from_fn(combine, arity=3, associative=True, commutative=True)


def build_flashdecode_reduce_tail(
    graph: MultiDiGraph,
    scores: StreamRef,
    values: StreamRef,
    seq_len_tiles: Optional[StreamRef],
    *,
    chunk_factor="auto",
    seq_tiles_hint: Optional[int] = None,
    feedforward_cycles_hint: Optional[int] = None,
    feedback_buffer: Optional[bool] = None,
    return_partial: bool = False,
    group_id_attn: int = 2,
    group_id_norm: int = 3,
    compute_bw: int = 256,
) -> Union[StreamRef, Tuple[StreamRef, StreamRef, StreamRef]]:
    """Feed-forward per-block `(m_j, l_j, O_j)` followed by one `Reduce`."""
    # 1. Pure feed-forward block summary (completely outside any feedback ring).
    m_j = UnaryMap(graph, scores, map_fn.RowWiseMax(), False, compute_bw, group_id=group_id_attn)
    p_j = UnaryMap(
        graph,
        BinaryMap(graph, scores, m_j, map_fn.Sub(), False, compute_bw, group_id=group_id_attn),
        map_fn.Exp(),
        False,
        compute_bw,
        group_id=group_id_attn,
    )
    l_j = UnaryMap(graph, p_j, map_fn.RowWiseSum(), False, compute_bw, group_id=group_id_attn)
    o_j = BinaryMap(graph, p_j, values, map_fn.Matmul(True), False, compute_bw, group_id=group_id_attn)

    # 2. Single canonical Reduce over the KV-tile axis.
    m_out, l_out, o_out = Reduce(
        graph,
        inputs=(m_j, l_j, o_j),
        combine=online_softmax_combine(),
        neutral=(SOFTMAX_MAX_NEUTRAL, 0.0, 0.0),
        ctr=seq_len_tiles,
        rank=1,
        chunk_factor=chunk_factor,
        seq_tiles_hint=seq_tiles_hint,
        feedforward_cycles_hint=feedforward_cycles_hint,
        feedback_buffer=feedback_buffer,
        group_id=group_id_attn,
    )
    if return_partial:
        return (m_out, l_out, o_out)

    # 3. Single final normalization.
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
    """Reduce per-chiplet `(m, l, O)` partials with the exact same `CombineProgram`."""
    _, l_glob, o_glob = Reduce.across_shards(
        graph,
        shards=shard_partials,
        combine=online_softmax_combine(),
        neutral=(SOFTMAX_MAX_NEUTRAL, 0.0, 0.0),
        topology=topology,
        group_id=group_id_merge,
    )
    return BinaryMap(graph, o_glob, l_glob, map_fn.Div(), True, compute_bw, group_id=group_id_norm)
