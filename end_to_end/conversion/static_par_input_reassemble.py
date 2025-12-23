"""
The parallelization factor for the batch dimension is different between qkv generation
and attention.
Therefore, to do the residual add correctly, we need to reorder the input to match the
parallelization strategy for the batch dimension in attention.

This can be see as mirroring the following nodes to the input before the residual add.
- RetileStreamify (retile_streamify_row): qkv_gen > view > retile_streamify_row
- StaticReassemble (merged_q): qkv_gen_attention > merged_q
- The Parallelize (partition_query) gets cancelled out with StaticReassemble (collected_inputs)
- Reshape (reshape_16): conversion > o_proj > reshape_o_proj > reshape_16
- RetileRow (accum_rows): conversion > o_proj > reshape_o_proj > accum_rows

4 x [1,1,1] (tile: [16,HID])
(RetileStreamify) => 4 x [1,1,16] (tile: [1,HID])
(Flatten) => 4 x [16] (tile: [1,HID])
(StaticReassemble) => 1 x [64] (tile: [1,HID])
(Reshape) => 1 x [4,16] (tile: [1,HID])
(RetileRow) => 1 x [4] (tile: [16,HID])
"""

from typing import Dict, List, Union, Tuple
from networkx import MultiDiGraph

from end_to_end.attention.flashattn import build_flashattn_graph
from rewrite.broadcast import infer_broadcast
from sim import HBMConfig, SimConfig, serialize, simulate
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, init_fn, map_fn

from end_to_end.model_configs import *


def input_reassemble(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config: BaseModelConfig,
    sim_config: Dict,
):
    # RetileStreamify
    # input:  4 x [1,1,1] (tile: [16,HID])
    # output: 4 x [1,1,16](tile: [1,HID])

    retiled_inputs = [
        RetileStreamify(
            graph=step_graph,
            input=in_i,
            split_row=True,
        )
        for in_i in inputs
    ]

    # Flatten
    # input: 4 x [1,1,16](tile: [1,HID])
    # output:4 x [16] (tile: [1,HID])
    flattened_inputs = [Flatten(step_graph, in_i, 0, 2) for in_i in retiled_inputs]

    # StaticReassemble
    # input:  4 x [16] (tile: [1,HID])
    # output: 1 x [64] (tile: [1,HID])
    collected_input = StaticReassemble(
        graph=step_graph,
        inputs=flattened_inputs,
        merge_rank=0,
        switch_cycles=[1] * len(flattened_inputs),
    )

    # Reshape
    # input:  1 x [64] (tile: [1,HID])
    # output: 1 x [4,16] (tile: [1,HID])
    reshape_16 = ReshapePadStream(
        graph=step_graph,
        input=collected_input,
        chunk_size=16,
        reshape_rank=0,
        write_back_mu=False,
        pad_fn=init_fn.Zero(shape=(1, model_config.hidden_dim), dtype=Float32()),
        have_pad_stream=False,
    )

    # Accum(RetileRow)
    # input:  1 x [4,16] (tile: [1,HID])
    # output: 1 x [4] (tile: [16,HID])
    return Accum(
        graph=step_graph,
        input=reshape_16,
        output_stream_dtype=Tile(Float32(), (16, model_config.hidden_dim)),
        fn=accum_fn.RetileRow(),
        init_fn=init_fn.Empty((0, model_config.hidden_dim), Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=sim_config["compute_bw"]["retile"],
    )
