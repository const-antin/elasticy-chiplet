// Expected output: Printer receives 2 elements, each having ST=1 and value 0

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

 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets = replicate(tagged Invalid);
 targets[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 };
 targets[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 };
 targets[2] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 2 };

 ReconfigurableMETA_CHAIN_3_Config config_0 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: fromInteger(0), max: fromInteger(2)} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Counter CounterConfig {output_idx: fromInteger(1), max: fromInteger(3)} /* no meta node in group */,
    mu3: tagged Valid tagged Tag_Counter CounterConfig {output_idx: fromInteger(2), max: fromInteger(1)} /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: targets,
    ready: True
 };

 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_2 = replicate(tagged Invalid);
 targets_2[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 };
 targets_2[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 1 };
 ReconfigurableCOMPUTE_DIRECT_Config config_2 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid tagged Tag_Accum AccumulateConfig {opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0)},
    cu2: tagged Valid tagged Tag_Accum AccumulateConfig {opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1)},
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: targets_2,
    ready: True
 };

 ReconfigurableMETA_CHAIN_3_Config config_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Reassemble ReassembleConfig {
      input_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Invalid, Nil))), tagged Invalid), 
      sel_fifo_idx: fromInteger(0), 
      output_idx: fromInteger(0), 
      num_inputs: fromInteger(2), 
      idx_lo: fromInteger(1), 
      idx_hi: fromInteger(2), 
      partition_indices: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0)} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: True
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
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_0);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_1);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_2);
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