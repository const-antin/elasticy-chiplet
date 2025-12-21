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


def input_reassemble(
    step_graph: MultiDiGraph,
    input_streams: List[Union[StepOps, Tuple[StepOps, int]]],
    partition_select: Union[StepOps, Tuple[StepOps, int]],
    reassemble_select: Union[StepOps, Tuple[StepOps, int]],
    model_config: BaseModelConfig,
    sim_config,
) -> StepOps:
    """
    input: par x [1,1,1] (tile: [par_batch,HID])

    (retile streamify (row)) => par x [1,1,par_batch] (tile: [1,HID])
    - This corresponds to the RetileStreamify don for each parallel region
      in (qkv_gen > view > retile_streamify_row).

    (flatten) => par x [par_batch] (tile: [1,HID])

    (static reassemble) => [batch] (tile: [1,HID])
    - This corresponds to the StaticReassemble in qkv_gen_attention (merged_q, merged_k, merged_v)

    (reshape) => [1,batch] (tile: [1,HID])

    (flatpartition) => 4 x [Dyn] (tile: [1,HID])
    - select: use reassemble_eager_merge returned from build_dynamic_par (this is the one
      used to partition the inputs to parallel regions in build_dynamic_par)
    - refer to partition_query in build_dynamic_par
    - use long FIFOs for the outputs to avoid delay due to backpressue
      as there is a long parallel path going through the subgraph created in
      build_dynamic_par for attention

    (reassemble) => [batch] (tile: [1,HID])
    - Use the first eager merge used in the subgraph for reshaping and o_proj

    (reshape) => [par,par_batch] (tile: [1,HID])
    (retile row) => [par] (tile: [par_batch, HID])
    """

    # Retile streamify (row)
    # input:  4 x [1,1,1] (tile: [16,HID])
    # output: 4 x [1,1,16] (tile: [1,HID])
    retile_streamify_row = [
        RetileStreamify(
            step_graph,
            input=in_i,
            split_row=True,
        )
        for in_i in input_streams
    ]

    # Flatten (0,2)
    # input: 4 x [1,1,16] (tile: [1,HID])
    # output: 4 x [16] (tile: [1,HID])
    flatten_streams = [Flatten(step_graph, in_i, 0, 2) for in_i in retile_streamify_row]

    # Static Reassemble
    # input: 4 x [16] (tile: [1,HID])
    # output: [64] (tile: [1,HID])
    static_reassemble = StaticReassemble(
        step_graph,
        flatten_streams,
        flatten_streams[0].stream.rank,
        switch_cycles=[1] * len(flatten_streams),
    )

    # Reshape
    # input: [64] (tile: [1,HID])
    # output: [1,64] (tile: [1,HID])
    reshape_batch = ReshapePadStream(
        step_graph,
        input=static_reassemble,
        chunk_size=static_reassemble.stream.shape[0],
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=init_fn.Zero(
            shape=(1, model_config.head_dim),
            dtype=static_reassemble.stream.stream_dtype.tile_dtype,
        ),
        have_pad_stream=False,
    )

    # flatpartition
    # input: [1,B] (tile: [1,HID])
    # control: [1,B] (tile: [1,HID])
    # output: 4 x [Dyn] (tile: [1,HID])
    partition_inputs = FlatPartition(
        graph=step_graph,
        input=reshape_batch,
        control=partition_select,
        partition_rank=0,
        switch_cycles=[1] * 4,
        write_back_mu=False,
        num_consumers=4,
    )

    sim_config["channel_dict"][partition_inputs.instance_id] = sim_config[
        "residual_fifo_depth"
    ]

    # Reassemble
    # input: 4 x [Dyn] (tile: [1,HID])
    # select: [B] (tile: [1,HID])
    # output: [B,1] (tile: [1,HID])
    #      => [B] (tile: [1,HID])
    reassemble_reorderd = Flatten(
        step_graph,
        FlatReassemble(
            graph=step_graph,
            inputs=[(partition_inputs, i) for i in range(4)],
            control=reassemble_select,
            reassemble_rank=0,
            switch_cycles=[1] * 4,
            write_back_mu=False,
        ),
        0,
        1,
    )

    reassemble_reorderd.stream.shape = (64,)

    # Reshape
    # input: [64] (tile: [1,HID])
    # output: [4,16] (tile: [1,HID])
    reshape_for_tiling = ReshapePadStream(
        graph=step_graph,
        input=reassemble_reorderd,
        chunk_size=16,
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=init_fn.Zero(
            shape=(1, model_config.hidden_dim),
            dtype=reassemble_reorderd.stream.stream_dtype.tile_dtype,
        ),
        have_pad_stream=False,
    )

    # _ = PrinterContext(step_graph, reshape_for_tiling)

    # Retile Row
    # input: [4,16] (tile: [1,HID])
    # output: [4] (tile: [16,HID])
    tile_row_size = get_stream(reshape_for_tiling).shape[-1]
    tile_batch = Accum(
        graph=step_graph,
        input=reshape_for_tiling,
        output_stream_dtype=Tile(
            tile_dtype=reshape_for_tiling.stream.stream_dtype.tile_dtype,
            shape=(
                tile_row_size,
                model_config.hidden_dim,
            ),
        ),
        fn=accum_fn.RetileRow(),
        init_fn=init_fn.Empty(
            shape=(0, model_config.hidden_dim),
            dtype=reshape_for_tiling.stream.stream_dtype.tile_dtype,
        ),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
    )

    return tile_batch
