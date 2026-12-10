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
ReconfigurableIO_3META_Config reader = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
        output_idx: fromInteger(0), 
        tensor_shape: vecFromListPad(Cons(fromInteger(32), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(32), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(8), Nil)))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), 
        transposed: False, 
        file_path_id: fromInteger(0), ragged: replicate(False) }
        ),
    mu1: tagged Invalid, // Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, 
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }),
    placement: tagged Invalid,
    ready: True
 };

Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_0 = replicate(tagged Invalid);
targets_pmu_0[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 };
targets_pmu_0[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False},
    mu1: tagged Invalid, // Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: targets_pmu_0,
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) }
 };
 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_1 = replicate(tagged Invalid);
targets_pmu_1[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 };
targets_pmu_1[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_2 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False},
    mu1: tagged Invalid, // Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: targets_pmu_1,
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) }
 };
 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_2 = replicate(tagged Invalid);
targets_pmu_2[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 };
targets_pmu_2[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False},
    mu1: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: targets_pmu_2,
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) }
 };
 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_3 = replicate(tagged Invalid);
targets_pmu_3[0] = tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 };
targets_pmu_3[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False},
    mu1: tagged Invalid, // tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: targets_pmu_3,
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) }
 };
 Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets_pmu_4 = replicate(tagged Invalid);
targets_pmu_4[1] = tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 };
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2), storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False},
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}, // Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 128, my_id: GlobalPortID {sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0}} /* no meta node in group */,,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: targets_pmu_4,
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) }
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
  0: encoder.writeInstruction(tagged Tag_IO_3META reader);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_5);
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