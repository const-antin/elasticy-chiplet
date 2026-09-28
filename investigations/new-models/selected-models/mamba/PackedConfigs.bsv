package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;
function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
  provisos (Bits#(t, _));

  function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
    Vector#(n, t) out;
    if (i >= valueOf(n)) begin
      out = acc;
    end else begin
      case (lst) matches
        tagged Nil: begin
          out = acc;
        end
        default: begin
          let h    = List::head(lst);
          let rest = List::tail(lst);
          Vector#(n, t) tmp = acc;
          tmp[i] = h;
          out = fill(i + 1, rest, tmp);
        end
      endcase
    end
    return out;
  endfunction

  return fill(0, xs, replicate(pad));
endfunction


// Group Configurations
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 0, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 8, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 38, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 40, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 42, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 44, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 55, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 57, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 59, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1152 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 61, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_10 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 82, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 86, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 90, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_13 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 94, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_14 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 98, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 1, output_idx: 1, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_15 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 102, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 105, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_17 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 108, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_18 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 172, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_19 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(3, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((288 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((288 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 174, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_20 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((288 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((288 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 178, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_21 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 182, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_22 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 208, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_23 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 210, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_24 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 212, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_25 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(16, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 253, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_26 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 259, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_27 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 1, value: fromInteger(16), count: 24 }),
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 2, max: 24 }),
    mu2: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 2, ctr_max_input_idx: 1, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 24, index_output_idx: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_28 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 272, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_29 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 2, value: fromInteger(16), count: 24 }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 24, index_output_idx: tagged Invalid }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_30 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 285, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_31 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 1, value: fromInteger(16), count: 24 }),
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 2, max: 24 }),
    mu2: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 3, max: 24 }),
    mu3: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 3, ctr_max_input_idx: 1, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 24, index_output_idx: tagged Invalid }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_32 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(24, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 298, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_33 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 1, value: fromInteger(16), count: 24 }),
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 2, max: 24 }),
    mu2: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 2, ctr_max_input_idx: 1, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 24, index_output_idx: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_34 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 347, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_35 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 350, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_36 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 352, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_37 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 354, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_38 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 356, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_39 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 358, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 5
 };
ReconfigurableIO_3META_Config config_40 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 360, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 5
 };
ReconfigurableIO_3META_Config config_41 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 362, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_42 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 2}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(6, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((576 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 364, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 4, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 5
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_44 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_45 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 2, output_idx: 2, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_48 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_50 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_51 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_52 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_53 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_54 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_55 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_57 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_58 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_59 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_60 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_61 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 3, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_62 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_64 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_65 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_66 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_67 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_68 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* missing meta cfg id 542 */,
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_69 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_70 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_71 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 545 */,
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_72 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_73 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 24 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_74 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 24 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_75 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_76 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_77 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 24, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_78 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 8, size_hint: 24, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 2, m: 1, rows_per_mgroup: 1, cols_per_chunk: 24, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_79 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_80 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_81 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_82 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_83 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_84 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_85 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_86 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_87 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_88 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_89 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 48, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_90 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_91 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_92 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_93 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu3: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_94 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_95 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 4, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_96 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_97 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 4, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_98 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_99 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_100 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_101 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_102 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_103 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 48, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_104 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_105 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_106 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 1, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 1, output_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 3, output_idx: 2 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 3 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_107 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_108 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 96, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_109 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_110 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 2, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(3, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_111 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_112 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_113 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 205, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_114 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_115 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_116 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_117 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_118 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_119 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_120 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_121 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_122 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 48, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_123 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_124 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_125 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_126 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_127 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_128 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_129 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_130 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_131 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 1, num_rows: 48, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_132 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_133 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_134 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 12, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_135 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_137 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_138 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_139 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_140 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_141 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_142 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_143 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_144 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_145 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_146 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_147 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_148 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_149 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_150 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_151 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_152 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_153 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_154 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_155 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_156 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_157 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_158 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_159 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_160 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_161 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_162 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 1, output_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0), output_idx: 1 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_163 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_164 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_165 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_166 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_167 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_168 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_169 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_170 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_171 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_172 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_173 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_174 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_175 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_176 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_177 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_178 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_179 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_180 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_181 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_182 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_183 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_184 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_185 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_186 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 8, num_cols: 1, num_rows: 12, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_187 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_188 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_189 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_190 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 96, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_191 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_192 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_193 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 203, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_194 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_195 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_196 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 3, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_197 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_198 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_199 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 5
 };
ReconfigurablePMU_3META_COMPUTE_Config config_200 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_201 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_202 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_203 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 3, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_204 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 3, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_205 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 3, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_206 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 2, output_idx: 2, rank: 4 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_207 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_208 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_209 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_210 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_211 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_212 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_213 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 1, output_idx: 1, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_214 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_215 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_216 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_217 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_218 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_219 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_220 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_221 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_222 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 3 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_223 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_224 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 4, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_225 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 96, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_226 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_227 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 207, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_228 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_229 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_230 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 24, split_dim: 1, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 2, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_231 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_232 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_233 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_234 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 2, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_235 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_236 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 24, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_237 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 24, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 2, output_idx: 2 }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_238 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_239 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_240 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_241 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_242 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_243 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_244 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 3 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_245 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 1, output_idx: 1, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 2, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_246 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_247 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_248 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_249 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_250 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_251 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: True, skip_stop_token_check: True }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_252 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_253 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 24, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_254 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_255 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 24, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 4, num_cols: 1, num_rows: 24, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_256 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 2, output_idx: 1 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_257 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_258 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_259 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_260 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 24, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_261 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_262 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_263 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_264 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_265 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 24, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 3 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_266 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu3: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_267 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_268 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 5
 };
ReconfigurableCOMPUTE_DIRECT_Config config_269 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_270 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_271 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_272 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_273 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_274 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_275 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_276 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 96, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_277 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_278 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_279 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(96, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((96 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 349, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_280 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_281 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_282 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_283 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_284 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_285 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_286 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_287 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_288 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 96, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 6, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_289 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_290 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_291 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_292 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_293 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 5
 };
ReconfigurableIO_3META_Config config_294 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_295 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_296 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)))), tagged Invalid), output_idx: 0, par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 5
 };
ReconfigurablePMU_3META_COMPUTE_Config config_297 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 8, num_cols: 6, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_298 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 8, size_hint: 6, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 8, m: 1, rows_per_mgroup: 1, cols_per_chunk: 6, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_299 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(48, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((48 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 384, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_300 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_301 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_302 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_303 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_304 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_305 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_306 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_307 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_308 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_309 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_310 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_311 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_312 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_313 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_314 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_315 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_316 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 2
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 317)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_8);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_9);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_50);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_62);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_66);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_67);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_68);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_69);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_70);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_71);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_72);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_73);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_74);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_75);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_76);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_77);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_78);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_79);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_80);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_81);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_82);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_83);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_84);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_85);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_86);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_87);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_88);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_89);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_90);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_91);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_92);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_93);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_94);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_95);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_96);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_97);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_98);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_99);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_100);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_101);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_102);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_300);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_301);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_302);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_10);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_11);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_12);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_13);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_14);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_15);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_16);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_17);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_48);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_51);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_52);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_53);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_54);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_55);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_58);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_59);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_60);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_103);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_104);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_105);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_110);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_111);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_112);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_115);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_116);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_117);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_118);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_119);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_120);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_121);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_122);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_123);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_124);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_125);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_126);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_128);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_129);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_130);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_131);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_132);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_133);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_303);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_304);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_305);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_57);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_106);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_134);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_135);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_137);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_138);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_139);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_140);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_141);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_142);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_143);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_144);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_145);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_146);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_147);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_148);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_149);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_150);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_151);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_152);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_153);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_154);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_155);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_156);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_157);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_158);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_159);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_160);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_161);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_162);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_163);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_164);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_165);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_166);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_167);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_168);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_169);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_170);
  10: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_171);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_172);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_173);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_174);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_175);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_176);
  default: noAction;
  endcase
  9: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_177);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_178);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_179);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_180);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_181);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_182);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_183);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_184);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_185);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_186);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_187);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_188);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_306);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_307);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_308);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_18);
  default: noAction;
  endcase
  10: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_19);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_20);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_21);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_22);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_23);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_24);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_61);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_64);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_65);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_107);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_108);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_109);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_113);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_189);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_190);
  default: noAction;
  endcase
  11: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_191);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_192);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_193);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_194);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_195);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_196);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_200);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_203);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_204);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_205);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_207);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_208);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_209);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_210);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_211);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_214);
  default: noAction;
  endcase
  12: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_215);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_216);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_217);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_218);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_219);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_220);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_221);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_222);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_223);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_224);
  10: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_225);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_226);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_227);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_309);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_310);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_311);
  default: noAction;
  endcase
  13: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_312);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_313);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_314);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_315);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_25);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_26);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_27);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_28);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_29);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_30);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_31);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_32);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_33);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_44);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_45);
  default: noAction;
  endcase
  14: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_197);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_198);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_201);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_202);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_206);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_212);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_213);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_228);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_229);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_230);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_231);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_232);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_233);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_234);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_235);
  default: noAction;
  endcase
  15: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_236);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_237);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_238);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_239);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_240);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_241);
  6: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_242);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_243);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_244);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_245);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_246);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_247);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_248);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_249);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_250);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_251);
  default: noAction;
  endcase
  16: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_252);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_253);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_254);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_255);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_256);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_257);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_258);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_259);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_260);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_261);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_262);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_263);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_264);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_265);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_266);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_267);
  default: noAction;
  endcase
  17: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_316);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_34);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_35);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_36);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_37);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_38);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_39);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_40);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_41);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_42);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_114);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_127);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_199);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_268);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_269);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_270);
  default: noAction;
  endcase
  18: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_271);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_272);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_273);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_274);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_275);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_276);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_277);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_278);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_279);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_280);
  10: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_281);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_282);
  12: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_283);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_284);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_285);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_286);
  default: noAction;
  endcase
  19: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_287);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_288);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_289);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_290);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_291);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_292);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_293);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_294);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_295);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_296);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_297);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_298);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_299);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..317)"); $finish(0); endaction
  endseq);
endmodule
endpackage
