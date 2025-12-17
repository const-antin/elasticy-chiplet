from typing import List, Tuple, Union

from networkx import MultiDiGraph

from step_py.ops import StepOps, Flatten, StaticReassemble


def qkv_gen_attention(
    step_graph: MultiDiGraph,
    q_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    k_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    v_streams: List[Union[StepOps, Tuple[StepOps, int]]],
) -> Tuple[StepOps, ...]:
    """
    input:  (q) 4 x [1,16,1,1] (tile: [N_HEAD,HEAD])
            (k) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
            (v) 4 x [1,16,1,1] (tile: [N_KV_HEAD,HEAD])
    output: (q) 1 x [64,1,1] (tile: [N_HEAD, HEAD])
            (k) 1 x [64,1,1] (tile: [N_KV_HEAD, HEAD])
            (v) 1 x [64,1,1] (tile: [N_KV_HEAD, HEAD])
    """
    flatten_q = [
        Flatten(
            step_graph,
            in_i,
            min_rank=2,
            max_rank=3,
        )
        for in_i in q_streams
    ]

    flatten_k = [
        Flatten(
            step_graph,
            in_i,
            min_rank=2,
            max_rank=3,
        )
        for in_i in k_streams
    ]
    flatten_v = [
        Flatten(
            step_graph,
            in_i,
            min_rank=2,
            max_rank=3,
        )
        for in_i in v_streams
    ]

    merged_q = StaticReassemble(
        step_graph,
        inputs=flatten_q,
        merge_rank=2,
        switch_cycles=[1] * 4,
    )

    merged_k = StaticReassemble(
        step_graph,
        inputs=flatten_k,
        merge_rank=2,
        switch_cycles=[1] * 4,
    )

    merged_v = StaticReassemble(
        step_graph,
        inputs=flatten_v,
        merge_rank=2,
        switch_cycles=[1] * 4,
    )
    return merged_q, merged_k, merged_v
