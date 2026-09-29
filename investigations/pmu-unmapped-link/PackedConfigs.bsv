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
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((256 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 0, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 9, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(32, Cons(8, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((2048 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 13, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(8, Cons(8, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((2048 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 18, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(8, Cons(8, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((2048 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 23, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 34, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 38, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 51, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 55, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * 4), Cons((1 * 4), Nil)))))))), 0), base: 0, bits_per_beat: 32, transposed: False, file_path_id: 68, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_10 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * 4), Cons((1 * 4), Nil)))))))), 0), base: 0, bits_per_beat: 32, transposed: False, file_path_id: 69, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * 4), Cons((1 * 4), Nil)))))))), 0), base: 0, bits_per_beat: 32, transposed: False, file_path_id: 70, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(64, Cons(4, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1024 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 145, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_13 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 161, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_14 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(224, Cons(4, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1024 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 165, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_15 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(224, Cons(4, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1024 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 170, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(64, Cons(4, Cons(896, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3584 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 177, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_17 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_18 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_19 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_20 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 256 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_21 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_22 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 3 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_23 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 3, max: 32 }),
    mu2: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 3, ctr_max_input_idx: 0, feedback_input_idx: 1, output_idx: 0, init_data: unpack(truncate(16'hff7f)), init_st: 1, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Invalid }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: TO_CONST_U64, input_idx: 2, output_idx: 2, constant: 16'h0008 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_24 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_25 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_26 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_27 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_28 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_U64, input_idx: 0, output_idx: 0, constant: 16'h0008 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_U64, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_29 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_30 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_31 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_32 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_33 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    cu1: tagged Valid (tagged Tag_RowWiseAppend RowWiseAppendConfig { tensor_idx: 2, vector_idx: 1, index_idx: 0, output_idx: 0, row_rank: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_34 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    cu1: tagged Valid (tagged Tag_ColWiseAppend ColWiseAppendConfig { tensor_idx: 2, vector_idx: 3, index_idx: 0, output_idx: 0, num_cols: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_35 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_36 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65 * (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: False, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 + 0), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 86, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig { input_idx: 2, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 0, sel_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), hold_rank: 2, min_sel_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_37 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65 * (1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: False, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 + 0), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 118, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 1, rank: 0 }),
    mu2: tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig { input_idx: 1, output_idx: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_38 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65 * (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: False, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(8, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 + 0), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 101, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 0, sel_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), hold_rank: 2, min_sel_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_39 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_40 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_42 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_44 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_45 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_46 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_48 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 4, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_50 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_51 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 4, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_52 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_54 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_55 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, num_inputs: 2, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0), hold_rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 4, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_59 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 4, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_60 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 2, output_idx: 2, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 2, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_61 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_62 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 8, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_63 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_64 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_65 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_66 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_67 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_68 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, num_inputs: 2, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0), hold_rank: 2 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_69 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 1, input_ref: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 1, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_70 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_71 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_72 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: MAX_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_73 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MAX_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_74 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: SUB_BF16, input_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: True, skip_stop_token_check: True }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_75 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: SUB_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_76 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_77 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_78 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_79 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_80 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_81 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_82 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_83 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 3, max: 256 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 3, ctr_max_input_idx: 0, feedback_input_idx: 1, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 8, index_output_idx: tagged Invalid }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_84 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 8, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_85 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 3, max: 32 }),
    mu2: tagged Valid (tagged Tag_Select SelectConfig { trigger_input_idx: 3, ctr_max_input_idx: 0, feedback_input_idx: 1, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 1, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_86 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 3 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_87 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_88 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 2}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65 * (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: True, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(256, Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 99, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 3, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_89 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_90 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_91 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 1, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_92 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_93 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 64, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_94 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_95 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_96 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_97 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 256 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_98 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_99 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_100 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_101 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_102 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_103 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 224, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_104 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 224, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 256, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_105 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_106 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_107 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_108 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_109 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_110 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_111 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_112 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_113 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 896, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 64, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 896, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_114 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_115 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_116 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_117 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(256, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((256 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((256 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((256 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 184, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_118 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 2}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65 * (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: True, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(8, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(32, Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 114, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_119 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_120 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_121 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_122 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_123 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_124 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_125 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_126 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_127 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_128 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_129 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_130 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_131 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_132 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_133 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_134 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_135 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_137 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_138 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_139 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_140 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_141 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_142 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 2
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 143)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_18);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_20);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_26);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_27);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_35);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_39);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_119);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_120);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_42);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_44);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_45);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_46);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_121);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_122);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_123);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_124);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_125);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_50);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_51);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_52);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_55);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_59);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_61);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_62);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_126);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_127);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_8);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_17);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_21);
  12: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_22);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_63);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_64);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_128);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_129);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_48);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_65);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_66);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_130);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_131);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_132);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_9);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_10);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_11);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_23);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_24);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_25);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_28);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_29);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_30);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_31);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_32);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_33);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_34);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_36);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_37);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_38);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_40);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_54);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_60);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_67);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_68);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_69);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_70);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_71);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_72);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_73);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_74);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_75);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_76);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_77);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_78);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_79);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_80);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_81);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_82);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_83);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_84);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_85);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_86);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_87);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_88);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_89);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_118);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_133);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_12);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_90);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_91);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_92);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_93);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_94);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_134);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_19);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_95);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_135);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_13);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_96);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_97);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_98);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_99);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_100);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_101);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_102);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_137);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_138);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_14);
  10: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_103);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_105);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_139);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_15);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_104);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_106);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_140);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_107);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_108);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_109);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_110);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_111);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_112);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_141);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_16);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_113);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_114);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_142);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_115);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_116);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_117);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..143)"); $finish(0); endaction
  endseq);
endmodule
endpackage
