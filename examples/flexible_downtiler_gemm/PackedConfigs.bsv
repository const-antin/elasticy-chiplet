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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Nil), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(64), Nil), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(1), Nil), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid (tagged Tag_Threshold ThresholdConfig { input_idx: fromInteger(0), data_output_idx: fromInteger(0), pred_output_idx: fromInteger(1), rank: fromInteger(1), threshold: fromInteger(16) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Nil), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(64), Nil), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(1), Nil), fromInteger(0)), transposed: False, file_path_id: fromInteger(1)}),
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(0), sel_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), hold_rank: fromInteger(2), min_sel_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Nil), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0) }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableMETA_CHAIN_3_Config config_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(3), sel_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), hold_rank: fromInteger(2), min_sel_idx: fromInteger(0) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Nil), tagged Invalid) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_6 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_7 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_8 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_10 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(3), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_11 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_12 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(2), b_input_idx: fromInteger(0), c_input_idx: fromInteger(1), a_output_idx: fromInteger(0), b_output_idx: fromInteger(1), c_output_idx: fromInteger(3), num_weight_loads: fromInteger(2), size: fromInteger(2), is_left: True, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_13 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(0), b_input_idx: fromInteger(1), c_input_idx: fromInteger(3), a_output_idx: fromInteger(0), b_output_idx: fromInteger(2), c_output_idx: fromInteger(3), num_weight_loads: fromInteger(2), size: fromInteger(2), is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_14 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(0), b_input_idx: fromInteger(1), c_input_idx: fromInteger(2), a_output_idx: fromInteger(2), b_output_idx: fromInteger(0), c_output_idx: fromInteger(1), num_weight_loads: fromInteger(1), size: fromInteger(2), is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_15 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(0), b_input_idx: fromInteger(2), c_input_idx: fromInteger(1), a_output_idx: fromInteger(0), b_output_idx: fromInteger(1), c_output_idx: fromInteger(2), num_weight_loads: fromInteger(1), size: fromInteger(2), is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_16 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(3), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(1), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_17 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_18 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(3), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_19 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_20 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Deparallelize DeparallelizeConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(3), idx_lo: fromInteger(0), idx_hi: fromInteger(1), partition_indices: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_21 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Nil), fromInteger(0)), file_path_id: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(22))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_5);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_6);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_7);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_8);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_10);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_11);
  12: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_12);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_13);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_14);
  15: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_16);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_17);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_18);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_19);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_20);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_21);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..22)"); $finish(0); endaction
  endseq);
endmodule
endpackage
