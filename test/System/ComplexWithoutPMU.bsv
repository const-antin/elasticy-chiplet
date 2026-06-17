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

(* synthesize *)
module mkPackedConfigsSmoke(Test);


// Group Configurations
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, //Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 32} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }),
    ready: True
 };

 ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, //Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 32} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }),
    ready: True
 };

 ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, //Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 32} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }),
    ready: True
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_3 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }),
    ready: False
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_4 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }),
    ready: False
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_5 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_UnaryMap UnaryMapConfig { opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }),
    ready: False
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_7 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_UnaryMap UnaryMapConfig { opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }),
    ready: False
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_8 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_UnaryMap UnaryMapConfig { opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 0 }),
    ready: False
 };

 ReconfigurableCOMPUTE_DIRECT_Config config_9 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_UnaryMap UnaryMapConfig { opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 }, /* no compute node in group */
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 0 }),
    ready: False
 };

 ReconfigurableMETA_CHAIN_3_Config config_6 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: fromInteger(0) },
    mu2: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: fromInteger(1) } /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }),
    ready: False
 };

  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(20))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_3);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_4);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_5);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_6);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_7);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_8);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_9);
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