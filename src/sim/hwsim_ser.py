from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple
from step_py.ops import *
from step_py.utility_ops import *
from step_py.functions import accum_fn, map_fn, init_fn, map_accum_fn
from proto import datatype_pb2, func_pb2, graph_pb2, ops_pb2
from step_py.datatype import *
import numpy as np
import step_perf
import struct
from sim import (
    skip_stream_shape,
    stamp_operation_parallelism,
    to_pb_datatype,
    to_pb_dim_shape,
    to_pb_elem_to_elem_func,
    to_pb_accum_func,
    to_pb_init_func,
    to_pb_map_accum_func,
)


@dataclass
class HWSimConfig:
    """
    * `select_gen_hex_len`: If max number of branches is 128, the select_gen_hex_len should be 128 // 4
    (This is because we are treating the selection as a bitvector (base=2), and storing it as a hex string (base=16).
        As hex string has 4 bits per character and a bitvector has 1 bit per element, we divide by 4.)
    """

    hw_tile_size: int
    hex_file_dim_max: int
    select_gen_hex_len: int
    metadata_gen_hex_len: int


def tile_data(
    data: torch.tensor, tile_row_size: int, tile_col_size: int
) -> torch.tensor:

    underlying_shape = data.shape
    tiled_data = data.reshape(
        underlying_shape[:-2]
        + (underlying_shape[-2] // tile_row_size, tile_row_size)
        + (underlying_shape[-1] // tile_col_size, tile_col_size)
    )
    num_dims = tiled_data.ndim
    perm = list(range(num_dims - 4)) + [
        num_dims - 4,
        num_dims - 2,
        num_dims - 3,
        num_dims - 1,
    ]
    tiled_data_perm = tiled_data.permute(*perm)
    return tiled_data_perm


# pylint: disable=no-member
def serialize(
    graph: MultiDiGraph,
    protobuf_file: str,
    functional: bool,
    hwsim_config: Optional[HWSimConfig],
):
    prog_graph = graph_pb2.ProgramGraph()  # pylint: disable=no-member
    prog_graph.name = ""

    for op_node in graph.nodes(data=True):
        operator = prog_graph.operators.add()
        if isinstance(op_node, Tuple):
            op, _ = op_node
        else:
            op = op_node
        operator.name = str(op)
        operator.id = op.instance_id
        operator.group_id = op.group_id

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

            """
            if hwsim_config is not None:
                shape_logical_tile = op.tensor_shape_tiled

                scalr_row = (
                    shape_logical_tile[-2] + hwsim_config.hw_tile_size - 1
                ) // hwsim_config.hw_tile_size
                scalr_col = (
                    shape_logical_tile[-1] + hwsim_config.hw_tile_size - 1
                ) // hwsim_config.hw_tile_size
                shape_physical_tile = list(shape_logical_tile[:-2]) + [
                    scalr_row,
                    scalr_col,
                ]
                rank = len(shape_physical_tile)

                # write metadata into a hex file
                hex_file_path = f"{op.instance_id}_metadata.hex"
                with open(hex_file_path, "w") as hex_file:
                    # Write rank (padded to 8 hex digits)
                    hex_file.write(f"{rank:08x}\n")

                    # Write each dimension from shape_physical_tile
                    for i in range(len(shape_physical_tile)):
                        hex_file.write(f"{shape_physical_tile[i]:08x}\n")

                    # Pad remaining dimensions with zeros up to dim[8] (total 9 dimensions)
                    for i in range(
                        len(shape_physical_tile), hwsim_config.hex_file_dim_max
                    ):
                        hex_file.write("00000000\n")
                print(f"Saved shape metadata to {hex_file_path}")
            """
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

            """  
            if hwsim_config is not None:
                shape_logical_tile = op.tensor_shape_tiled

                scalr_row = (
                    shape_logical_tile[-2] + hwsim_config.hw_tile_size - 1
                ) // hwsim_config.hw_tile_size
                scalr_col = (
                    shape_logical_tile[-1] + hwsim_config.hw_tile_size - 1
                ) // hwsim_config.hw_tile_size
                shape_physical_tile = list(shape_logical_tile[:-2]) + [
                    scalr_row,
                    scalr_col,
                ]
                rank = len(shape_physical_tile)

                # Write rank and shape to .hex file
                hex_file_path = f"{op.instance_id}_metadata.hex"
                with open(hex_file_path, "w") as hex_file:
                    # Write rank (padded to 8 hex digits)
                    hex_file.write(f"{rank:08x}\n")

                    # Write each dimension from shape_physical_tile
                    for i in range(len(shape_physical_tile)):
                        hex_file.write(f"{shape_physical_tile[i]:08x}\n")

                    # Pad remaining dimensions with zeros up to dim[8] (total 9 dimensions)
                    for i in range(
                        len(shape_physical_tile), hwsim_config.hex_file_dim_max
                    ):
                        hex_file.write("00000000\n")

                print(f"Saved shape metadata to {hex_file_path}")

                # Reshape op.underlying and write each element to hex file
                data_hex_file_path = f"{op.instance_id}.hex"
                # print(f"op.underlying shape: {op.underlying.shape}")
                # print(f"logical shape: {shape_logical_tile}")
                # print(f"op tile row, col size: {op.tile_row}, {op.tile_col}")
                # print(f"physical shape: {shape_physical_tile}")

                # logical tiling
                logical_tiled_data = tile_data(op.underlying, op.tile_row, op.tile_col)
                physical_tiled_data = tile_data(
                    logical_tiled_data,
                    hwsim_config.hw_tile_size,
                    hwsim_config.hw_tile_size,
                )
                with open(data_hex_file_path, "w") as data_hex_file:
                    # Flatten the reshaped tensor and write each element
                    flattened = physical_tiled_data.flatten()
                    for elem in flattened:
                        # Convert to IEEE 754 32-bit float representation
                        hex_bytes = struct.pack(">f", float(elem)).hex()
                        data_hex_file.write(f"{hex_bytes}\n")

                print(f"Saved reshaped data to {data_hex_file_path}")
            """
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
            # print(f"PromoteOuter {op.instance_id}: {promote_outer_pb.dtype}")
            operator.promote_outer.CopyFrom(promote_outer_pb)
            # print(f"PromoteOuter {op.instance_id}: {promote_outer_pb}")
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

            retilestreamify_pb.chunk = op.chunk

            retilestreamify_pb.split_row = op.split_row
            retilestreamify_pb.filter_mask = op.filter_mask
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

            data_hex_file_path = f"{op.instance_id}.hex"
            with open(data_hex_file_path, "w") as data_hex_file:
                for row in op.underlying:
                    # Convert row to integer (treating as big-endian bitvector)
                    # print(row)
                    # print(type(row))

                    bits = "".join(str(bit.item()) for bit in row)
                    # print(f"Bits: {bits}")
                    value = int(bits, 2)

                    # Write as hex (without 0x prefix)
                    data_hex_file.write(
                        f"{value:0{hwsim_config.select_gen_hex_len}x}\n"
                    )
            print(f"Saved select gen data to {data_hex_file_path}")

            # don't need shape metadata hex file, but we'll add it
            metadata_hex_file_path = f"{op.instance_id}_metadata.hex"
            with open(metadata_hex_file_path, "w") as data_hex_file:
                shape_tiled = op.underlying.shape[:-1]  # + [1,1]
                rank = len(shape_tiled)
                data_hex_file.write(f"{rank:0{hwsim_config.metadata_gen_hex_len}x}\n")

                for dim_i in reversed(shape_tiled):
                    data_hex_file.write(
                        f"{dim_i:0{hwsim_config.metadata_gen_hex_len}x}\n"
                    )

                # Pad remaining dimensions with zeros up to dim[7] (total 8 dimensions)
                for i in range(len(shape_tiled), hwsim_config.hex_file_dim_max):
                    data_hex_file.write(f"{0:0{hwsim_config.metadata_gen_hex_len}x}\n")
            print(f"Saved select gen metadata to {metadata_hex_file_path}")

            operator.select_gen.CopyFrom(selectgen_pb)
        elif isinstance(op, MetadataGen):
            metadatagen_pb = ops_pb2.MetadataGen()

            metadatagen_pb.tensor_shape_tiled.extend(list(op.underlying.shape))

            metadatagen_pb.dtype.CopyFrom(to_pb_datatype(op.stream.stream_dtype))

            file_path = f"{str(op)}.npy"
            metadatagen_pb.npy_path = file_path
            np.save(file_path, op.underlying.detach().contiguous().numpy())
            print(f"Saved {str(op)} data to {file_path}")

            data_hex_file_path = f"{op.instance_id}.hex"
            print(f"MetadataGen underlying shape: {op.underlying.shape}")
            with open(data_hex_file_path, "w") as data_hex_file:
                for element in op.underlying:
                    # Convert element to integer and write as hex
                    value = int(element)  # converts torch.int64 into Python int
                    data_hex_file.write(
                        f"{value:0{hwsim_config.metadata_gen_hex_len}x}\n"
                    )
            print(f"Saved metadata gen data to {data_hex_file_path}")

            metadata_hex_file_path = f"{op.instance_id}_metadata.hex"
            with open(metadata_hex_file_path, "w") as data_hex_file:
                shape_tiled = op.underlying.shape  # + [1,1]
                rank = len(shape_tiled)

                data_hex_file.write(f"{rank:0{hwsim_config.metadata_gen_hex_len}x}\n")

                for dim_i in reversed(shape_tiled):
                    data_hex_file.write(
                        f"{dim_i:0{hwsim_config.metadata_gen_hex_len}x}\n"
                    )

                # Pad remaining dimensions with zeros up to dim[7] (total 8 dimensions)
                for i in range(len(shape_tiled), hwsim_config.hex_file_dim_max):
                    data_hex_file.write(f"{0:0{hwsim_config.metadata_gen_hex_len}x}\n")

            print(f"Saved metadata gen data to {metadata_hex_file_path}")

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
