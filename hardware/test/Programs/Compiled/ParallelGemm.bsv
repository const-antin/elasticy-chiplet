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


// Parallel GEMM: 2x2 systolic array
//
// Placement on 6x5 fabric:
//          x=0       x=1       x=2       x=3       x=4
//   y=0 | P-Table | IO:4(pr)|   --    | IO:3(B) |  --
//   y=1 | IO:2(B) | MMU:0   | PMU:2   | MMU:1   | PMU:3
//   y=2 |   --    |   MU    | CU:0    |   MU    |  CU
//   y=3 | IO:0(A) | MMU:2   | PMU:0   | MMU:3   | PMU:1
//   y=4 |   --    |   MU    |  CU     |   MU    | CU:1
//   y=5 |   --    | IO:1(A) | PMU:4   | IO:5(pr)| PMU:5
//
// Systolic grid: MMU:0(1,1)-MMU:1(3,1) / MMU:2(1,3)-MMU:3(3,3)
// Each PMU buffer 1 hop from its MMU; CU:0/CU:1 near output MMUs
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(3), 
      tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      out_shape:    vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      stride:       vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      transposed: False, file_path_id: fromInteger(0), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) }
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(1), 
    tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
    out_shape:    vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
    stride:       vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) }
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(0), 
      tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      out_shape:    vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      stride:       vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(1), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) }
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(2), 
      tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      out_shape:    vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      stride:       vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(2), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(1), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(3), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(3), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_6 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(4), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_7 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(4), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_8 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(0), b_input_idx: fromInteger(1), c_input_idx: fromInteger(2), a_output_idx: fromInteger(1), b_output_idx: fromInteger(0), c_output_idx: fromInteger(3), num_weight_loads: fromInteger(2), size: fromInteger(2), is_left: True, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_9 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(1), b_input_idx: fromInteger(0), c_input_idx: fromInteger(3), a_output_idx: fromInteger(0), b_output_idx: fromInteger(2), c_output_idx: fromInteger(1), num_weight_loads: fromInteger(2), size: fromInteger(2), is_left: False, is_top: True }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_10 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(2), b_input_idx: fromInteger(0), c_input_idx: fromInteger(1), a_output_idx: fromInteger(0), b_output_idx: fromInteger(2), c_output_idx: fromInteger(1), num_weight_loads: fromInteger(1), size: fromInteger(2), is_left: True, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_11 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_GemmNode GemmNodeConfig { a_input_idx: fromInteger(3), b_input_idx: fromInteger(2), c_input_idx: fromInteger(1), a_output_idx: fromInteger(1), b_output_idx: fromInteger(2), c_output_idx: fromInteger(0), num_weight_loads: fromInteger(1), size: fromInteger(2), is_left: False, is_top: False }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_12 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(2), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_13 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) }
 };
ReconfigurableCOMPUTE_DIRECT_Config config_14 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(1), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) }
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) }
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, // Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Cons(fromInteger(2), Nil))), fromInteger(0)), file_path_id: fromInteger(2)}),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig{input_idx: fromInteger(3)} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config config_17 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, // Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Cons(fromInteger(2), Nil))), fromInteger(0)), file_path_id: fromInteger(2)}),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig{input_idx: fromInteger(2)} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) }
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(18))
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
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_6);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_7);
  8: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_8);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_9);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_10);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_11);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_12);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_13);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_14);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_16);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_17);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..18)"); $finish(0); endaction
  endseq);
endmodule
endpackage
