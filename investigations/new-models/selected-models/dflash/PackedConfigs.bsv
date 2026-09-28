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
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 0, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 1, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(5, Cons(5, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((25 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((25 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 17, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(4, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((640 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((640 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 20, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(5, Cons(4, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((20 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((20 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 23, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(5, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((5 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((5 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 26, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(8, Cons(8, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1280 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 29, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 36, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(5, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 46, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(5, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 49, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_10 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(8, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((64 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((64 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 52, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(8, Cons(8, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1280 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 59, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(32, Cons(8, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1280 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 78, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_13 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 2}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 108, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_14 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 119, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_15 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 1}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 122, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 2}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(8, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((64 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((64 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 125, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_17 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(32, Cons(160, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1280 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 148, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_18 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 207, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_19 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 225, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_20 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 228, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_21 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 235, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_22 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 238, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_23 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 245, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_24 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 248, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_25 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 255, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_26 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(152, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 258, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_27 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Cons(152, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 273, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableIO_3META_Config config_28 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Cons(152, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 276, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 5
 };
ReconfigurableIO_3META_Config config_29 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Cons(152, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 279, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_30 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Cons(152, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((24320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((16 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 282, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_31 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 25, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_32 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 640, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_33 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 20, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_34 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_35 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_36 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_38 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 64, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 8, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: False }, parallel: tagged Valid ParallelConfig { n: 4, m: 1, rows_per_mgroup: 8, cols_per_chunk: 40, mode: Linear_To_Blocked }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_42 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 64, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 2, output_idx: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_44 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_45 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 160 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_47 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_48 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_50 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_51 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_52 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_53 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_54 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 640, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 4, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_55 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 640, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 4, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 160, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 160, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_57 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_59 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 20, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_60 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_61 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 20, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_62 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 160, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 160, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_64 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_65 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_66 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 394 */,
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_67 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_68 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_69 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_70 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_71 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_72 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_73 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 40, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_74 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_75 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 1, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_76 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_77 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_78 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_79 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_80 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)))), tagged Invalid), par_factor: 4, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), 1) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 40, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_81 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_82 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(8, Cons(5, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 67, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_83 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_84 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_85 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_86 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_87 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_88 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_89 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_90 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_91 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_92 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 5, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_93 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_94 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_95 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 5, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 5, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_96 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_97 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 64, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_98 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 5, num_rows: 8, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_99 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_100 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_101 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_102 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(8, Cons(5, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((320 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((40 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 65, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_103 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_104 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 490 */,
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_105 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_106 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 40, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_107 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_108 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_109 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 5, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_110 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(32, Cons(1, Cons(8, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((256 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((8 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 135, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_111 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_112 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_113 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 5, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 5, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_114 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 5, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_115 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_116 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 16, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 2, output_idx: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_117 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_118 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 5, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_119 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_120 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_121 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: MAX_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_122 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: MAX_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_123 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_124 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_125 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: SUB_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_126 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: SUB_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_127 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_128 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_129 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_130 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid /* no compute node in group */,
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_131 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_132 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_133 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_134 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 5 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_135 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 5 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 1, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_137 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_138 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_139 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_140 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_141 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_142 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 8, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_143 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 10, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_144 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 10, size_hint: 160, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_145 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_146 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 5, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 5, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 1 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_147 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 202, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_148 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(32, Cons(1, Cons(5, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((5 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((5 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 200, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_149 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_150 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_151 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_152 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 575 */,
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_153 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_154 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_155 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_156 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_157 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 160 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_158 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_159 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 218, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_160 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_161 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid /* no IO node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_162 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_163 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_164 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_165 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_166 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_167 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 1, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 1, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_168 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 2, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_169 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Invalid /* no mmu node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_170 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_171 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_172 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_173 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_174 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_175 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_176 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 160, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 152, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_177 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 2, output_idx: 1, rank: 2 }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_178 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_179 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_180 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_181 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_182 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_183 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_184 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 3 }, location: Location{ x: fromInteger(7), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_185 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_186 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_187 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_188 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_189 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_190 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_191 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_192 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_193 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_194 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_195 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_196 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 3, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 0, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_197 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 152, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_198 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 152, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_199 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 152, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurableMATMUL_2BUF_1BUF_Config config_200 = ReconfigurableMATMUL_2BUF_1BUF_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 5, size_hint: 152, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 160, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    pmu2: tagged Invalid /* no pmu node in group */,
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 0, output_idx: 0 }),
    pmu3: tagged Invalid /* no pmu node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_201 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_202 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(0) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 4
 };
ReconfigurableIO_3META_Config config_203 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 288, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) },
    order_index: 5
 };
ReconfigurableIO_3META_Config config_204 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(1, Cons(160, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((160 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 292, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_205 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_206 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_207 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_208 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_209 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_210 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_211 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_212 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_213 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_214 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_215 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_216 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_217 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_218 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_219 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_220 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_221 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 15, data_input_idx: 0, token_output_idx: 0 /* internal PMU token loop; no physical port */, token_input_idx: 0 /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 0, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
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
    while (idx < 222)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_45);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_47);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_50);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_57);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_66);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_67);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_205);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_8);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_9);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_10);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_11);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_31);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_32);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_33);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_34);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_35);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_36);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_38);
  12: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_51);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_54);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_55);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_59);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_60);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_61);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_68);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_70);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_71);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_74);
  6: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_75);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_76);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_77);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_78);
  10: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_79);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_81);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_82);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_84);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_88);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_91);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_93);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_97);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_99);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_102);
  4: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_103);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_206);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_207);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_208);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_209);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_12);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_13);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_14);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_15);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_16);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_42);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_48);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_53);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_62);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_64);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_65);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_69);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_72);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_73);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_80);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_83);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_86);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_87);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_89);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_90);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_94);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_96);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_100);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_101);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_104);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_105);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_107);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_108);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_110);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_111);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_210);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_211);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_212);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_213);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_17);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_52);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_85);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_92);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_95);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_98);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_106);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_109);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_112);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_113);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_114);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_115);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_116);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_117);
  1: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_118);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_119);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_120);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_121);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_122);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_123);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_124);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_125);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_126);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_127);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_128);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_129);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_130);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_131);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_132);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_133);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_134);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_135);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_137);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_138);
  6: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_139);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_140);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_141);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_142);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_143);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_144);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_145);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_146);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_147);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_148);
  default: noAction;
  endcase
  9: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_214);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_18);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_149);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_150);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_151);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_152);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_153);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_155);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_157);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_158);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_159);
  11: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_160);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_215);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_216);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_19);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_20);
  default: noAction;
  endcase
  10: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_21);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_22);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_23);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_24);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_25);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_26);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_44);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_154);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_161);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_162);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_163);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_164);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_165);
  13: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_166);
  14: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_167);
  15: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_168);
  default: noAction;
  endcase
  11: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_169);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_170);
  2: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_171);
  3: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_172);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_173);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_174);
  6: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_175);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_176);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_177);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_178);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_179);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_180);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_181);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_182);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_183);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_184);
  default: noAction;
  endcase
  12: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_185);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_186);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_187);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_188);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_189);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_190);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_191);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_192);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_193);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_194);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_195);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_196);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_217);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_218);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_219);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_220);
  default: noAction;
  endcase
  13: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_221);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_27);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_28);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_29);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_30);
  5: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_156);
  6: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_197);
  7: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_198);
  8: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_199);
  9: encoder.writeInstruction(tagged Tag_MATMUL_2BUF_1BUF config_200);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_201);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_202);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_203);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_204);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..222)"); $finish(0); endaction
  endseq);
endmodule
endpackage
