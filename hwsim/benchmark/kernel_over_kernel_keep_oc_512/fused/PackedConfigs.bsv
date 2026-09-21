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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 3, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 1, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) }
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 1, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) }
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 3, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) }
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(8, Cons(4, Nil))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_8 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 3, token_output_idx: 0, token_input_idx: 2, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_10 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_11 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 2, token_output_idx: 0, token_input_idx: 1, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(1) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_12 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 2, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(9) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_13 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 2, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(7) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_14 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(9) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(9) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_16 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 4, size: 4, is_left: True, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_17 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 3, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(7) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_18 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 3, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_19 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 1, b_output_idx: 0, c_output_idx: 2, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(7) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_20 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 3, num_weight_loads: 3, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_21 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 1, b_output_idx: 0, c_output_idx: 2, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_22 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 2, a_output_idx: 1, b_output_idx: 2, c_output_idx: 3, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_23 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 3, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_24 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 3, num_weight_loads: 2, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_25 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 3, a_output_idx: 0, b_output_idx: 2, c_output_idx: 1, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_26 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 2, c_input_idx: 1, a_output_idx: 0, b_output_idx: 1, c_output_idx: 3, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_27 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 1, b_output_idx: 0, c_output_idx: 3, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_28 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 2, a_output_idx: 1, b_output_idx: 2, c_output_idx: 0, num_weight_loads: 1, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_29 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 3, b_input_idx: 2, c_input_idx: 0, a_output_idx: 1, b_output_idx: 2, c_output_idx: 0, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_30 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 3, b_input_idx: 1, c_input_idx: 0, a_output_idx: 0, b_output_idx: 2, c_output_idx: 1, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_31 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 2, b_input_idx: 0, c_input_idx: 1, a_output_idx: 0, b_output_idx: 2, c_output_idx: 1, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_32 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 0, partial_output_idx: 0, output_idx: 3 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_33 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_34 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 0, partial_output_idx: 0, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(6) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_35 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(7) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_36 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 3, partial_input_idx: 1, partial_output_idx: 2, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_38 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 1, partial_input_idx: 2, partial_output_idx: 3, output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 3, token_output_idx: 2, token_input_idx: 2, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_42 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 0, token_output_idx: 3, token_input_idx: 3, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 2, token_input_idx: 2, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_44 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_45 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(7) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 64 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) }
 };
ReconfigurableIO_3META_Config config_48 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 3, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(1, Cons(4, Nil))), 0), transposed: False, file_path_id: 0}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(9) }
 };
ReconfigurableIO_3META_Config config_49 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(1, Cons(4, Nil))), 0), transposed: False, file_path_id: 0}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(7) }
 };
ReconfigurableIO_3META_Config config_50 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 1, pulse_in_idx: 1, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(1, Cons(4, Nil))), 0), transposed: False, file_path_id: 0}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(9) }
 };
ReconfigurableIO_3META_Config config_51 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(8, Cons(1, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(8, Cons(0, Nil))), 0), stride: vecFromListPad(Cons(8, Cons(1, Cons(4, Nil))), 0), transposed: False, file_path_id: 0}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_52 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 3, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 3, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_54 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 3, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 3, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_55 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 2, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 2, token_output_idx: 0, token_input_idx: 1, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_59 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_60 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 2, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_61 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 1, token_input_idx: 3, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 3, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_62 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 3, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 3, num_repeats: 8 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_64 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 4, size: 4, is_left: True, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_65 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 3, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_66 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_67 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 3, num_weight_loads: 4, size: 4, is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_68 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 2, num_weight_loads: 3, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_69 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 3, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_70 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_71 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 3, num_weight_loads: 3, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_72 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 2, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_73 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 0, b_output_idx: 1, c_output_idx: 3, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_74 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 0, b_input_idx: 1, c_input_idx: 3, a_output_idx: 0, b_output_idx: 1, c_output_idx: 2, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_75 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 1, b_input_idx: 0, c_input_idx: 2, a_output_idx: 1, b_output_idx: 0, c_output_idx: 2, num_weight_loads: 2, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_76 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 3, b_input_idx: 1, c_input_idx: 0, a_output_idx: 1, b_output_idx: 2, c_output_idx: 0, num_weight_loads: 1, size: 4, is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_77 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 2, b_input_idx: 1, c_input_idx: 0, a_output_idx: 1, b_output_idx: 2, c_output_idx: 0, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_78 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 3, b_input_idx: 1, c_input_idx: 0, a_output_idx: 0, b_output_idx: 2, c_output_idx: 1, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_79 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: 2, b_input_idx: 0, c_input_idx: 1, a_output_idx: 1, b_output_idx: 0, c_output_idx: 2, num_weight_loads: 1, size: 4, is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_80 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 3, partial_input_idx: 0, partial_output_idx: 0, output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_81 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_82 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 3, partial_input_idx: 0, partial_output_idx: 0, output_idx: 3 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_83 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_84 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 1, partial_output_idx: 3, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_85 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_86 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 0, partial_output_idx: 1, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_87 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 3, token_input_idx: 3, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_88 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 1, tensor_shape: vecFromListPad(Cons(8, Cons(8, Cons(0, Nil))), 0), file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_89 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 3, tensor_shape: vecFromListPad(Cons(8, Cons(8, Cons(0, Nil))), 0), file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_90 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 0, tensor_shape: vecFromListPad(Cons(8, Cons(8, Cons(0, Nil))), 0), file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_91 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 2, tensor_shape: vecFromListPad(Cons(8, Cons(8, Cons(0, Nil))), 0), file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Nil))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 92)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_48);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_49);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_50);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_51);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_52);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_54);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_55);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_59);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_60);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_61);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_62);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_64);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_65);
  2: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_66);
  3: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_67);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_68);
  5: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_69);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_70);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_71);
  8: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_72);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_73);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_74);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_75);
  12: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_76);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_77);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_78);
  15: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_79);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_80);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_81);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_82);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_83);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_84);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_85);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_86);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_87);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_88);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_89);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_90);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_91);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_8);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_10);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_11);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_12);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_13);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_14);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  12: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_16);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_17);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_18);
  15: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_19);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_20);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_21);
  2: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_22);
  3: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_23);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_24);
  5: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_25);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_26);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_27);
  8: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_28);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_29);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_30);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_31);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_32);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_33);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_34);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_35);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_36);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_38);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_42);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_44);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_45);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..92)"); $finish(0); endaction
  endseq);
endmodule
endpackage
