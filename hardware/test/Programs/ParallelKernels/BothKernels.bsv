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
//          x=0       x=1          x=2       x=3        x=4
//   y=0 |           | IO (A)    |          | IO (D)   |     
//   y=1 | IO (B)    | MMU (AxB) | PMU (A)  | MMU (C)  | PMU (D)
//   y=2 |           | MU        | CU       | MU       | CU  
//   y=3 | IO        | MMU       | PMU (B)  | MMU      | PMU 
//   y=4 |           | MU        | CU       | MU       | CU  
//   y=5 |           | IO        | PMU (C)  | IO  (out)| PMU 
//
// Systolic grid: MMU:0(1,1)-MMU:1(3,1) / MMU:2(1,3)-MMU:3(3,3)
// Each PMU buffer 1 hop from its MMU; CU:0/CU:1 near output MMUs


// GEMM 1
ReconfigurableIO_3META_Config kernel_1_io_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(3), 
        tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        transposed: False, file_path_id: fromInteger(0), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config kernel_1_io_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
        output_idx: fromInteger(1), 
        tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        transposed: False, file_path_id: fromInteger(0), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) }
 };

 ReconfigurablePMU_3META_COMPUTE_Config kernel_1_pmu_0 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(2), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(64) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, 
      Cons(tagged Invalid, Nil
    )))), tagged Invalid),
    ready: False
 };
 ReconfigurablePMU_3META_COMPUTE_Config kernel_1_pmu_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(2), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(64) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, 
      Cons(tagged Invalid, Nil
    )))), tagged Invalid),
    ready: False
 };

ReconfigurableMATMUL_0PRE_0POST_Config kernel_1_mmu_0 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(3)}),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) }
 };

 ReconfigurablePMU_3META_COMPUTE_Config kernel_1_pmu_2 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(2), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(64) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, 
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil
    )))), tagged Invalid),
    ready: False
 };

// GEMM 2
 ReconfigurableIO_3META_Config kernel_2_io_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
        output_idx: fromInteger(1), 
        tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), 
        transposed: False, file_path_id: fromInteger(0), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) }
 };
   ReconfigurablePMU_3META_COMPUTE_Config kernel_2_pmu_0 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(2), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(64) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, 
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil
    )))), tagged Invalid),
    ready: False
 };

 ReconfigurableMATMUL_0PRE_0POST_Config kernel_1_mmu_1 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(3)}),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) }
 };

ReconfigurableIO_3META_Config kernel_2_io_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{ 
        input_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(64), Cons(fromInteger(64), Nil))), fromInteger(0)), file_path_id: fromInteger(2)}),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig{input_idx: fromInteger(2)}, /* no meta node in group */
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) }
 };


//
// Placement on 6x5 fabric:
//          x=0       x=1       x=2       x=3       x=4
//   y=0 | P-Table | IO:4(A) |   --    | IO:3( ) |   --
//   y=1 | IO:2(B) |   MMU   |   PMU   |   MMU   |  PMU
//   y=2 |   --    |   MU    |   CU    |   MU    |   CU
//   y=3 | IO:0(C) |  MMU:C  |   PMU   |   MMU   |  PMU
//   y=4 |   --    |   MU    |   CU    |   MU    |   CU
//   y=5 |   --    |   IO    |   PMU   |   IO    |  PMU
// Kernel 2
ReconfigurableIO_3META_Config kernel_3_io_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), 
    tensor_shape: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    out_shape: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    stride: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    transposed: False, 
    file_path_id: fromInteger(1), 
    ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) }
 };
ReconfigurableIO_3META_Config kernel_3_io_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(1), 
    tensor_shape: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    out_shape: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    stride: vecFromListPad(Cons(fromInteger(96), Cons(fromInteger(96), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
    transposed: False, file_path_id: fromInteger(1), ragged: replicate(False), ragged_file_path_id: -1}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) }
 };
ReconfigurableMATMUL_0PRE_0POST_Config kernel_3_mmu_0 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(3)}),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) }
 };
 ReconfigurableIO_3META_Config kernel_3_io_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(2), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 3 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(3) }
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
