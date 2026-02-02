package SelectGenWithPrinter;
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

// SelectGen IO Unit - generates selection data from file 0.hex
ReconfigurableIO_3META_Config config_selectgen = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { 
        output_idx: fromInteger(0), 
        tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        file_path_id: fromInteger(0) 
    }),
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: fromInteger(0) }),
    mu2: tagged Invalid, mu3: tagged Invalid, id: StreamID{ id:0, compute_type: ComputeType_IO }, targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid), ready: True };

(* synthesize *)
module mkSelectGenWithPrinter(Test);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  
  mkAutoFSM(seq
    // Configure SelectGen (ready=True, will start immediately)
    action
      encoder.writeInstruction(tagged Tag_IO_3META config_selectgen);
      $display("[%0t] Wrote SelectGen config (id=0)", $time);
      idx <= idx + 1;
    endaction
    
    // Close the instruction stream
    action 
      encoder.close(); 
      $display("[%0t] Closed instruction encoder", $time);
    endaction
    
    // Let it run for a bit
    delay(200);
    
    action 
      $display("[%0t] SelectGenWithPrinter: Wrote 2 configs to instructions.hex", $time);
      test_success();
    endaction
  endseq);
endmodule

endpackage

