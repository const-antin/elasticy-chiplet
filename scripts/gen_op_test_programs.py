#!/usr/bin/env python3
"""Generate example/programs/op_<name>.py for each StepOps class in ops.py."""

from __future__ import annotations

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PROGRAMS = REPO / "example" / "programs"

HEADER = '''\
"""
Minimal STeP program exercising {op} (AddressReader stimulus, AddressWriter sink).

Exposes build_graph(seed) -> MultiDiGraph for example tooling.
"""

import json
from pathlib import Path

import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.datatype import Float32
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import {ops_imports}
from step_py.utility_ops import SelectGen

from programs._op_test_common import (
    COLS,
    DEFAULT_SEED,
    ROWS,
    TILE_COL,
    TILE_ROW,
    address_reader,
    address_writer,
    rand_matrix,
    seed_everything,
    write_shape_json,
)

OUTPUT_STEM = "{stem}"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)
{body}
    return infer_broadcast(step_graph)
'''

# (filename_stem, op_class_name, extra imports in addition to the op itself, build body)
PROGRAMS_SPEC: list[tuple[str, str, str, str]] = [
    (
        "linear_off_chip_load",
        "LinearOffChipLoad",
        "LinearOffChipLoad",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    address_writer(step_graph, load)
""",
    ),
    (
        "off_chip_store",
        "OffChipStore",
        "OffChipStore",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    address_writer(step_graph, load)
""",
    ),
    (
        "unary_map",
        "UnaryMap",
        "UnaryMap",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    out = UnaryMap(
        step_graph, load, map_fn.MulImmediate(2.0), write_back_mu=True, compute_bw=1024
    )
    address_writer(step_graph, out)
""",
    ),
    (
        "binary_map",
        "BinaryMap",
        "BinaryMap",
        """
    a = rand_matrix(seed)
    b = rand_matrix(seed + 1)
    step_graph: MultiDiGraph = MultiDiGraph()
    load_a = address_reader(a)
    load_b = address_reader(b)
    out = BinaryMap(
        step_graph, load_a, load_b, map_fn.Add(), write_back_mu=True, compute_bw=1024
    )
    address_writer(step_graph, out)
""",
    ),
    (
        "broadcast",
        "Broadcast",
        "Broadcast",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    bc = Broadcast(step_graph, load, num_consumers=2)
    address_writer(step_graph, (bc, 0))
""",
    ),
    (
        "bufferize",
        "Bufferize",
        "Bufferize, Streamify",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    buff = Bufferize(step_graph, load, rank=1)
    tiles = Streamify(step_graph, buff, [], rank=1)
    address_writer(step_graph, tiles)
""",
    ),
    (
        "streamify",
        "Streamify",
        "Bufferize, Streamify",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    buff = Bufferize(step_graph, load, rank=1)
    tiles = Streamify(step_graph, buff, [], rank=1)
    address_writer(step_graph, tiles)
""",
    ),
    (
        "repeat_static",
        "RepeatStatic",
        "RepeatStatic",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    repeated = RepeatStatic(step_graph, load, repeat_factor=2)
    address_writer(step_graph, repeated)
""",
    ),
    (
        "promote",
        "Promote",
        "Promote",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    promoted = Promote(step_graph, load, promote_rank=1)
    address_writer(step_graph, promoted)
""",
    ),
    (
        "promote_outer",
        "PromoteOuter",
        "PromoteOuter",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, out_shape_tiled=(2, 1), stride=(1, 1))
    promoted = PromoteOuter(step_graph, load)
    address_writer(step_graph, promoted)
""",
    ),
    (
        "flatten",
        "Flatten",
        "Flatten, RepeatStatic",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    repeated = RepeatStatic(step_graph, load, repeat_factor=2)
    flat = Flatten(step_graph, repeated, min_rank=0, max_rank=1)
    address_writer(step_graph, flat)
""",
    ),
    (
        "parallelize",
        "Parallelize",
        "Parallelize, StaticReassemble",
        """
    data = torch.randn(2 * ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, out_shape_tiled=(2, 1), stride=(1, 1))
    par = Parallelize(
        step_graph, load, parallelize_rank=3, num_consumers=2, write_back_mu=True
    )
    merged = StaticReassemble(
        step_graph, [(par, 0), (par, 1)], merge_rank=3, write_back_mu=True
    )
    address_writer(step_graph, merged)
""",
    ),
    (
        "static_reassemble",
        "StaticReassemble",
        "Parallelize, StaticReassemble",
        """
    data = torch.randn(2 * ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, out_shape_tiled=(2, 1), stride=(1, 1))
    par = Parallelize(
        step_graph, load, parallelize_rank=3, num_consumers=2, write_back_mu=True
    )
    merged = StaticReassemble(
        step_graph, [(par, 0), (par, 1)], merge_rank=3, write_back_mu=True
    )
    address_writer(step_graph, merged)
""",
    ),
    (
        "accum",
        "Accum",
        "Accum",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    out = Accum(
        step_graph,
        load,
        output_stream_dtype=load.stream.stream_dtype,
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(TILE_ROW, TILE_COL), dtype=Float32()),
        accum_rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )
    address_writer(step_graph, out)
""",
    ),
    (
        "reshape",
        "Reshape",
        "Reshape",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    reshaped = Reshape(
        step_graph, load, chunk_size=2, reshape_rank=1, write_back_mu=True
    )
    address_writer(step_graph, reshaped)
""",
    ),
    (
        "reshape_pad_stream",
        "ReshapePadStream",
        "ReshapePadStream",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    reshaped = ReshapePadStream(
        step_graph, load, chunk_size=2, reshape_rank=1, write_back_mu=True
    )
    address_writer(step_graph, reshaped.data_tuple())
""",
    ),
    (
        "retile_streamify",
        "RetileStreamify",
        "RetileStreamify",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    retiled = RetileStreamify(step_graph, load, split_row=True, chunk=2)
    address_writer(step_graph, retiled)
""",
    ),
    (
        "linear_off_chip_load_ref",
        "LinearOffChipLoadRef",
        "LinearOffChipLoadRef",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    trigger = address_reader(torch.ones(1, 1, dtype=torch.float32), out_shape_tiled=(1, 1), tile_row=1, tile_col=1)
    load = LinearOffChipLoadRef(
        step_graph,
        ref=trigger,
        underlying=data,
        stride=(1, 1),
        out_shape_tiled=(1, 1),
        tile_row=TILE_ROW,
        tile_col=TILE_COL,
        par_dispatch=1,
    )
    address_writer(step_graph, load)
""",
    ),
    (
        "expand_ref",
        "ExpandRef",
        "ExpandRef, Promote",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    ref = address_reader(data)
    scalar = Promote(
        step_graph,
        address_reader(torch.zeros(1, 1), out_shape_tiled=(1, 1), tile_row=1, tile_col=1),
        promote_rank=1,
    )
    expanded = ExpandRef(step_graph, scalar, ref, expand_rank=1)
    address_writer(step_graph, expanded)
""",
    ),
    (
        "repeat_ref",
        "RepeatRef",
        "RepeatRef",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    ref = address_reader(data, out_shape_tiled=(1, 1, 2), stride=(1, 1, 1))
    token = address_reader(torch.ones(1, 1), out_shape_tiled=(1, 1), tile_row=1, tile_col=1)
    repeated = RepeatRef(step_graph, token, ref)
    address_writer(step_graph, repeated)
""",
    ),
    (
        "binary_map_accum",
        "BinaryMapAccum",
        "BinaryMapAccum",
        """
    a = rand_matrix(seed)
    b = rand_matrix(seed + 1)
    step_graph: MultiDiGraph = MultiDiGraph()
    load_a = address_reader(a)
    load_b = address_reader(b)
    out = BinaryMapAccum(
        step_graph,
        load_a,
        load_b,
        map_accum_fn.Matmul(weight_transposed=False),
        init_fn=init_fn.Zero(shape=(TILE_ROW, TILE_COL), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )
    address_writer(step_graph, out)
""",
    ),
    (
        "eager_merge",
        "EagerMerge",
        "EagerMerge",
        """
    step_graph: MultiDiGraph = MultiDiGraph()
    load_a = address_reader(torch.randn(2, COLS), out_shape_tiled=(2,), tile_row=1, tile_col=COLS)
    load_b = address_reader(torch.randn(2, COLS), out_shape_tiled=(2,), tile_row=1, tile_col=COLS)
    merged = EagerMerge(step_graph, [load_a, load_b], input_rank=0)
    address_writer(step_graph, merged.data_tuple())
""",
    ),
    (
        "flat_partition",
        "FlatPartition",
        "FlatPartition, PromoteOuter",
        """
    b = 2
    experts = 2
    step_graph: MultiDiGraph = MultiDiGraph()
    control = SelectGen(
        is_multihot=True,
        tensor=torch.nn.functional.one_hot(torch.tensor([0, 1]), num_classes=experts),
        n=experts,
    )
    data = torch.randn(b, COLS)
    load = address_reader(data, out_shape_tiled=(b, 1), tile_row=1, tile_col=COLS)
    parts = FlatPartition(
        step_graph,
        load,
        control,
        partition_rank=1,
        switch_cycles=[1] * experts,
        write_back_mu=True,
        num_consumers=experts,
    )
    parts.stream_list[0].shape = (1, 1)
    address_writer(step_graph, PromoteOuter(step_graph, (parts, 0)))
""",
    ),
    (
        "flat_reassemble",
        "FlatReassemble",
        "FlatPartition, FlatReassemble, PromoteOuter",
        """
    b = 2
    experts = 2
    step_graph: MultiDiGraph = MultiDiGraph()
    control = SelectGen(
        is_multihot=True,
        tensor=torch.nn.functional.one_hot(torch.tensor([0, 1]), num_classes=experts),
        n=experts,
    )
    data = torch.randn(b, COLS)
    load = address_reader(data, out_shape_tiled=(b, 1), tile_row=1, tile_col=COLS)
    parts = FlatPartition(
        step_graph,
        load,
        control,
        partition_rank=1,
        switch_cycles=[1] * experts,
        write_back_mu=True,
        num_consumers=experts,
    )
    parts.stream_list[0].shape = (1, 1)
    parts.stream_list[1].shape = (1, 1)
    merged = FlatReassemble(
        step_graph,
        [(parts, 0), (parts, 1)],
        control,
        reassemble_rank=1,
        switch_cycles=[1] * experts,
        write_back_mu=True,
    )
    address_writer(step_graph, merged)
""",
    ),
    (
        "dyn_linear_off_chip_load",
        "DynLinearOffChipLoad",
        "DynLinearOffChipLoad, LinearOffChipLoad",
        """
    from pathlib import Path
    from step_py.utility_ops import ConsumerContext
    from programs._op_test_common import LAYOUT_1X1, address_reader_grid, rand_matrix_for_layout, save_dyn_input_bundle
    data = rand_matrix_for_layout(seed, LAYOUT_1X1)
    save_dyn_input_bundle(Path("."), "input", data)
    step_graph: MultiDiGraph = MultiDiGraph()
    static_load = address_reader_grid(seed, layout=LAYOUT_1X1, tensor=data)
    ConsumerContext(step_graph, static_load)
    dyn_load = DynLinearOffChipLoad(
        input_tensor_name="input",
        tensor_shape_tiled=LAYOUT_1X1.out_shape_tiled,
        dtype=torch.float32,
        tile_row=LAYOUT_1X1.tile_row,
        tile_col=LAYOUT_1X1.tile_col,
        par_dispatch=1,
    )
    step_graph.add_node(dyn_load)
    address_writer(step_graph, dyn_load)
""",
    ),
    (
        "dyn_off_chip_store",
        "DynOffChipStore",
        "DynOffChipStore",
        """
    data = rand_matrix(seed)
    shape_path = Path(__file__).resolve().parent / "_dyn_shapes" / "op_dyn_off_chip_store.json"
    write_shape_json(shape_path, data.shape)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data)
    DynOffChipStore(
        step_graph,
        load,
        shape_file_name=str(shape_path.with_suffix("")),
        par_dispatch=1,
        store_file_name="output",
    )
""",
    ),
    (
        "dyn_streamify",
        "DynStreamify",
        "Bufferize, DynStreamify",
        """
    data = rand_matrix(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    ref = address_reader(data, out_shape_tiled=(1, 2), stride=(1, 1, 1))
    load = address_reader(
        torch.zeros(1, 1, 1, dtype=torch.float32),
        out_shape_tiled=(1, 1, 1),
        tile_row=1,
        tile_col=1,
    )
    buff = Bufferize(step_graph, load, rank=1)
    out = DynStreamify(step_graph, buff, ref, repeat_rank=1, bufferized_rank=1)
    address_writer(step_graph, out)
""",
    ),
    (
        "random_off_chip_load",
        "RandomOffChipLoad",
        "RandomOffChipLoad",
        """
    data = rand_matrix(seed)
    addrs = torch.arange(ROWS * COLS, dtype=torch.uint64).reshape(ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    raddr = address_reader(addrs, tile_row=1, tile_col=1, out_shape_tiled=(ROWS, COLS))
    load = RandomOffChipLoad(
        step_graph,
        underlying=data,
        raddr=raddr,
        tile_row=TILE_ROW,
        tile_col=TILE_COL,
        base_addr_byte=0,
        par_dispatch=1,
    )
    address_writer(step_graph, load)
""",
    ),
    (
        "random_off_chip_store",
        "RandomOffChipStore",
        "RandomOffChipStore",
        """
    data = rand_matrix(seed)
    addrs = torch.arange(ROWS * COLS, dtype=torch.uint64).reshape(ROWS, COLS)
    step_graph: MultiDiGraph = MultiDiGraph()
    waddr = address_reader(addrs, tile_row=1, tile_col=1, out_shape_tiled=(ROWS, COLS))
    wdata = address_reader(data)
    RandomOffChipStore(
        step_graph,
        underlying=data,
        wdata=wdata,
        waddr=waddr,
        tile_row=TILE_ROW,
        tile_col=TILE_COL,
        base_addr_byte=0,
        par_dispatch=1,
    )
""",
    ),
    (
        "flatmap_filter_row_streamify",
        "FlatmapFilterRowStreamify",
        "FlatmapFilterRowStreamify",
        """
    from step_py.datatype import Bool, Tile

    data = rand_matrix(seed)
    mask = torch.ones(ROWS, COLS, dtype=torch.float32)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(data, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    mask_load = address_reader(mask, tile_row=4, tile_col=4, out_shape_tiled=(4, 4))
    mask_load._stream.stream_dtype = Tile(tile_dtype=Bool(), shape=(4, 4))
    out = FlatmapFilterRowStreamify(step_graph, load, mask_load)
    address_writer(step_graph, out)
""",
    ),
    (
        "flatmap_counter",
        "FlatmapCounter",
        "FlatmapCounter",
        """
    count = torch.tensor([[3]], dtype=torch.uint64)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(count, out_shape_tiled=(1, 1), tile_row=1, tile_col=1)
    out = FlatmapCounter(step_graph, load)
    address_writer(step_graph, out, store_file_name="counter")
""",
    ),
]


def main() -> None:
    for stem, op, ops_imports, body in PROGRAMS_SPEC:
        text = HEADER.format(
            op=op,
            ops_imports=ops_imports,
            stem=f"op_{stem}",
            body=body,
        )
        path = PROGRAMS / f"op_{stem}.py"
        path.write_text(text, encoding="utf-8")
        print(f"wrote {path}")
    print(f"generated {len(PROGRAMS_SPEC)} programs")


if __name__ == "__main__":
    main()
