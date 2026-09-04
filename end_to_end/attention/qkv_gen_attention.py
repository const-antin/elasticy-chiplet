from typing import List, Tuple, Union

from networkx import MultiDiGraph

from step_py.ops import (
    StepOps,
    Flatten,
    StaticReassemble,
    FlatPartition,
    FlatReassemble,
    RetileStreamify,
    ReshapePadStream,
    PromoteOuter,
    Accum,
    get_stream,
)
from step_py.datatype import Tile
from step_py.functions import init_fn, accum_fn
from step_py.utility_ops import PrinterContext

from end_to_end.model_configs import BaseModelConfig


def qkv_gen_attention(
    step_graph: MultiDiGraph,
    q_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    k_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    v_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config,
    tile_b: int = 16,
    par_factor: int = 4,
    group_id: int = 0,
) -> Tuple[StepOps, ...]:
    """
    input:  (q) par_factor x [1,tile_b,1,1] (tile: [N_HEAD,HEAD])
            (k) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
            (v) par_factor x [1,tile_b,1,1] (tile: [N_KV_HEAD,HEAD])
    output:  (q) 1 x [1, par_factor * tile_b, N_KV_HEAD] (tile: [Q_PER_KV_HEAD, HEAD])
             (k) 1 x [1, par_factor * tile_b, N_KV_HEAD] (tile: [1, HEAD])
             (v) 1 x [1, par_factor * tile_b, N_KV_HEAD] (tile: [1, HEAD])
    """

    # par_factor x [1,tile_b,1,1] (tile: [N_HEAD,HEAD])
    flatten_q = [
        Flatten(
            step_graph,
            Flatten(
                step_graph,
                in_i,
                min_rank=2,
                max_rank=3,
                group_id=group_id,
            ),
            min_rank=0,
            max_rank=1,
            group_id=group_id,
        )
        for in_i in q_streams
    ]

    flatten_k = [
        Flatten(
            step_graph,
            Flatten(
                step_graph,
                in_i,
                min_rank=2,
                max_rank=3,
                group_id=group_id,
            ),
            min_rank=0,
            max_rank=1,
            group_id=group_id,
        )
        for in_i in k_streams
    ]
    flatten_v = [
        Flatten(
            step_graph,
            Flatten(
                step_graph,
                in_i,
                min_rank=2,
                max_rank=3,
                group_id=group_id,
            ),
            min_rank=0,
            max_rank=1,
            group_id=group_id,
        )
        for in_i in v_streams
    ]

    if len(flatten_q) > 1:
        # par_factor x [1,tile_b,1,1] (tile: [N_HEAD,HEAD])
        merge_rank = flatten_q[0].stream.rank

        merged_q = StaticReassemble(
            step_graph,
            inputs=flatten_q,
            merge_rank=merge_rank,
            switch_cycles=[1] * par_factor,
            group_id=group_id,
        )

        merged_k = StaticReassemble(
            step_graph,
            inputs=flatten_k,
            merge_rank=merge_rank,
            switch_cycles=[1] * par_factor,
            group_id=group_id,
        )

        merged_v = StaticReassemble(
            step_graph,
            inputs=flatten_v,
            merge_rank=merge_rank,
            switch_cycles=[1] * par_factor,
            group_id=group_id,
        )
    else:
        merged_q = flatten_q[0]
        merged_k = flatten_k[0]
        merged_v = flatten_v[0]

    # [par_factor * tile_b,1] (tile: [N_HEAD,HEAD])
    reshaped_q = PromoteOuter(
        graph=step_graph,
        input=merged_q,
        group_id=group_id,
    )

    reshaped_k = PromoteOuter(
        step_graph,
        input=merged_k,
        group_id=group_id,
    )

    reshaped_v = PromoteOuter(
        step_graph,
        input=merged_v,
        group_id=group_id,
    )

    # [1,par_factor * tile_b,1] (tile: [N_HEAD,HEAD])
    streamify_q = RetileStreamify(
        step_graph,
        input=reshaped_q,
        split_row=True,
        chunk=model_config.query_per_kvhead,
        group_id=group_id,
    )

    # [1,par_factor * tile_b,N_KV_HEAD] (tile: [Q_PER_KV_HEAD,HEAD])

    streamify_k = RetileStreamify(
        step_graph,
        input=reshaped_k,
        split_row=True,
        group_id=group_id,
    )

    streamify_v = RetileStreamify(
        step_graph,
        input=reshaped_v,
        split_row=True,
        group_id=group_id,
    )

    # [1,par_factor * tile_b,N_KV_HEAD] (tile: [1,HEAD])

    return streamify_q, streamify_k, streamify_v
