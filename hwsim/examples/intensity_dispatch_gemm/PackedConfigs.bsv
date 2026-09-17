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


// Group Configurations
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(1, Cons(1, Cons(2, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(1, Cons(1, Cons(2, Nil)))), 0), stride: vecFromListPad(Cons(1, Cons(1, Cons(1, Cons(2, Nil)))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False), ragged_file_path_id: -1}),
    mu1: tagged Valid (tagged Tag_Threshold ThresholdConfig { input_idx: 0, data_output_idx: 0, pred_output_idx: 1, rank: 0, threshold: 2 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 2, token_input_idx: 2, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, self_loop_repeat: 0 }),
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 0, sel_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), hold_rank: 1, min_sel_idx: 0 }),
    mu2: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig { input_idx: 1, output_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0), num_left: 1, num_right: 1 }),
    mu3: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig { input_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0), output_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_2 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 2, token_input_idx: 2, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, self_loop_repeat: 0 }),
    mu1: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), num_left: 1, num_right: 1 }),
    mu2: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { input_idx: tagged Invalid, output_idx: 2, max: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 2, sel_idx: 3, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid), hold_rank: 1, min_sel_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), stride: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), transposed: False, file_path_id: 1, trigger_rank: 0}),
    mu1: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), num_left: 1, num_right: 1 }),
    mu2: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_6 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_7 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_8 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_9 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_10 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 0, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), stride: vecFromListPad(Cons(1, Cons(1, Cons(1, Nil))), 0), transposed: False, file_path_id: 20, trigger_rank: 0}),
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: 0, pulse_in_idx: 1, tensor_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), out_shape: vecFromListPad(Cons(1, Cons(2, Cons(2, Nil))), 0), stride: vecFromListPad(Cons(1, Cons(1, Cons(1, Nil))), 0), transposed: False, file_path_id: 21, trigger_rank: 0}),
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid,
    order_index: 0
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 13)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_4);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_6);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_7);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_8);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_9);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_10);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_11);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_12);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..13)"); $finish(0); endaction
  endseq);
endmodule
endpackage
