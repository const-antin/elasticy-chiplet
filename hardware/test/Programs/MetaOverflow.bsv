// Has 5 meta nodes; desired to run on an architecture with 4 meta nodes

package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;
import TestBase::*;

// Should print four times. 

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
  ReconfigurableMETA_CHAIN_3_Config meta_source = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 64}, // tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 0 }),
    mu2: tagged Invalid, //Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }),
    ready: True
 };
 ReconfigurableMETA_CHAIN_3_Config promote_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: 0, output_idx: 0, rank: 0}, // tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 0 }),
    mu2: tagged Invalid, //Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 }),
    ready: False
 };
 ReconfigurableMETA_CHAIN_3_Config promote_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: 0, output_idx: 0, rank: 0}, // tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 0 }),
    mu2: tagged Invalid, //Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 0 }),
    ready: False
 };
 ReconfigurableMETA_CHAIN_3_Config promote_3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: 0, output_idx: 0, rank: 0}, // tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 0 }),
    mu2: tagged Invalid, //Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 0 }),
    ready: False
 };
 ReconfigurableMETA_CHAIN_3_Config meta_sink = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu2: tagged Invalid, // tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 16, my_id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_MU }, pid: 0 }}, // tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 0 }),
    mu3: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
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
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_source);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 promote_1);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 promote_2);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 promote_3);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_sink);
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
