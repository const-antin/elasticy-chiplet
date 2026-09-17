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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(1, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(1, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(32, Cons(0, Cons(1, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(32, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(32, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(1024, Cons(32, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(32, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(32, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(1024, Cons(32, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 5, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(1, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(1, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(32, Cons(0, Cons(1, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(0) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(32, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(32, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(1024, Cons(32, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 8, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 0, par_factor: 2, rank: 3, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 32, num_rows: 1, pad_value: tagged Invalid, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(32, Cons(32, Cons(1, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(32, Cons(32, Cons(1, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(1024, Cons(32, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 11, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_6 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 26 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_7 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 28 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_8 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 31 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_10 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 33 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_11 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_12 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 36 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_13 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 38 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_14 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 32, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 41 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_16 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 43 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_17 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_18 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_19 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_20 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 2, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(3, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_21 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 2, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(3, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: False }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_22 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(1, Cons(32, Nil)))), 0), file_path_id: 20}),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 2, num_cols: 32, num_rows: 1, pad_value: tagged Invalid, input_idx: 1, output_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 0
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 23)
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
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_6);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_7);
  8: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_8);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_10);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_11);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_12);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_13);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_14);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_16);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_17);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_18);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_19);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_20);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_21);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_22);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..23)"); $finish(0); endaction
  endseq);
endmodule
endpackage
