from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, map_fn, init_fn, map_accum_fn
from proto import datatype_pb2, func_pb2, graph_pb2, ops_pb2
from step_py.datatype import *
import numpy as np


def stamp_operation_parallelism(operator, op) -> None:
    """Set Operation-level parallel_factor on every serialized operator."""
    pf = op.parallel_factor
    if pf is None or pf <= 0:
        pf = 1
    operator.parallel_factor = pf


@dataclass
class HBMConfig:
    addr_offset: int
    channel_num: int
    per_channel_latency: int
    per_channel_init_interval: int
    per_channel_outstanding: int
    per_channel_start_up_time: int


@dataclass
class SimConfig:
    channel_depth: Optional[int]
    functional_sim: bool = True
    mock_bf16: bool = False
    config_dict: Optional[Dict[int, int]] = None


def simulate(
    graph: MultiDiGraph,
    logging: bool,
    hbm_config: HBMConfig,
    sim_config: SimConfig,
    protobuf_file: str,
    db_name: Optional[str] = None,
):
    import step_perf  # pylint: disable=import-outside-toplevel

    serialize(graph, protobuf_file, sim_config.functional_sim)

    cycles = 0
    duration_ms = 0
    duration_s = 0

    result, cycles, duration_ms, duration_s = (
        step_perf.run_graph(  # pylint: disable=no-member
            protobuf_file, logging, hbm_config, sim_config, db_name
        )
    )
    print(f"Result: {result}")
    print(f"Cycles: {cycles}")
    print(f"Duration: {duration_ms} ms, {duration_s} s")

    return cycles, duration_ms, duration_s


# pylint: disable=no-member
def to_pb_elem_to_elem_func(
    op_fn: map_fn.MapFn,
) -> func_pb2.ElemtoElemFunc:  # pylint: disable=no-member
    func_pb = func_pb2.ElemtoElemFunc()  # pylint: disable=no-member
    if isinstance(op_fn, map_fn.Matmul):
        map_fn_pb = func_pb2.Matmul()
        map_fn_pb.weight_transposed = op_fn.weight_transposed
        func_pb.matmul.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.DynMatmul):
        map_fn_pb = func_pb2.DynMatmul()
        map_fn_pb.weight_transposed = op_fn.weight_transposed
        func_pb.dyn_matmul.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Silu):
        map_fn_pb = func_pb2.Silu()
        func_pb.silu.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Mul):
        map_fn_pb = func_pb2.Mul()
        func_pb.mul.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Add):
        map_fn_pb = func_pb2.Add()
        func_pb.add.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Div):
        map_fn_pb = func_pb2.Div()
        func_pb.div.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Sub):
        map_fn_pb = func_pb2.Sub()
        func_pb.sub.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Max):
        map_fn_pb = func_pb2.Max()
        func_pb.max.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.RowWiseSum):
        map_fn_pb = func_pb2.RowWiseSum()
        func_pb.row_wise_sum.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.RowWiseMax):
        map_fn_pb = func_pb2.RowWiseMax()
        func_pb.row_wise_max.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Exp):
        map_fn_pb = func_pb2.Exp()
        func_pb.exp.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Pow2):
        map_fn_pb = func_pb2.Pow2()
        func_pb.pow2.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Rsqrt):
        map_fn_pb = func_pb2.Rsqrt()
        func_pb.rsqrt.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.SetOffset):
        map_fn_pb = func_pb2.SetOffset()
        func_pb.set_offset.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.RowWiseAppend):
        map_fn_pb = func_pb2.RowWiseAppend()
        func_pb.row_wise_append.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.ColWiseAppend):
        map_fn_pb = func_pb2.ColWiseAppend()
        func_pb.col_wise_append.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.CacheWriteAddrGen):
        map_fn_pb = func_pb2.CacheWriteAddrGen()
        map_fn_pb.offset_per_idx = op_fn.row_offset
        func_pb.cache_write_addr_gen.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.MaskCol):
        map_fn_pb = func_pb2.MaskCol()
        map_fn_pb.row = 1
        map_fn_pb.col = op_fn.tile.shape[1]
        func_pb.mask_col.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.MaskRow):
        map_fn_pb = func_pb2.MaskRow()
        map_fn_pb.row = op_fn.tile.shape[0]
        map_fn_pb.col = 1  # op_fn.tile.shape[1]
        func_pb.mask_row.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.MulImmediate):
        map_fn_pb = func_pb2.MulConstant()
        if isinstance(op_fn.constant, int):
            map_fn_pb.constant = op_fn.constant
        elif isinstance(op_fn.constant, float):
            map_fn_pb.constant_float = op_fn.constant
        else:
            raise ValueError(f"Unsupported constant type: {type(op_fn.constant)}")
        func_pb.mul_constant.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.AddImmediate):
        map_fn_pb = func_pb2.AddConstant()
        if isinstance(op_fn.constant, int):
            map_fn_pb.constant = op_fn.constant
        elif isinstance(op_fn.constant, float):
            map_fn_pb.constant_float = op_fn.constant
        else:
            raise ValueError(f"Unsupported constant type: {type(op_fn.constant)}")
        func_pb.add_constant.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.SubImmediate):
        map_fn_pb = func_pb2.SubConstant()
        if isinstance(op_fn.constant, int):
            map_fn_pb.constant = op_fn.constant
        elif isinstance(op_fn.constant, float):
            map_fn_pb.constant_float = op_fn.constant
        else:
            raise ValueError(f"Unsupported constant type: {type(op_fn.constant)}")
        func_pb.sub_constant.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.IsEqual):
        map_fn_pb = func_pb2.IsEqual()
        func_pb.is_equal.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.Leq):
        map_fn_pb = func_pb2.Leq()
        func_pb.leq.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.SelectToScalar):
        map_fn_pb = func_pb2.SelectToScalar()
        func_pb.select_to_scalar.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.MultihotToU64):
        map_fn_pb = func_pb2.MultihotToU64()
        func_pb.multihot_to_u64.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.U64ToMultihot):
        map_fn_pb = func_pb2.U64ToMultihot()
        map_fn_pb.width = op_fn.width
        func_pb.u64_to_multihot.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_fn.ToConstInt):
        map_fn_pb = func_pb2.ToConstInt()
        map_fn_pb.constant = op_fn.constant
        func_pb.to_const_int.CopyFrom(map_fn_pb)
    else:
        raise NotImplementedError(
            f"Function {op_fn} is not implemented for serialization."
        )
    return func_pb


# pylint: disable=no-member
def to_pb_map_accum_func(
    op_fn: map_accum_fn.MapAccumFn,
) -> func_pb2.MapAccumFunc:  # pylint: disable=no-member
    func_pb = func_pb2.MapAccumFunc()  # pylint: disable=no-member
    if isinstance(op_fn, map_accum_fn.Matmul):
        map_fn_pb = func_pb2.Matmul()
        map_fn_pb.weight_transposed = op_fn.weight_transposed
        func_pb.matmul.CopyFrom(map_fn_pb)
    elif isinstance(op_fn, map_accum_fn.DynMatmul):
        map_fn_pb = func_pb2.DynMatmul()
        map_fn_pb.weight_transposed = op_fn.weight_transposed
        func_pb.dyn_matmul.CopyFrom(map_fn_pb)
    else:
        raise NotImplementedError(
            f"Function {op_fn} is not implemented for serialization."
        )
    return func_pb


def to_pb_accum_func(
    op_fn: accum_fn.AccumFn,
) -> func_pb2.AccumFunc:  # pylint: disable=no-member
    func_pb = func_pb2.AccumFunc()  # pylint: disable=no-member
    if isinstance(op_fn, accum_fn.Mul):
        accum_fn_pb = func_pb2.Mul()
        func_pb.mul.CopyFrom(accum_fn_pb)
    elif isinstance(op_fn, accum_fn.Add):
        accum_fn_pb = func_pb2.Add()
        func_pb.add.CopyFrom(accum_fn_pb)
    elif isinstance(op_fn, accum_fn.Max):
        accum_fn_pb = func_pb2.Max()
        func_pb.max.CopyFrom(accum_fn_pb)
    elif isinstance(op_fn, accum_fn.RetileRow):
        accum_fn_pb = func_pb2.RetileRow()
        func_pb.retile_row.CopyFrom(accum_fn_pb)
    elif isinstance(op_fn, accum_fn.RetileCol):
        accum_fn_pb = func_pb2.RetileCol()
        func_pb.retile_col.CopyFrom(accum_fn_pb)
    elif isinstance(op_fn, accum_fn.SignalReqAllRead):
        accum_fn_pb = func_pb2.SignalReqAllRead()
        func_pb.signal_req_all_read.CopyFrom(accum_fn_pb)

    else:
        raise NotImplementedError(
            f"Function {op_fn} is not implemented for serialization."
        )
    return func_pb


# pylint: disable=no-member
def to_pb_init_func(op_fn: init_fn.InitFn) -> func_pb2.InitFunc:
    func_pb = func_pb2.InitFunc()
    if isinstance(op_fn, init_fn.Zero):
        func_pb.zero.CopyFrom(func_pb2.Zero())
    elif isinstance(op_fn, init_fn.Empty):
        func_pb.empty.CopyFrom(func_pb2.Empty())
    elif isinstance(op_fn, init_fn.DynEmpty):
        func_pb.dyn_empty.CopyFrom(func_pb2.DynEmpty())
    else:
        raise NotImplementedError(
            f"Function {op_fn} is not implemented for serialization."
        )

    return func_pb


def tile_to_pb_datatype(
    dtype_pb: datatype_pb2.DataType,
    dtype: Tile,
):
    if isinstance(dtype.tile_dtype, Float32):
        f32_pb = datatype_pb2.F32()
        f32_pb.row_static = dtype.shape[0]
        f32_pb.col_static = dtype.shape[1]
        dtype_pb.f32.CopyFrom(f32_pb)
    elif isinstance(dtype.tile_dtype, Float16):
        f16_pb = datatype_pb2.F16()
        f16_pb.row_static = dtype.shape[0]
        f16_pb.col_static = dtype.shape[1]
        dtype_pb.f16.CopyFrom(f16_pb)
    elif isinstance(dtype.tile_dtype, Uint64):
        u64_pb = datatype_pb2.U64()
        u64_pb.row_static = dtype.shape[0]
        u64_pb.col_static = dtype.shape[1]
        dtype_pb.u64.CopyFrom(u64_pb)
    elif isinstance(dtype.tile_dtype, Bool):
        bool_pb = datatype_pb2.Bool()
        bool_pb.row_static = dtype.shape[0]
        bool_pb.col_static = dtype.shape[1]
        dtype_pb.bool.CopyFrom(bool_pb)
    else:
        raise ValueError(f"Unsupported Tile datatype({dtype})")

    return dtype_pb


def dyn_tile_to_pb_datatype(
    dtype_pb: datatype_pb2.DataType,
    dtype: DynTile,
):
    if isinstance(dtype.tile_dtype, Float32):
        f32_pb = datatype_pb2.F32()

        if isinstance(dtype.shape[0], DynDim):
            f32_pb.row_dynamic = str(dtype.shape[0].expr)
        else:
            f32_pb.row_static = dtype.shape[0]

        if isinstance(dtype.shape[1], DynDim):
            f32_pb.col_dynamic = str(dtype.shape[1].expr)
        else:
            f32_pb.col_static = dtype.shape[1]

        dtype_pb.f32.CopyFrom(f32_pb)
    elif isinstance(dtype.tile_dtype, Float16):
        f16_pb = datatype_pb2.F16()

        if isinstance(dtype.shape[0], DynDim):
            f16_pb.row_dynamic = str(dtype.shape[0].expr)
        else:
            f16_pb.row_static = dtype.shape[0]

        if isinstance(dtype.shape[1], DynDim):
            f16_pb.col_dynamic = str(dtype.shape[1].expr)
        else:
            f16_pb.col_static = dtype.shape[1]

        dtype_pb.f16.CopyFrom(f16_pb)
    elif isinstance(dtype.tile_dtype, Uint64):
        u64_pb = datatype_pb2.U64()
        if isinstance(dtype.shape[0], DynDim):
            u64_pb.row_dynamic = str(dtype.shape[0].expr)
        else:
            u64_pb.row_static = dtype.shape[0]
        if isinstance(dtype.shape[1], DynDim):
            u64_pb.col_dynamic = str(dtype.shape[1].expr)
        else:
            u64_pb.col_static = dtype.shape[1]
        dtype_pb.u64.CopyFrom(u64_pb)
    elif isinstance(dtype.tile_dtype, Bool):
        bool_pb = datatype_pb2.Bool()
        if isinstance(dtype.shape[0], DynDim):
            bool_pb.row_dynamic = str(dtype.shape[0].expr)
        else:
            bool_pb.row_static = dtype.shape[0]
        if isinstance(dtype.shape[1], DynDim):
            bool_pb.col_dynamic = str(dtype.shape[1].expr)
        else:
            bool_pb.col_static = dtype.shape[1]
        dtype_pb.bool.CopyFrom(bool_pb)
    else:
        raise ValueError(f"Unsupported Tile datatype({dtype})")

    return dtype_pb


def to_pb_datatype(
    dtype: Union[Tile, Buffer, Select, ElementTP],
) -> datatype_pb2.DataType:
    if isinstance(dtype, Tile):
        dtype_pb = datatype_pb2.DataType()
        return tile_to_pb_datatype(dtype_pb, dtype)
    elif isinstance(dtype, DynTile):
        dtype_pb = datatype_pb2.DataType()
        return dyn_tile_to_pb_datatype(dtype_pb, dtype)
    elif isinstance(dtype, Buffer):
        dtype_pb = datatype_pb2.DataType()
        if isinstance(dtype.buff_dtype, Tile):
            buff_pb = datatype_pb2.Buffer()

            if isinstance(dtype.buff_dtype.tile_dtype, Float32):
                f32_pb = datatype_pb2.F32()

                if isinstance(dtype.buff_dtype.shape[0], DynDim):
                    f32_pb.row_dynamic = str(dtype.buff_dtype.shape[0].expr)
                else:
                    f32_pb.row_static = dtype.buff_dtype.shape[0]

                if isinstance(dtype.buff_dtype.shape[1], DynDim):
                    f32_pb.col_dynamic = str(dtype.buff_dtype.shape[1].expr)
                else:
                    f32_pb.col_static = dtype.buff_dtype.shape[1]

                buff_pb.f32.CopyFrom(f32_pb)
            elif isinstance(dtype.buff_dtype.tile_dtype, Float16):
                f16_pb = datatype_pb2.F16()

                if isinstance(dtype.buff_dtype.shape[0], DynDim):
                    f16_pb.row_dynamic = str(dtype.buff_dtype.shape[0].expr)
                else:
                    f16_pb.row_static = dtype.buff_dtype.shape[0]

                if isinstance(dtype.buff_dtype.shape[1], DynDim):
                    f16_pb.col_dynamic = str(dtype.buff_dtype.shape[1].expr)
                else:
                    f16_pb.col_static = dtype.buff_dtype.shape[1]

                buff_pb.f16.CopyFrom(f16_pb)
            elif isinstance(dtype.buff_dtype.tile_dtype, Uint64):
                u64_pb = datatype_pb2.U64()

                if isinstance(dtype.buff_dtype.shape[0], DynDim):
                    u64_pb.row_dynamic = str(dtype.buff_dtype.shape[0].expr)
                else:
                    u64_pb.row_static = dtype.buff_dtype.shape[0]

                if isinstance(dtype.buff_dtype.shape[1], DynDim):
                    u64_pb.col_dynamic = str(dtype.buff_dtype.shape[1].expr)
                else:
                    u64_pb.col_static = dtype.buff_dtype.shape[1]

                buff_pb.u64.CopyFrom(u64_pb)
            else:
                raise ValueError(
                    f"Unsupported Tile datatype({dtype.buff_dtype.tile_dtype}) for Buffer"
                )

            dtype_pb.buffer.CopyFrom(buff_pb)
            return dtype_pb
        else:
            raise ValueError(f"Unsupported Buffer datatype({dtype})")
    elif isinstance(dtype, Select):
        dtype_pb = datatype_pb2.DataType()
        if isinstance(dtype, MultiHot):
            multihot_pb = datatype_pb2.MultiHot()
            multihot_pb.width = dtype.total_n
            dtype_pb.multi_hot.CopyFrom(multihot_pb)
            return dtype_pb
        if isinstance(dtype, Index):
            index_pb = datatype_pb2.Index()
            index_pb.width = dtype.total_n
            dtype_pb.index.CopyFrom(index_pb)
            return dtype_pb

        raise ValueError(f"Unsupported Select datatype({dtype})")
    elif isinstance(dtype, Uint64):
        dtype_pb = datatype_pb2.DataType()
        dtype_pb.scalar_u64.CopyFrom(datatype_pb2.ScalarU64())
        return dtype_pb
    elif isinstance(dtype, Bool):
        dtype_pb = datatype_pb2.DataType()
        dtype_pb.scalar_bool.CopyFrom(datatype_pb2.ScalarBool())
        return dtype_pb
    raise ValueError(f"Unsupported datatype({dtype})")


# pylint: disable=no-member
def to_pb_dim_shape(shape: Tuple) -> List:
    dims = []
    for dim in shape:
        dim_pb = ops_pb2.DimShape()
        if isinstance(dim, DynDim):
            dim_pb.dynamic = str(dim.expr)
        else:
            dim_pb.static = dim
        dims.append(dim_pb)
    return dims


def skip_stream_shape(op) -> bool:
    if isinstance(
        op,
        (
            Broadcast,
            Parallelize,
            FlatPartition,
            OffChipStore,
            DynOffChipStore,
            EagerMerge,
            PrinterContext,
            ConsumerContext,
        ),
    ):
        return True
    if isinstance(op, ReshapePadStream) and op.have_pad_stream:
        return True
    return False


# pylint: disable=no-member
def serialize(
    graph: MultiDiGraph,
    protobuf_file: str,
    functional: bool,
    phases: Optional[Dict[int, str]] = None,
):
    prog_graph = graph_pb2.ProgramGraph()  # pylint: disable=no-member
    prog_graph.name = ""

    if phases:
        for group_id in sorted(phases):
            phase_pb = prog_graph.phases.add()
            phase_pb.group_id = group_id
            phase_pb.name = phases[group_id]

    for op_node in graph.nodes(data=True):
        operator = prog_graph.operators.add()
        if isinstance(op_node, Tuple):
            op, _ = op_node
        else:
            op = op_node
        operator.name = str(op)
        operator.id = op.instance_id
        operator.group_id = op.group_id
        if op.chiplet_placement is not None:
            operator.chiplet_placement.CopyFrom(ops_pb2.ChipletPlacement(
                domain=op.chiplet_placement.domain, shard=op.chiplet_placement.shard))

        if not skip_stream_shape(op):
            # Scan has two output streams (see its own class doc) -- both
            # share the same shape, so index 0 ("next") is representative;
            # the Rust parser derives `rank` from this field's last dim.
            shape_stream = op.stream_idx(0) if isinstance(op, Scan) else op.stream
            operator.out_stream_shape.extend(to_pb_dim_shape(shape_stream.shape))

        if isinstance(op, OffChipStore):
            offchipstore_pb = ops_pb2.OffChipStore()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                offchipstore_pb.input_id = input_node.instance_id
                offchipstore_pb.stream_idx = idx
                offchipstore_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                offchipstore_pb.input_id = op.input.instance_id
                offchipstore_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            offchipstore_pb.tensor_shape_tiled.extend(list(op.tensor_shape_tiled))
            offchipstore_pb.tile_row = op.tile_row
            offchipstore_pb.tile_col = op.tile_col
            if functional:
                offchipstore_pb.store_path = op.store_file_name
            offchipstore_pb.par_dispatch = op.par_dispatch

            operator.off_chip_store.CopyFrom(offchipstore_pb)
        elif isinstance(op, DynOffChipStore):
            dyn_offchipstore_pb = ops_pb2.DynOffChipStore()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                dyn_offchipstore_pb.input_id = input_node.instance_id
                dyn_offchipstore_pb.stream_idx = idx
                dyn_offchipstore_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                dyn_offchipstore_pb.input_id = op.input.instance_id
                dyn_offchipstore_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            dyn_offchipstore_pb.shape_path = op.shape_path
            dyn_offchipstore_pb.tile_row = op.tile_row
            dyn_offchipstore_pb.tile_col = op.tile_col
            dyn_offchipstore_pb.par_dispatch = op.par_dispatch

            if functional:
                dyn_offchipstore_pb.store_path = op.store_file_name

            operator.dyn_off_chip_store.CopyFrom(dyn_offchipstore_pb)
        elif isinstance(op, LinearOffChipLoad):
            linear_off_chip_load_pb = ops_pb2.LinearOffChipLoad()
            linear_off_chip_load_pb.tensor_shape_tiled.extend(
                list(op.tensor_shape_tiled)
            )
            linear_off_chip_load_pb.stride.extend(list(op.stride))
            linear_off_chip_load_pb.out_shape_tiled.extend(list(op.out_shape_tiled))
            linear_off_chip_load_pb.tile_row = op.tile_row
            linear_off_chip_load_pb.tile_col = op.tile_col
            linear_off_chip_load_pb.n_byte = op.n_byte
            linear_off_chip_load_pb.par_dispatch = op.par_dispatch
            linear_off_chip_load_pb.transposed = op.transposed

            linear_off_chip_load_pb.dtype.CopyFrom(
                to_pb_datatype(op.stream.stream_dtype)
            )

            if functional or op.save_npy:
                file_path = f"{str(op)}.npy"
                linear_off_chip_load_pb.npy_path = file_path
                np.save(file_path, op.underlying.detach().contiguous().numpy())
                print(f"Saved {str(op)} data to {file_path}")

            operator.linear_off_chip_load.CopyFrom(linear_off_chip_load_pb)
        elif isinstance(op, LinearOffChipLoadRef):
            linear_off_chip_load_ref_pb = ops_pb2.LinearOffChipLoadRef()

            if isinstance(op.ref, Tuple):
                ref_node, idx = op.ref
                linear_off_chip_load_ref_pb.ref_stream_idx = idx
                linear_off_chip_load_ref_pb.ref_id = ref_node.instance_id
                linear_off_chip_load_ref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(ref_node.stream_idx(idx).stream_dtype)
                )

            else:
                linear_off_chip_load_ref_pb.ref_id = op.ref.instance_id
                linear_off_chip_load_ref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(op.ref.stream.stream_dtype)
                )

            linear_off_chip_load_ref_pb.tensor_shape_tiled.extend(
                list(op.tensor_shape_tiled)
            )
            linear_off_chip_load_ref_pb.stride.extend(list(op.stride))
            linear_off_chip_load_ref_pb.out_shape_tiled.extend(list(op.out_shape_tiled))
            linear_off_chip_load_ref_pb.tile_row = op.tile_row
            linear_off_chip_load_ref_pb.tile_col = op.tile_col
            linear_off_chip_load_ref_pb.n_byte = op.n_byte
            linear_off_chip_load_ref_pb.par_dispatch = op.par_dispatch
            linear_off_chip_load_ref_pb.transposed = op.transposed
            linear_off_chip_load_ref_pb.trigger_rank = op.trigger_rank

            linear_off_chip_load_ref_pb.dtype.CopyFrom(
                to_pb_datatype(op.stream.stream_dtype)
            )

            if functional:
                file_path = f"{str(op)}.npy"
                linear_off_chip_load_ref_pb.npy_path = file_path
                np.save(file_path, op.underlying.detach().contiguous().numpy())
                print(f"Saved {str(op)} data to {file_path}")

            operator.linear_off_chip_load_ref.CopyFrom(linear_off_chip_load_ref_pb)
        elif isinstance(op, RandomOffChipLoad):
            randomoffchipload_pb = ops_pb2.RandomOffChipLoad()

            randomoffchipload_pb.track_traffic = op.track_traffic

            if isinstance(op.raddr, Tuple):
                raddr_node, idx = op.raddr
                randomoffchipload_pb.raddr_stream_idx = idx
                randomoffchipload_pb.raddr_id = raddr_node.instance_id
            elif isinstance(op.raddr, StepOps):
                randomoffchipload_pb.raddr_id = op.raddr.instance_id

            randomoffchipload_pb.tensor_shape_tiled.extend(list(op.tensor_shape_tiled))
            randomoffchipload_pb.tile_row = op.tile_row
            randomoffchipload_pb.tile_col = op.tile_col
            randomoffchipload_pb.n_byte = op.n_byte
            randomoffchipload_pb.base_addr_byte = op.base_addr_byte
            randomoffchipload_pb.par_dispatch = op.par_dispatch
            randomoffchipload_pb.transposed = op.transposed

            randomoffchipload_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            if functional:
                file_path = f"{str(op)}.npy"
                randomoffchipload_pb.npy_path = file_path
                np.save(file_path, op.underlying.detach().contiguous().numpy())
                print(f"Saved {str(op)} data to {file_path}")

            operator.random_off_chip_load.CopyFrom(randomoffchipload_pb)
        elif isinstance(op, DynLinearOffChipLoad):
            dyn_offchipload_pb = ops_pb2.DynLinearOffChipLoad()

            dyn_offchipload_pb.shape_path = f"{op.input_tensor_name}.json"
            if functional:
                dyn_offchipload_pb.npy_path = f"{op.input_tensor_name}.npy"

            dyn_offchipload_pb.tile_row = op.tile_row
            dyn_offchipload_pb.tile_col = op.tile_col
            dyn_offchipload_pb.n_byte = op.n_byte
            dyn_offchipload_pb.par_dispatch = op.par_dispatch

            dyn_offchipload_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.dyn_linear_off_chip_load.CopyFrom(dyn_offchipload_pb)
        elif isinstance(op, RandomOffChipStore):
            randomoffchipstore_pb = ops_pb2.RandomOffChipStore()

            if isinstance(op.waddr, Tuple):
                waddr_node, idx = op.waddr
                randomoffchipstore_pb.waddr_stream_idx = idx
                randomoffchipstore_pb.waddr_id = waddr_node.instance_id
            elif isinstance(op.waddr, StepOps):
                randomoffchipstore_pb.waddr_id = op.waddr.instance_id

            if isinstance(op.wdata, Tuple):
                wdata_node, idx = op.wdata
                randomoffchipstore_pb.wdata_stream_idx = idx
                randomoffchipstore_pb.wdata_id = wdata_node.instance_id
                randomoffchipstore_pb.wdata_dtype.CopyFrom(
                    to_pb_datatype(wdata_node.stream_idx(idx).stream_dtype)
                )
            elif isinstance(op.wdata, StepOps):
                randomoffchipstore_pb.wdata_id = op.wdata.instance_id
                randomoffchipstore_pb.wdata_dtype.CopyFrom(
                    to_pb_datatype(op.wdata.stream.stream_dtype)
                )

            randomoffchipstore_pb.tensor_shape_tiled.extend(list(op.tensor_shape_tiled))
            randomoffchipstore_pb.has_done_stream = op.has_done_stream

            if functional:
                file_path = f"{str(op)}.npy"
                randomoffchipstore_pb.npy_path = file_path
                np.save(file_path, op.underlying.detach().contiguous().numpy())
                print(f"Saved {str(op)} data to {file_path}")

            randomoffchipstore_pb.tile_row = op.tile_row
            randomoffchipstore_pb.tile_col = op.tile_col
            randomoffchipstore_pb.n_byte = op.n_byte
            randomoffchipstore_pb.base_addr_byte = op.base_addr_byte
            randomoffchipstore_pb.par_dispatch = op.par_dispatch
            randomoffchipstore_pb.ack_based_on_waddr = op.ack_based_on_waddr
            randomoffchipstore_pb.transposed = op.transposed

            operator.random_off_chip_store.CopyFrom(randomoffchipstore_pb)
        elif isinstance(op, BinaryMap):
            binarymap_pb = ops_pb2.BinaryMap()

            if isinstance(op.in1, Tuple):
                input_node, idx = op.in1
                binarymap_pb.stream_idx1 = idx
                binarymap_pb.input_id1 = input_node.instance_id
                binarymap_pb.dtype_a.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                binarymap_pb.input_id1 = op.in1.instance_id
                binarymap_pb.dtype_a.CopyFrom(
                    to_pb_datatype(op.in1.stream.stream_dtype)
                )

            if isinstance(op.in2, Tuple):
                input_node, idx = op.in2
                binarymap_pb.stream_idx2 = idx
                binarymap_pb.input_id2 = input_node.instance_id
                binarymap_pb.dtype_b.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                binarymap_pb.input_id2 = op.in2.instance_id
                binarymap_pb.dtype_b.CopyFrom(
                    to_pb_datatype(op.in2.stream.stream_dtype)
                )

            binarymap_pb.func.CopyFrom(to_pb_elem_to_elem_func(op.fn))

            binarymap_pb.compute_bw = op.compute_bw
            binarymap_pb.write_back_mu = op.write_back_mu

            binarymap_pb.dtype_out.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            if getattr(op, "st_from_input", None) is not None:
                binarymap_pb.st_from_input = op.st_from_input

            operator.binarymap.CopyFrom(binarymap_pb)
        elif isinstance(op, UnaryMap):
            unarymap_pb = ops_pb2.UnaryMap()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                unarymap_pb.stream_idx = idx
                unarymap_pb.input_id = input_node.instance_id
                unarymap_pb.dtype_a.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                unarymap_pb.input_id = op.input.instance_id
                unarymap_pb.dtype_a.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            unarymap_pb.func.CopyFrom(to_pb_elem_to_elem_func(op.fn))

            unarymap_pb.compute_bw = op.compute_bw
            unarymap_pb.write_back_mu = op.write_back_mu

            unarymap_pb.dtype_b.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.unarymap.CopyFrom(unarymap_pb)
        elif isinstance(op, Bufferize):
            bufferize_pb = ops_pb2.Bufferize()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                bufferize_pb.stream_idx = idx
                bufferize_pb.input_id = input_node.instance_id
            else:
                bufferize_pb.input_id = op.input.instance_id

            bufferize_pb.rank = op.rank
            # Only emit when set, so graphs that never ask for
            # passthrough serialize byte-identically to before.
            if getattr(op, "passthrough", False):
                bufferize_pb.passthrough = True
            # transparent=True keeps the stream dtype as the element type
            # itself (no Buffer wrapper), so there is no `.buff_dtype` to read.
            _bd = op.stream.stream_dtype
            _bd = getattr(_bd, "buff_dtype", _bd)
            bufferize_pb.dtype.CopyFrom(
                to_pb_datatype(_bd)
            )

            operator.bufferize.CopyFrom(bufferize_pb)
        elif isinstance(op, Streamify):
            streamify_pb = ops_pb2.Streamify()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                streamify_pb.stream_idx = idx
                streamify_pb.input_id = input_node.instance_id
            else:
                streamify_pb.input_id = op.input.instance_id

            streamify_pb.repeat_factor.extend(list(op.repeat_factor))
            streamify_pb.rank = op.rank
            streamify_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.streamify.CopyFrom(streamify_pb)
        elif isinstance(op, DynStreamify):
            dynstreamify_pb = ops_pb2.DynStreamify()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                dynstreamify_pb.input_stream_idx = idx
                dynstreamify_pb.input_id = input_node.instance_id
            else:
                dynstreamify_pb.input_id = op.input.instance_id

            if isinstance(op.ref, Tuple):
                ref_node, idx = op.ref
                dynstreamify_pb.ref_stream_idx = idx
                dynstreamify_pb.ref_id = ref_node.instance_id
                dynstreamify_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(ref_node.stream_idx(idx).stream_dtype)
                )
            else:
                dynstreamify_pb.ref_id = op.ref.instance_id
                dynstreamify_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(op.ref.stream.stream_dtype)
                )

            dynstreamify_pb.bufferized_rank = op.bufferized_rank
            dynstreamify_pb.repeat_rank = op.repeat_rank
            dynstreamify_pb.input_dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.dyn_streamify.CopyFrom(dynstreamify_pb)
        elif isinstance(op, BinaryMapAccum):
            binarymapaccum_pb = ops_pb2.BinaryMapAccum()

            if isinstance(op.in1, Tuple):
                input_node, idx = op.in1
                binarymapaccum_pb.stream_idx1 = idx
                binarymapaccum_pb.input_id1 = input_node.instance_id
                binarymapaccum_pb.dtype_a.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                binarymapaccum_pb.input_id1 = op.in1.instance_id
                binarymapaccum_pb.dtype_a.CopyFrom(
                    to_pb_datatype(op.in1.stream.stream_dtype)
                )

            if isinstance(op.in2, Tuple):
                input_node, idx = op.in2
                binarymapaccum_pb.stream_idx2 = idx
                binarymapaccum_pb.input_id2 = input_node.instance_id
            else:
                binarymapaccum_pb.input_id2 = op.in2.instance_id

            binarymapaccum_pb.func.CopyFrom(to_pb_map_accum_func(op.fn))
            binarymapaccum_pb.init_func.CopyFrom(to_pb_init_func(op.init_fn))
            binarymapaccum_pb.tile_row = op.init_fn.apply().shape[0]
            binarymapaccum_pb.tile_col = op.init_fn.apply().shape[1]
            binarymapaccum_pb.rank = op.rank
            binarymapaccum_pb.compute_bw = op.compute_bw
            binarymapaccum_pb.write_back_mu = op.write_back_mu

            binarymapaccum_pb.dtype_b.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.binarymap_accum.CopyFrom(binarymapaccum_pb)
        elif isinstance(op, Accum):
            accum_pb = ops_pb2.Accum()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                accum_pb.stream_idx = idx
                accum_pb.input_id = input_node.instance_id
                accum_pb.dtype_a.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                accum_pb.input_id = op.input.instance_id
                accum_pb.dtype_a.CopyFrom(to_pb_datatype(op.input.stream.stream_dtype))

            accum_pb.func.CopyFrom(to_pb_accum_func(op.fn))
            accum_pb.init_func.CopyFrom(to_pb_init_func(op.init_fn))

            if isinstance(op.init_fn.apply(), Tile):
                accum_row, accum_col = op.init_fn.apply().shape
            elif isinstance(op.init_fn.apply(), DynTile):
                accum_row, accum_col = 0, 0
            else:
                raise NotImplementedError()
            # accum_row, accum_col = op.init_fn.apply().shape

            accum_pb.tile_row = accum_row
            accum_pb.tile_col = accum_col
            accum_pb.rank = op.accum_rank
            accum_pb.compute_bw = op.compute_bw
            accum_pb.write_back_mu = op.write_back_mu

            accum_pb.dtype_b.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.accum.CopyFrom(accum_pb)
        elif isinstance(op, ExpandRef):
            expandref_pb = ops_pb2.ExpandRef()

            if isinstance(op._input, Tuple):
                input_node, idx = op._input
                expandref_pb.stream_idx = idx
                expandref_pb.input_id = input_node.instance_id
                expandref_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                expandref_pb.input_id = op._input.instance_id
                expandref_pb.dtype.CopyFrom(
                    to_pb_datatype(op._input.stream.stream_dtype)
                )

            if isinstance(op.ref, Tuple):
                ref_node, idx = op.ref
                expandref_pb.ref_stream_idx = idx
                expandref_pb.ref_id = ref_node.instance_id
                expandref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(ref_node.stream_idx(idx).stream_dtype)
                )
            else:
                expandref_pb.ref_id = op.ref.instance_id
                expandref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(op.ref.stream.stream_dtype)
                )

            expandref_pb.expand_rank = op.expand_rank

            operator.expand_ref.CopyFrom(expandref_pb)

        elif isinstance(op, RepeatStatic):
            repeatstatic_pb = ops_pb2.RepeatStatic()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                repeatstatic_pb.stream_idx = idx
                repeatstatic_pb.input_id = input_node.instance_id
            else:
                repeatstatic_pb.input_id = op.input.instance_id

            repeatstatic_pb.repeat_factor = op.repeat_factor
            repeatstatic_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.repeat_static.CopyFrom(repeatstatic_pb)
        elif isinstance(op, RepeatRef):
            repeatref_pb = ops_pb2.RepeatRef()

            if isinstance(op._input, Tuple):
                input_node, idx = op._input
                repeatref_pb.input_stream_idx = idx
                repeatref_pb.input_id = input_node.instance_id
                repeatref_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                repeatref_pb.input_id = op._input.instance_id
                repeatref_pb.dtype.CopyFrom(
                    to_pb_datatype(op._input.stream.stream_dtype)
                )

            if isinstance(op.ref, Tuple):
                ref_node, idx = op.ref
                repeatref_pb.ref_stream_idx = idx
                repeatref_pb.ref_id = ref_node.instance_id
                repeatref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(ref_node.stream_idx(idx).stream_dtype)
                )
            else:
                repeatref_pb.ref_id = op.ref.instance_id
                repeatref_pb.ref_dtype.CopyFrom(
                    to_pb_datatype(op.ref.stream.stream_dtype)
                )

            repeatref_pb.rank = 0 if op.trigger_rank is None else op.trigger_rank

            operator.repeat_ref.CopyFrom(repeatref_pb)
        elif isinstance(op, Broadcast):
            broadcast_pb = ops_pb2.Broadcast()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                broadcast_pb.stream_idx = idx
                broadcast_pb.input_id = input_node.instance_id
            else:
                broadcast_pb.input_id = op.input.instance_id

            broadcast_pb.num_consumers = op.num_consumers
            broadcast_pb.dtype.CopyFrom(to_pb_datatype(op.stream_idx(0).stream_dtype))

            operator.broadcast.CopyFrom(broadcast_pb)
        elif isinstance(op, FlatPartition):
            flatpartition_pb = ops_pb2.FlatPartition()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                flatpartition_pb.input_stream_idx = idx
                flatpartition_pb.input_id = input_node.instance_id
                flatpartition_pb.input_dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                flatpartition_pb.input_id = op.input.instance_id
                flatpartition_pb.input_dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            if isinstance(op.control, Tuple):
                control_node, idx = op.control
                flatpartition_pb.control_stream_idx = idx
                flatpartition_pb.control_id = control_node.instance_id
                flatpartition_pb.control_dtype.CopyFrom(
                    to_pb_datatype(control_node.stream_idx(idx).stream_dtype)
                )

            else:
                flatpartition_pb.control_id = op.control.instance_id
                flatpartition_pb.control_dtype.CopyFrom(
                    to_pb_datatype(op.control.stream.stream_dtype)
                )

            flatpartition_pb.partition_rank = op.partition_rank
            flatpartition_pb.num_consumers = op.num_consumers
            flatpartition_pb.switch_cycles.extend(list(op.switch_cycles))
            flatpartition_pb.write_back_mu = op.write_back_mu

            operator.flat_partition.CopyFrom(flatpartition_pb)
        elif isinstance(op, Parallelize):
            parallelize_pb = ops_pb2.Parallelize()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                parallelize_pb.input_stream_idx = idx
                parallelize_pb.input_id = input_node.instance_id
            else:
                parallelize_pb.input_id = op.input.instance_id

            parallelize_pb.parallelize_rank = op.parallelize_rank
            parallelize_pb.num_consumers = op.num_consumers
            parallelize_pb.switch_cycles.extend(list(op.switch_cycles))
            parallelize_pb.write_back_mu = op.write_back_mu

            parallelize_pb.input_dtype.CopyFrom(
                to_pb_datatype(op.stream_idx(0).stream_dtype)
            )

            operator.parallelize.CopyFrom(parallelize_pb)
        elif isinstance(op, FlatReassemble):
            flatreassemble_pb = ops_pb2.FlatReassemble()

            input_id_list = []
            stream_idx_list = []
            for input_stream in op._inputs:
                if isinstance(input_stream, Tuple):
                    input_node, idx = input_stream
                    input_id_list.append(input_node.instance_id)
                    stream_idx_list.append(idx)
                else:
                    input_id_list.append(input_stream.instance_id)
                    stream_idx_list.append(-1)

            flatreassemble_pb.input_id_list.extend(input_id_list)
            flatreassemble_pb.input_stream_idx_list.extend(stream_idx_list)

            if isinstance(op.control, Tuple):
                control_node, idx = op.control
                flatreassemble_pb.control_stream_idx = idx
                flatreassemble_pb.control_id = control_node.instance_id
                flatreassemble_pb.control_dtype.CopyFrom(
                    to_pb_datatype(control_node.stream_idx(idx).stream_dtype)
                )

            else:
                flatreassemble_pb.control_id = op.control.instance_id
                flatreassemble_pb.control_dtype.CopyFrom(
                    to_pb_datatype(op.control.stream.stream_dtype)
                )

            flatreassemble_pb.reassemble_rank = op.reassemble_rank
            flatreassemble_pb.switch_cycles.extend(list(op.switch_cycles))
            flatreassemble_pb.write_back_mu = op.write_back_mu
            flatreassemble_pb.input_dtype.CopyFrom(
                to_pb_datatype(op.stream.stream_dtype)
            )

            operator.flat_reassemble.CopyFrom(flatreassemble_pb)
        elif isinstance(op, StaticReassemble):
            staticreassemble_pb = ops_pb2.StaticReassemble()

            input_id_list = []
            stream_idx_list = []
            for input_stream in op._inputs:
                if isinstance(input_stream, Tuple):
                    input_node, idx = input_stream
                    input_id_list.append(input_node.instance_id)
                    stream_idx_list.append(idx)
                else:
                    input_id_list.append(input_stream.instance_id)
                    stream_idx_list.append(-1)

            staticreassemble_pb.input_id_list.extend(input_id_list)
            staticreassemble_pb.input_stream_idx_list.extend(stream_idx_list)

            staticreassemble_pb.merge_rank = op.merge_rank
            staticreassemble_pb.switch_cycles.extend(list(op.switch_cycles))
            staticreassemble_pb.write_back_mu = op.write_back_mu
            staticreassemble_pb.input_dtype.CopyFrom(
                to_pb_datatype(op.stream.stream_dtype)
            )

            operator.static_reassemble.CopyFrom(staticreassemble_pb)
        elif isinstance(op, EagerMerge):
            eagermerge_pb = ops_pb2.EagerMerge()

            input_id_list = []
            stream_idx_list = []
            for input_stream in op._inputs:
                if isinstance(input_stream, Tuple):
                    input_node, idx = input_stream
                    input_id_list.append(input_node.instance_id)
                    stream_idx_list.append(idx)
                else:
                    input_id_list.append(input_stream.instance_id)
                    stream_idx_list.append(-1)

            eagermerge_pb.input_id_list.extend(input_id_list)
            eagermerge_pb.input_stream_idx_list.extend(stream_idx_list)

            eagermerge_pb.input_rank = op.input_rank
            eagermerge_pb.dtype.CopyFrom(to_pb_datatype(op.stream_idx(0).stream_dtype))

            operator.eager_merge.CopyFrom(eagermerge_pb)
        elif isinstance(op, Promote):
            promote_pb = ops_pb2.Promote()

            promote_pb.input_id = op.input.instance_id
            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                promote_pb.stream_idx = idx
                promote_pb.input_id = input_node.instance_id
            else:
                promote_pb.input_id = op.input.instance_id

            promote_pb.promote_rank = op.promote_rank
            promote_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.promote.CopyFrom(promote_pb)
        elif isinstance(op, PromoteOuter):
            promote_outer_pb = ops_pb2.PromoteOuter()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                promote_outer_pb.stream_idx = idx
                promote_outer_pb.input_id = input_node.instance_id
            else:
                promote_outer_pb.input_id = op.input.instance_id

            promote_outer_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.promote_outer.CopyFrom(promote_outer_pb)
        elif isinstance(op, Flatten):
            flatten_pb = ops_pb2.Flatten()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                flatten_pb.stream_idx = idx
                flatten_pb.input_id = input_node.instance_id
            else:
                flatten_pb.input_id = op.input.instance_id

            flatten_pb.min_rank = op.min_rank
            flatten_pb.max_rank = op.max_rank
            flatten_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.flatten.CopyFrom(flatten_pb)
        elif isinstance(op, Reshape):
            reshape_pb = ops_pb2.Reshape()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                reshape_pb.stream_idx = idx
                reshape_pb.input_id = input_node.instance_id
            else:
                reshape_pb.input_id = op.input.instance_id

            reshape_pb.split_dim = op.reshape_rank
            reshape_pb.chunk_size = op.chunk_size
            reshape_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))
            reshape_pb.write_back_mu = op.write_back_mu
            reshape_pb.add_outer_dim = op.add_outer_dim
            reshape_pb.input_stream_rank = op.input_stream_rank

            if op.pad_fn is not None:
                reshape_pb.pad_func.CopyFrom(to_pb_init_func(op.pad_fn))
                pad_row, pad_col = op.pad_fn.apply().shape
                reshape_pb.tile_row = pad_row
                reshape_pb.tile_col = pad_col

            operator.reshape.CopyFrom(reshape_pb)
        elif isinstance(op, ReshapePadStream):
            reshape_pad_stream_pb = ops_pb2.ReshapePadStream()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                reshape_pad_stream_pb.stream_idx = idx
                reshape_pad_stream_pb.input_id = input_node.instance_id
            else:
                reshape_pad_stream_pb.input_id = op.input.instance_id

            reshape_pad_stream_pb.have_pad_stream = op.have_pad_stream
            reshape_pad_stream_pb.split_dim = op.reshape_rank
            reshape_pad_stream_pb.chunk_size = op.chunk_size
            reshape_pad_stream_pb.dtype.CopyFrom(
                to_pb_datatype(op.stream_idx(0).stream_dtype)
            )
            reshape_pad_stream_pb.write_back_mu = op.write_back_mu
            reshape_pad_stream_pb.input_stream_rank = op.input_stream_rank

            if op.pad_fn is not None:
                reshape_pad_stream_pb.pad_func.CopyFrom(to_pb_init_func(op.pad_fn))
                pad_row, pad_col = op.pad_fn.apply().shape
                reshape_pad_stream_pb.tile_row = pad_row
                reshape_pad_stream_pb.tile_col = pad_col

            operator.reshape_pad_stream.CopyFrom(reshape_pad_stream_pb)
        elif isinstance(op, RetileStreamify):
            retilestreamify_pb = ops_pb2.RetileStreamify()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                retilestreamify_pb.stream_idx = idx
                retilestreamify_pb.input_id = input_node.instance_id
            else:
                retilestreamify_pb.input_id = op.input.instance_id

            retilestreamify_pb.split_row = op.split_row
            retilestreamify_pb.filter_mask = op.filter_mask
            retilestreamify_pb.chunk = op.chunk
            retilestreamify_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.retile_streamify.CopyFrom(retilestreamify_pb)
        elif isinstance(op, FlatmapFilterRowStreamify):
            flatmap_filter_row_streamify_pb = ops_pb2.FlatmapFilterRowStreamify()

            if isinstance(op._input, Tuple):
                input_node, idx = op._input
                flatmap_filter_row_streamify_pb.stream_idx = idx
                flatmap_filter_row_streamify_pb.input_id = input_node.instance_id
            else:
                flatmap_filter_row_streamify_pb.input_id = op._input.instance_id

            if op.mask is not None:
                if isinstance(op.mask, Tuple):
                    mask_node, idx = op.mask
                    flatmap_filter_row_streamify_pb.mask_stream_idx = idx
                    flatmap_filter_row_streamify_pb.mask_id = mask_node.instance_id
                else:
                    flatmap_filter_row_streamify_pb.mask_id = op.mask.instance_id

            flatmap_filter_row_streamify_pb.dtype.CopyFrom(
                to_pb_datatype(op.stream.stream_dtype)
            )

            operator.flatmap_filter_row_streamify.CopyFrom(
                flatmap_filter_row_streamify_pb
            )
        elif isinstance(op, FlatmapCounter):
            flatmap_counter_pb = ops_pb2.FlatmapCounter()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                flatmap_counter_pb.stream_idx = idx
                flatmap_counter_pb.input_id = input_node.instance_id
            else:
                flatmap_counter_pb.input_id = op.input.instance_id

            flatmap_counter_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.flatmap_counter.CopyFrom(flatmap_counter_pb)
        elif isinstance(op, SelectGen):
            selectgen_pb = ops_pb2.SelectGen()

            selectgen_pb.is_multihot = op.is_multihot

            file_path = f"{str(op)}.npy"
            selectgen_pb.npy_path = file_path
            np.save(file_path, op.underlying.detach().contiguous().numpy())
            print(f"Saved {str(op)} data to {file_path}")

            selectgen_pb.tensor_shape_tiled.extend(list(op.underlying.shape[:-1]))
            selectgen_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            operator.select_gen.CopyFrom(selectgen_pb)
        elif isinstance(op, MetadataGen):
            metadatagen_pb = ops_pb2.MetadataGen()

            metadatagen_pb.tensor_shape_tiled.extend(list(op.underlying.shape))

            metadatagen_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            file_path = f"{str(op)}.npy"
            metadatagen_pb.npy_path = file_path
            np.save(file_path, op.underlying.detach().contiguous().numpy())
            print(f"Saved {str(op)} data to {file_path}")

            operator.metadata_gen.CopyFrom(metadatagen_pb)
        elif isinstance(op, CacheReadAddrGen):
            cachereadaddrgen_pb = ops_pb2.CacheReadAddrGen()

            if isinstance(op.idx, Tuple):
                input_node, idx = op.idx
                cachereadaddrgen_pb.idx_stream_idx = idx
                cachereadaddrgen_pb.idx_id = input_node.instance_id
            else:
                cachereadaddrgen_pb.idx_id = op.idx.instance_id

            if isinstance(op.seq_len, Tuple):
                seq_len_node, idx = op.seq_len
                cachereadaddrgen_pb.seq_len_stream_idx = idx
                cachereadaddrgen_pb.seq_len_id = seq_len_node.instance_id
            else:
                cachereadaddrgen_pb.seq_len_id = op.seq_len.instance_id

            cachereadaddrgen_pb.offset_per_idx = op.row_offset

            operator.cache_read_addr_gen.CopyFrom(cachereadaddrgen_pb)
        elif isinstance(op, FilterLastTile):
            filterlasttile_pb = ops_pb2.FilterLastTile()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                filterlasttile_pb.seq_len_stream_idx = idx
                filterlasttile_pb.seq_len_id = input_node.instance_id
            else:
                filterlasttile_pb.seq_len_id = op.input.instance_id

            operator.filter_last_tile.CopyFrom(filterlasttile_pb)
        elif isinstance(op, ExpertAddrGen):
            expertaddrgen_pb = ops_pb2.ExpertAddrGen()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                expertaddrgen_pb.input_stream_idx = idx
                expertaddrgen_pb.input_id = input_node.instance_id
            else:
                expertaddrgen_pb.input_id = op.input.instance_id

            expertaddrgen_pb.num_tile_per_expert = op.num_tile_per_expert
            expertaddrgen_pb.expert_addr_base = op.expert_addr_base
            expertaddrgen_pb.dtype.CopyFrom(
                to_pb_datatype(get_stream(op.input).stream_dtype)
            )

            operator.expert_addr_gen.CopyFrom(expertaddrgen_pb)
        elif isinstance(op, PrinterContext):
            printercontext_pb = ops_pb2.PrinterContext()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                printercontext_pb.stream_idx = idx
                printercontext_pb.input_id = input_node.instance_id
                printercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )

            else:
                printercontext_pb.input_id = op.input.instance_id
                printercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            operator.printer_context.CopyFrom(printercontext_pb)
        elif isinstance(op, PrinterContext):
            printercontext_pb = ops_pb2.PrinterContext()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                printercontext_pb.stream_idx = idx
                printercontext_pb.input_id = input_node.instance_id
                printercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )

            else:
                printercontext_pb.input_id = op.input.instance_id
                printercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            operator.printer_context.CopyFrom(printercontext_pb)
        elif isinstance(op, ConsumerContext):
            consumercontext_pb = ops_pb2.ConsumerContext()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                consumercontext_pb.stream_idx = idx
                consumercontext_pb.input_id = input_node.instance_id
                consumercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )

            else:
                consumercontext_pb.input_id = op.input.instance_id
                consumercontext_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            operator.consumer_context.CopyFrom(consumercontext_pb)
        elif isinstance(op, Scan):
            scan_pb = ops_pb2.Scan()

            if isinstance(op.in1, Tuple):
                input_node, idx = op.in1
                scan_pb.stream_idx1 = idx
                scan_pb.input_id1 = input_node.instance_id
                scan_pb.dtype_a.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                scan_pb.input_id1 = op.in1.instance_id
                scan_pb.dtype_a.CopyFrom(to_pb_datatype(op.in1.stream.stream_dtype))

            if isinstance(op.ctr, Tuple):
                ctr_node, idx = op.ctr
                scan_pb.ctr_stream_idx = idx
                scan_pb.ctr_id = ctr_node.instance_id
            else:
                scan_pb.ctr_id = op.ctr.instance_id

            if op.in2 is not None:
                if isinstance(op.in2, Tuple):
                    input_node, idx = op.in2
                    scan_pb.stream_idx2 = idx
                    scan_pb.input_id2 = input_node.instance_id
                else:
                    scan_pb.input_id2 = op.in2.instance_id

            scan_pb.func1.CopyFrom(to_pb_elem_to_elem_func(op.fn1))
            if op.fn2 is not None:
                scan_pb.func2.CopyFrom(to_pb_elem_to_elem_func(op.fn2))

            scan_pb.init_func.CopyFrom(to_pb_init_func(op.init_fn))

            if isinstance(op.init_fn.apply(), Tile):
                scan_row, scan_col = op.init_fn.apply().shape
            elif isinstance(op.init_fn.apply(), DynTile):
                scan_row, scan_col = 0, 0
            else:
                raise NotImplementedError()
            scan_pb.tile_row = scan_row
            scan_pb.tile_col = scan_col

            scan_pb.inclusive = op.inclusive
            scan_pb.compute_bw = op.compute_bw
            scan_pb.write_back_mu = op.write_back_mu
            if getattr(op, "chunk_factor", 1) > 1:
                scan_pb.chunk_factor = op.chunk_factor

            # index 0 ("next") and index 1 ("prior") share the same dtype
            # (see ops.py's Scan.__init__) -- only one needs serializing.
            scan_pb.dtype_b.CopyFrom(to_pb_datatype(op.stream_idx(0).stream_dtype))

            operator.scan.CopyFrom(scan_pb)
        elif isinstance(op, TakeLast):
            takelast_pb = ops_pb2.TakeLast()

            if isinstance(op.input, Tuple):
                input_node, idx = op.input
                takelast_pb.stream_idx = idx
                takelast_pb.input_id = input_node.instance_id
                takelast_pb.dtype.CopyFrom(
                    to_pb_datatype(input_node.stream_idx(idx).stream_dtype)
                )
            else:
                takelast_pb.input_id = op.input.instance_id
                takelast_pb.dtype.CopyFrom(
                    to_pb_datatype(op.input.stream.stream_dtype)
                )

            operator.take_last.CopyFrom(takelast_pb)
        else:
            raise ValueError(f"Unsupported operation type: {type(op)}")

        stamp_operation_parallelism(operator, op)

    serialized_data = prog_graph.SerializeToString()

    with open(protobuf_file, "wb") as f:
        f.write(serialized_data)
    print(f"Successfully wrote to {protobuf_file}")
