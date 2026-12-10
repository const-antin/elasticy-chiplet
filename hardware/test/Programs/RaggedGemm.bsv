package PackedConfigs;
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
      tensor_shape: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(2), Nil))), fromInteger(0)),
      out_shape:    vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(2), Nil))), fromInteger(0)),
      stride:       vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(8), Cons(fromInteger(2), Nil))), fromInteger(0)),
      transposed: False, 
      file_path_id: fromInteger(0),
      ragged: vecFromListPad(Cons(True, Cons(False, Cons(False, Nil))), False),
      ragged_file_path_id: -1
    }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ 
      output_idx: fromInteger(1),
      tensor_shape: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(2), Cons(fromInteger(2), Nil))), fromInteger(0)),
      out_shape:    vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(2), Cons(fromInteger(2), Nil))), fromInteger(0)),
      stride:       vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(2), Cons(fromInteger(2), Nil))), fromInteger(0)),
      transposed: True, file_path_id: fromInteger(3),
      ragged: replicate(False),
      ragged_file_path_id: -1
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, // Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(3), Cons(fromInteger(1), Cons(fromInteger(2), Nil)))), fromInteger(0)), file_path_id: fromInteger(6)}),
    mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)}, /* no meta node in group */
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };

 Vector#(4, Maybe#(UInt#(TLog#(NUM_PORTS)))) broadcast_outputs_pmu_0 = cons(tagged Valid fromInteger(0), cons(tagged Valid fromInteger(1), cons(tagged Invalid, cons(tagged Invalid, nil))));
 
 ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(2), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: broadcast_outputs_pmu_0 }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: fromInteger(3), input_ref: fromInteger(1), output_idx: fromInteger(3), rank: fromInteger(0) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(2)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, 
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil
    )))), tagged Invalid),
    ready: False
 };

 Vector#(4, Maybe#(UInt#(TLog#(NUM_PORTS)))) broadcast_outputs_pmu_1 = cons(tagged Valid fromInteger(1), cons(tagged Valid fromInteger(2), cons(tagged Invalid, cons(tagged Invalid, nil))));
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, passthrough: False, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(999), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: broadcast_outputs_pmu_1 }), // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(1)}) /* no meta node in group */,
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_data: fromInteger(0), input_ref: fromInteger(2), output_idx: fromInteger(2), rank: fromInteger(1) }),
    mu3: tagged Invalid, // Valid (tagged Tag_Printer PrinterConfig {input_idx: fromInteger(1)}), /* no meta node in group */
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, Nil )))),
      tagged Invalid
    ),
    ready: False,
    placement: tagged Invalid
 };

ReconfigurableMATMUL_0PRE_0POST_Config config_6 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(1) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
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
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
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