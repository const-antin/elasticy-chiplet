package Simple;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import StmtFSM::*;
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
      tensor_shape: vecFromListPad(Cons(8, Cons(8, Cons(2, Nil))), 0),
      stride:       vecFromListPad(Cons(8, Cons(8, Cons(2, Nil))), 0),
      out_shape:    vecFromListPad(Cons(8, Cons(8, Cons(2, Nil))), 0),
      transposed: False, 
      file_path_id: fromInteger(0),
      ragged: vecFromListPad(Cons(True, Cons(False, Cons(False, Nil))), False),
      ragged_file_path_id: -1
    }),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0} /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: replicate(tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: 1, y: 0 }
 };

(* synthesize *)
module mkPackedConfigsSmoke(Test);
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
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("Simple/mkPackedConfigsSmoke: touched all configs (0..7)"); test_success(); endaction
  endseq);
endmodule
endpackage