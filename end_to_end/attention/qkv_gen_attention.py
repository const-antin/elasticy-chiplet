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
) -> Tuple[StepOps, ...]:
    """
    input:  (q) 4 x [1,16,1,1] (tile: [N_HEAD,HEAD])
            (k) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            (v) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
    output:  (q) 1 x [1,64,N_KV_HEAD] (tile: [Q_PER_KV_HEAD, HEAD])
             (k) 1 x [1,64,N_KV_HEAD] (tile: [1, HEAD])
             (v) 1 x [1,64,N_KV_HEAD] (tile: [1, HEAD])
    """

    # 4 x [1,16,1,1] (tile: [N_HEAD,HEAD])
    flatten_q = [
        Flatten(
            step_graph,
            Flatten(
                step_graph,
                in_i,
                min_rank=2,
                max_rank=3,
            ),
            min_rank=0,
            max_rank=1,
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
            ),
            min_rank=0,
            max_rank=1,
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
            ),
            min_rank=0,
            max_rank=1,
        )
        for in_i in v_streams
    ]

    # 4 x [16,1] (tile: [N_HEAD,HEAD])
    merge_rank = flatten_q[0].stream.rank

    merged_q = StaticReassemble(
        step_graph,
        inputs=flatten_q,
        merge_rank=merge_rank,
        switch_cycles=[1] * 4,
    )

    merged_k = StaticReassemble(
        step_graph,
        inputs=flatten_k,
        merge_rank=merge_rank,
        switch_cycles=[1] * 4,
    )

    merged_v = StaticReassemble(
        step_graph,
        inputs=flatten_v,
        merge_rank=merge_rank,
        switch_cycles=[1] * 4,
    )

    # [64,1] (tile: [N_HEAD,HEAD])
    reshaped_q = ReshapePadStream(
        step_graph,
        input=merged_q,
        chunk_size=64,
        reshape_rank=1,
        write_back_mu=False,
        pad_fn=None,
        have_pad_stream=False,
    )

    reshaped_k = ReshapePadStream(
        step_graph,
        input=merged_k,
        chunk_size=64,
        reshape_rank=1,
        write_back_mu=False,
        pad_fn=None,
        have_pad_stream=False,
    )

    reshaped_v = ReshapePadStream(
        step_graph,
        input=merged_v,
        chunk_size=64,
        reshape_rank=1,
        write_back_mu=False,
        pad_fn=None,
        have_pad_stream=False,
    )

    # [1,64,1] (tile: [N_HEAD,HEAD])
    streamify_q = RetileStreamify(
        step_graph,
        input=reshaped_q,
        split_row=True,
        chunk=model_config.query_per_kvhead,
    )

    # [1,64,N_KV_HEAD] (tile: [Q_PER_KV_HEAD,HEAD])

    streamify_k = RetileStreamify(
        step_graph,
        input=reshaped_k,
        split_row=True,
    )

    streamify_v = RetileStreamify(
        step_graph,
        input=reshaped_v,
        split_row=True,
    )

    # [1,64,N_KV_HEAD] (tile: [1,HEAD])

    return streamify_q, streamify_k, streamify_v
