package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;
import TestBase::*;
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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(0), 
      tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), 
      out_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), 
      stride: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
      transposed: False, 
      file_path_id: fromInteger(0),
      id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0 }
    }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Cons(fromInteger(8), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
      out_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(3), Cons(fromInteger(1), Cons(fromInteger(2), Cons(fromInteger(8), Nil))))), fromInteger(0)), 
      stride: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(16), Cons(fromInteger(48), Cons(fromInteger(1), Cons(fromInteger(16), Nil))))), fromInteger(0)), 
      transposed: True, file_path_id: fromInteger(3),
      id: GlobalPortID{ sid: StreamID{ id:1, compute_type: ComputeType_IO }, pid: 1 }
    }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, // Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(3), Cons(fromInteger(1), Cons(fromInteger(2), Nil)))), fromInteger(0)), file_path_id: fromInteger(6)}),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(2), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(1), num_repeats: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(2), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(2), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(1), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_6 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(1) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
(* synthesize *)
module mkPackedConfigsSmoke(Test);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(7))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_5);
  6: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_6);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..7)"); test_success(); endaction
  endseq);
endmodule
endpackage