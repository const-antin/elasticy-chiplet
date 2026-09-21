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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(1, Cons(2, Cons(8, Nil))))), 0), out_shape: vecFromListPad(Cons(1, Cons(2, Cons(4, Cons(1, Cons(2, Cons(8, Nil)))))), 0), stride: vecFromListPad(Cons(0, Cons(16, Cons(0, Cons(16, Cons(16, Cons(1, Nil)))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(1, Cons(2, Cons(8, Nil))))), 0), out_shape: vecFromListPad(Cons(1, Cons(2, Cons(1, Cons(2, Cons(8, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(16, Cons(16, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 25, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(4, Cons(2, Cons(8, Nil))))), 0), out_shape: vecFromListPad(Cons(1, Cons(4, Cons(1, Cons(2, Cons(8, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(16, Cons(64, Cons(1, Cons(16, Nil))))), 0), transposed: False, file_path_id: 26, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 4, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(2, Cons(8, Nil)))), 0), out_shape: vecFromListPad(Cons(4, Cons(1, Cons(2, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(16, Cons(16, Cons(16, Cons(1, Nil)))), 0), transposed: False, file_path_id: 3, trigger_rank: 4}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(2, Cons(8, Nil)))), 0), out_shape: vecFromListPad(Cons(4, Cons(1, Cons(2, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(16, Cons(16, Cons(16, Cons(1, Nil)))), 0), transposed: False, file_path_id: 6, trigger_rank: 4}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_6 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 4, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 4, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1440 */,
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_7 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 0, input_ref: 2, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_8 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1443 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1445 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_10 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_11 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1448 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_12 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1450 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(2) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(1), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_13 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_14 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1453 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1455 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_16 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_17 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_18 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_19 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_20 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 4, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_21 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 4, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_22 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 4, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_23 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_24 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_25 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1463 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_26 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1465 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_27 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_28 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(5) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(4) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_29 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_30 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_31 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 2, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_32 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 3 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_33 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_34 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 2 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 1, input_ref: 2, output_idx: 1, rank: 2 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(3, Cons(0, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_35 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(7) } }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_36 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 1, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1479 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* missing meta cfg id 1481 */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_38 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(4) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(2) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 2, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_41 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_42 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 3, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_43 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_44 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False, passthrough: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 2, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurableCOMPUTE_DIRECT_Config config_45 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 2 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 2, tokens_from_input_1: False }),
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 2 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 0, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 4, rank: 2, promotes: True }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: True, passthrough: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_48 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_49 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 0, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 2 }),
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_50 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_51 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 0, tensor_shape: vecFromListPad(Cons(2, Cons(4, Cons(2, Cons(2, Nil)))), 0), file_path_id: 57}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_52 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 1, input_ref: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(5), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 1, input_ref: 0, output_idx: 0, rank: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(6) } }, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(3) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_54 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(7), y: fromInteger(8) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_55 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: 0, input_ref: 1, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(3), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) },
    order_index: 2
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(9) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(1) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(6), y: fromInteger(5) } }, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(6) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(8), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 59)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_11);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_12);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_13);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_14);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_16);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_18);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_19);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_21);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_22);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_6);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_7);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_8);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_10);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_17);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_20);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_23);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_24);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_25);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_26);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_27);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_28);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_29);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_30);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_52);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_31);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_32);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_33);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_34);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_35);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_54);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_36);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_38);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_42);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_55);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_41);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_43);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_44);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_45);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_48);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_49);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_50);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_51);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..59)"); $finish(0); endaction
  endseq);
endmodule
endpackage
