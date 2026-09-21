// This one tries to force a soft reconfiguration boundary by 
// using a PMU separating four meta units on each side. 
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

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_source = replicate(tagged Invalid);
  targets_source[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 };
  ReconfigurableMETA_CHAIN_3_Config meta_source = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Counter CounterConfig {output_idx: fromInteger(0), max: 64},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: targets_source,
    ready: True
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_1 = replicate(tagged Invalid);
  targets_1[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 };
  ReconfigurableMETA_CHAIN_3_Config meta_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: targets_1,
    ready: False
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_2 = replicate(tagged Invalid);
  targets_2[2] = tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 2 };
  ReconfigurableMETA_CHAIN_3_Config meta_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(1), output_idx: fromInteger(2), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: targets_2,
    ready: False
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_3 = replicate(tagged Invalid);
  targets_3[3] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 };
  ReconfigurableMETA_CHAIN_3_Config meta_3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(2), output_idx: fromInteger(3), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: targets_3,
    ready: False
  };

  // Group Configurations
  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_0 = replicate(tagged Invalid);
  targets_pmu_0[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 0 };
  targets_pmu_0[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 };
  targets_pmu_0[2] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 };
  targets_pmu_0[3] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 };
  ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
      pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, data_input_idx: fromInteger(3), rank: fromInteger(2), storage_limit: 999999, token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), accum_reduces_t_st_level: False, token_promotes_t_st_level: False },
      mu1: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
      mu2: tagged Invalid /* no meta node in group */,
      mu3: tagged Invalid /* no meta node in group */,
      cu1: tagged Invalid,
      id: StreamID{ id:0, compute_type: ComputeType_PMU },
      targets: targets_pmu_0,
      ready: False
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_4 = replicate(tagged Invalid);
  targets_4[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MU }, pid: 1 };
  ReconfigurableMETA_CHAIN_3_Config meta_4 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
    targets: targets_4,
    ready: False
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_5 = replicate(tagged Invalid);
  targets_5[2] = tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 2 };
  ReconfigurableMETA_CHAIN_3_Config meta_5 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Promote PromoteConfig {input_idx: fromInteger(1), output_idx: fromInteger(2), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:5, compute_type: ComputeType_MU },
    targets: targets_5,
    ready: False
  };

  Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_6 = replicate(tagged Invalid);
  targets_6[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 3 };
  ReconfigurableMETA_CHAIN_3_Config meta_6 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, // Tag_Promote PromoteConfig {input_idx: fromInteger(2), output_idx: fromInteger(3), rank: fromInteger(1)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:6, compute_type: ComputeType_MU },
    targets: targets_6,
    ready: False
  };

  ReconfigurableMETA_CHAIN_3_Config meta_sink = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(3)},
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:7, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
  };

  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(16))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_source);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_1);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_2);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_3);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_4);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_5);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_6);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 meta_sink);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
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
