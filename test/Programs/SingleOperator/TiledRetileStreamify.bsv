// Expected output: Printer receives 6 elements. Element 3 should have ST=1, element 6 should have ST=2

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
 targets[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 };

 ReconfigurableMETA_CHAIN_3_Config config_0 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: fromInteger(0), max: fromInteger(4), my_id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_MU }, pid: 0 }} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1)} /* no meta node in group */,
    mu3: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1)} /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: targets,
    ready: True
 };

 ReconfigurableMETA_CHAIN_3_Config config_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyConfig {input_idx: fromInteger(0), output_idx: fromInteger(0), filter_mask: False, split_row: True} /* no meta node in group */,
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)} /* no meta node in group */,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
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
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_0);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_1);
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