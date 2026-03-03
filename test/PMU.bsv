// Expected output: Printer sends 1 element of ST 0
// The current version skips the PMU and just bufferizes the intermediate result
// within the interconnect itself. Thats not always possible without deadlock.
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
(* synthesize *)
module mkPackedConfigsSmoke(Empty);
// Group Configurations
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
        output_idx: fromInteger(0), 
        tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(2), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(2), Cons(fromInteger(2), Cons(fromInteger(2), Nil)))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 

        // tensor_shape: vecFromListPad(Cons(fromInteger(128), Nil), fromInteger(0)), 
        // out_shape: vecFromListPad(Cons(fromInteger(128), Nil), fromInteger(0)), 
        // stride: vecFromListPad(Cons(fromInteger(1), Nil), fromInteger(0)), 

        // tensor_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
        // out_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
        // stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
        transposed: False, 
        file_path_id: fromInteger(0) }
        ),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, 
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }),
    ready: True
 };
Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu = replicate(tagged Invalid);
targets_pmu[2] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_IO }, pid: 2 };
targets_pmu[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2), storage_limit: fromInteger(128000) },
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(2) }, /* no meta node in group */
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: targets_pmu,
    ready: False
 };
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
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..7)"); $finish(0); endaction
  endseq);
endmodule
endpackage