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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), out_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), stride: vecFromListPad(Cons(16, Cons(64, Cons(512, Cons(16, Cons(16, Cons(1, Nil)))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))), False)}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 1, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), out_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), stride: vecFromListPad(Cons(16, Cons(64, Cons(512, Cons(16, Cons(1, Cons(16, Nil)))))), 0), transposed: True, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 3, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), out_shape: vecFromListPad(Cons(1, Cons(4, Cons(32, Cons(1, Cons(16, Cons(1, Nil)))))), 0), stride: vecFromListPad(Cons(16, Cons(64, Cons(512, Cons(16, Cons(1, Cons(16, Nil)))))), 0), transposed: True, file_path_id: 2, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 3, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(1, Cons(32, Cons(16, Cons(1, Nil)))))), 0), out_shape: vecFromListPad(Cons(1, Cons(4, Cons(1, Cons(32, Cons(16, Cons(1, Nil)))))), 0), stride: vecFromListPad(Cons(16, Cons(64, Cons(16, Cons(512, Cons(1, Cons(16, Nil)))))), 0), transposed: True, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 16 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 16 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_6 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_7 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 1, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_8 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 16 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_10 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 3, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 16 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_11 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 2 }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_12 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 1, partial_output_idx: 1, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_13 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMETA_CHAIN_3_Config config_14 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_15 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: 2, output_idx: 1, constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMETA_CHAIN_3_Config config_16 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_17 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: 0, output_idx: 2, constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_18 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: 0, output_idx: 1, constant: 16'h4000 }),
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_19 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(2, Cons(1, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: 0, output_idx: 0, constant: 16'h0000 }),
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_20 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: 0, output_idx: 0, constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 2 }),
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_21 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMETA_CHAIN_3_Config config_22 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Promote PromoteConfig { input_idx: 1, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_23 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 3, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_24 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 3, data_output_idx: 2, storage_limit: 5 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 3, num_repeats: 16 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_25 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableCOMPUTE_DIRECT_Config config_26 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 1, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_27 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_28 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 2, tensor_shape: vecFromListPad(Cons(1, Cons(4, Cons(1, Cons(16, Cons(1, Nil))))), 0), file_path_id: 4, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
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
    while (idx < 29)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_5);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_6);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_7);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_8);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_10);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_11);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_12);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_13);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_14);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_16);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_17);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_18);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_19);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_20);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_21);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_22);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_23);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_24);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_25);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_26);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_27);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_28);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..29)"); $finish(0); endaction
  endseq);
endmodule
endpackage
