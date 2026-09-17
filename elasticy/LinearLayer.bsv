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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(0, Cons(1, Cons(2, Cons(8, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(1, Cons(1, Cons(2, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(0, Cons(16, Cons(16, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:98, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(8, Cons(1, Cons(8, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(0, Cons(8, Cons(8, Cons(1, Cons(16, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(8, Cons(1, Cons(8, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(0, Cons(8, Cons(8, Cons(1, Cons(16, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(8, Cons(1, Cons(8, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(0, Cons(8, Cons(8, Cons(1, Cons(16, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Cons(1, Cons(1, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Cons(1, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(1, Cons(1, Cons(1, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Cons(1, Cons(1, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Cons(1, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(1, Cons(1, Cons(1, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Nil))), 0), file_path_id: 1 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:123, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:125, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Nil))), 0), file_path_id: 2 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:124, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:126, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(32, Cons(1, Cons(1, Nil))), 0), file_path_id: 3 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(2, Cons(4, Cons(8, Nil))))), 0), 
    out_shape: vecFromListPad(Cons(1, Cons(1, Cons(2, Cons(4, Cons(8, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(32, Cons(1, Cons(16, Nil))))), 0), transposed: False, file_path_id: -1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_10 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_11 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_12 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:119, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:121, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_13 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:100, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_14 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_16 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_17 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_18 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_KVRead KVReadCfg{ output_idx: 0, idx_in_idx: 0, seq_len_in_idx: 1, tensor_shape: vecFromListPad(Cons(0, Cons(2, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(0, Cons(2, Cons(1, Nil))), 0), stride: vecFromListPad(Cons(0, Cons(16, Cons(1, Nil))), 0), transposed: False, file_path_id: -1, trigger_rank: 0, row_offset: 257 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableIO_3META_Config config_19 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_KVRead KVReadCfg{ output_idx: 0, idx_in_idx: 0, seq_len_in_idx: 1, tensor_shape: vecFromListPad(Cons(0, Cons(1, Cons(2, Nil))), 0), out_shape: vecFromListPad(Cons(0, Cons(1, Cons(2, Nil))), 0), stride: vecFromListPad(Cons(0, Cons(1, Cons(16, Nil))), 0), transposed: False, file_path_id: -1, trigger_rank: 0, row_offset: 257 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_20 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:101, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_21 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_22 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_23 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_24 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 620 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_25 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 622 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_26 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_27 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 625 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_28 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 627 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_29 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_30 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 630 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_31 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 632 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_32 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_33 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 8, m: 1, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_34 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 8, m: 1, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_35 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 8, m: 1, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_36 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_38 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:102, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:103, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:104, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_42 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_43 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_44 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_45 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_46 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:9, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_47 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_48 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:105, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_49 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:11, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_50 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:12, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:73, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_51 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:13, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:107, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_52 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:14, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:108, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 8, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_54 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_55 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 16, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 8, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_58 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_59 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_60 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_61 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_62 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: False, input_idx: 0, output_idx: 0 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_64 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_65 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:111, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_66 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:112, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_67 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:113, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_68 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 8, rank: 3, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: False, split_row: True, input_idx: 0, output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:114, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_69 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:89, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_70 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 744 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_71 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 746 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 4
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_72 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:90, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_73 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_74 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_75 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:23, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_76 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 749 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_77 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 751 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 3
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_78 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_79 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 2, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:38, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_80 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurableCOMPUTE_DIRECT_Config config_81 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    id: StreamID{ id:24, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:91, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_82 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:117, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_83 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 2, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_84 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_85 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 773 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_86 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 775 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_87 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:5, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:94, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_88 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 8, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Valid ParallelConfig { n: 8, m: 4, rows_per_mgroup: 2, cols_per_chunk: 4, mode: Blocked_To_Linear }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:44, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 4
 };
ReconfigurableCOMPUTE_DIRECT_Config config_89 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:118, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_90 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_91 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    id: StreamID{ id:28, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_92 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_93 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    id: StreamID{ id:30, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:96, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_94 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 2 }),
    id: StreamID{ id:31, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:97, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_95 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(2, Cons(8, Nil)))), 0), file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurableIO_3META_Config config_96 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, // Valid (tagged Tag_KVWrite KVWriteCfg{ idx_in_idx: 0, seq_len_in_idx: 1, wdata_in_idx: 2, row_offset: 257, repeat_count: 8, file_path_id: -1, base_addr_byte: 0, per_head_stride_byte: 32 }),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1} /* no meta node in group */,
    mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2} /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_97 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_KVWrite KVWriteCfg{ idx_in_idx: 0, seq_len_in_idx: 1, wdata_in_idx: 2, row_offset: 257, repeat_count: 8, file_path_id: -1, base_addr_byte: 0, per_head_stride_byte: 64 }),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1} /* no meta node in group */,
    mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2} /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_98 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_99 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:46, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:120, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:99, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:122, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_100 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig { input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 1, sel_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), hold_rank: 2, min_sel_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_101 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig { input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 1, sel_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), hold_rank: 2, min_sel_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_102 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_103 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid, // 
    mu2: tagged Invalid, // 
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:50, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_104 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid, 
    mu2: tagged Invalid, 
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_105 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid, //Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Invalid, //Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_106 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Invalid, //Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Invalid, //Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_107 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_108 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:55, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_109 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_110 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_111 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_112 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_113 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 1, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_114 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 8, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid, // Valid tagged Tag_Printer PrinterConfig { input_idx: 0 } /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:61, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_115 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 1, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_116 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 8, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_117 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 1, split_dim: 0, pad_stream: ?, pad_value: tagged Invalid }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_118 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 8, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:65, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_119 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:66, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_120 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:67, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_121 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid, 
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:68, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_122 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu2: tagged Invalid, // Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu1: tagged Invalid, // Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:69, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_123 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:70, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:106, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_124 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_ColWiseAppend ColWiseAppendConfig { tensor_idx: 1, vector_idx: 0, index_idx: 2, output_idx: 0, num_cols: 2 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:71, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_125 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:72, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_126 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:73, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_127 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
//     mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0},
//     mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1},
//     mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2},
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, num_inputs: 2, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0), hold_rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:74, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_128 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Nil), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:75, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_129 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 1, num_rows: 1, pad_value: tagged Valid 0, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:76, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_130 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 2, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 1, num_rows: 1, pad_value: tagged Valid 0, input_idx: 0, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:77, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_131 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:78, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:109, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_132 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:79, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:110, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_133 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid, // Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:80, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_134 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 5 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid, 
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:81, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_135 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }), /* no meta node in group */
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:82, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:83, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_137 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:84, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_138 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:85, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:115, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_139 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_RowWiseAppend RowWiseAppendConfig { tensor_idx: 1, vector_idx: 0, index_idx: 2, output_idx: 0, row_rank: 1 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:86, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:88, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_140 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
//     mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0}, 
//     mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1}, 
//     mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2}, 
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, num_inputs: 2, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0), hold_rank: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:87, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:116, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_141 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Nil), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:88, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_IO }, pid: 2 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_142 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 1, input_ref: 0, output_idx: 0, rank: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:89, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_143 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:90, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_144 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:91, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_145 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 0 }),
    mu3: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:92, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_146 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 8, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 16, split_dim: 2, pad_stream: ?, pad_value: tagged Invalid }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:93, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_147 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:94, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_148 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:95, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_149 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:96, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_150 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:97, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_151 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:98, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:98, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_152 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:99, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:99, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_153 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:100, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:100, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_154 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:101, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:101, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_155 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:102, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:102, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_156 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:103, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:103, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_157 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:104, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:104, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_158 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:105, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:105, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_159 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:106, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:106, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_160 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:107, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:107, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_161 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:108, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:108, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_162 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:109, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:109, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_163 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:110, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:110, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_164 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:111, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:111, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_165 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:112, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:112, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_166 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:113, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:113, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:84, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_167 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:114, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:114, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:85, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_168 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:115, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:115, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(2) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_169 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:116, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:116, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:89, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_170 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:117, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:117, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 3
 };
ReconfigurablePMU_3META_COMPUTE_Config config_171 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:118, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:118, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 4
 };
ReconfigurablePMU_3META_COMPUTE_Config config_172 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:119, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:119, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_173 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:120, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:120, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_174 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:121, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:121, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_175 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:122, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:122, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_176 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:123, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:123, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_177 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:124, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:124, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_178 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:125, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:125, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_179 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 15, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 15, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:126, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:126, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 1
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 180)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_10);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_11);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_16);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_17);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_20);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_102);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_151);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_154);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_21);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_22);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_23);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_24);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_25);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_26);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_27);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_28);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_29);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_30);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_31);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_32);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_33);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_34);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_35);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_107);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_110);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_111);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_112);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_36);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_38);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_113);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_114);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_115);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_116);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_117);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_118);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_155);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_156);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_157);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_42);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_43);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_44);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_45);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_46);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_47);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_49);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_50);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_51);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_52);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_119);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_120);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_125);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_126);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_160);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_161);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_54);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_59);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_60);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_61);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_62);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_64);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_129);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_130);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_131);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_132);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_162);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_163);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_55);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_58);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_65);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_66);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_108);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_109);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_164);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_165);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_48);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_67);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_68);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_121);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_122);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_133);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_134);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_135);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_158);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_166);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_167);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_8);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_12);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_13);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_99);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_123);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_137);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_138);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_152);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_153);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_159);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_168);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_172);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_173);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_174);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_175);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_176);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_177);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_178);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_179);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_14);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_18);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_96);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_100);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_103);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_104);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_139);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_140);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_141);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_169);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_19);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_97);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_101);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_105);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_106);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_124);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_127);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_128);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_69);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_70);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_71);
  15: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_72);
  default: noAction;
  endcase
  9: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_73);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_74);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_75);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_76);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_77);
  5: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_78);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_79);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_80);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_81);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_82);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_142);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_143);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_144);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_170);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_9);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_83);
  default: noAction;
  endcase
  10: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_84);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_85);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_86);
  3: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_87);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_88);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_145);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_146);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_147);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_89);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_98);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_171);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_90);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_91);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_92);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_93);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_94);
  default: noAction;
  endcase
  11: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_95);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_148);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_149);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_150);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..180)"); $finish(0); endaction
  endseq);
endmodule
endpackage
