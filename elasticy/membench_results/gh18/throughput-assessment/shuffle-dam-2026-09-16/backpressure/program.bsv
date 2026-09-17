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

ReconfigurableIO_3META_Config io_0 = ReconfigurableIO_3META_Config {
 io1: tagged Valid tagged Tag_AR_Const AR_ConstCfg {output_idx: 0, value: 0, count: 192},
 mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
 id: StreamID {id: 0, compute_type: ComputeType_IO},
 targets: vecFromListPad(Cons(tagged Valid TargetLoc {gpid: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0}, location: Location {x: 5, y: 11}}, Nil), tagged Invalid),
 ready: True, placement: tagged Valid Location {x: 4, y: 11}, order_index: 0
};
ReconfigurableIO_3META_Config io_1 = ReconfigurableIO_3META_Config {
 io1: tagged Valid tagged Tag_AR_Const AR_ConstCfg {output_idx: 0, value: 1, count: 16},
 mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
 id: StreamID {id: 1, compute_type: ComputeType_IO},
 targets: vecFromListPad(Cons(tagged Valid TargetLoc {gpid: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 1}, location: Location {x: 5, y: 11}}, Nil), tagged Invalid),
 ready: True, placement: tagged Valid Location {x: 4, y: 8}, order_index: 0
};
ReconfigurablePMU_3META_COMPUTE_Config pmu_0 = ReconfigurablePMU_3META_COMPUTE_Config {
 pmu1: tagged Valid tagged Tag_Shuffle ShuffleConfig {data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, rank: 4, logical_rank: 2, evict_priority: tagged Valid 1},
 mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0}, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
 id: StreamID {id: 0, compute_type: ComputeType_PMU}, targets: replicate(tagged Invalid),
 ready: False, placement: tagged Valid Location {x: 5, y: 11}, order_index: 0
};
ReconfigurableIO_3META_Config io_2 = ReconfigurableIO_3META_Config {
 io1: tagged Valid tagged Tag_AR_Const AR_ConstCfg {output_idx: 0, value: 0, count: 192},
 mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
 id: StreamID {id: 2, compute_type: ComputeType_IO},
 targets: vecFromListPad(Cons(tagged Valid TargetLoc {gpid: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_PMU}, pid: 0}, location: Location {x: 5, y: 11}}, Nil), tagged Invalid),
 ready: True, placement: tagged Valid Location {x: 4, y: 11}, order_index: 1
};
ReconfigurableIO_3META_Config io_3 = ReconfigurableIO_3META_Config {
 io1: tagged Valid tagged Tag_AR_Const AR_ConstCfg {output_idx: 0, value: 1, count: 16},
 mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
 id: StreamID {id: 3, compute_type: ComputeType_IO},
 targets: vecFromListPad(Cons(tagged Valid TargetLoc {gpid: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_PMU}, pid: 1}, location: Location {x: 5, y: 11}}, Nil), tagged Invalid),
 ready: True, placement: tagged Valid Location {x: 4, y: 8}, order_index: 1
};
ReconfigurablePMU_3META_COMPUTE_Config pmu_1 = ReconfigurablePMU_3META_COMPUTE_Config {
 pmu1: tagged Valid tagged Tag_Shuffle ShuffleConfig {data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, rank: 4, logical_rank: 2, evict_priority: tagged Valid 1},
 mu1: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0}, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
 id: StreamID {id: 1, compute_type: ComputeType_PMU}, targets: replicate(tagged Invalid),
 ready: False, placement: tagged Valid Location {x: 5, y: 11}, order_index: 1
};
(* synthesize *) module mkPackedConfigsSmoke(Empty);
 InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
 mkAutoFSM(seq
encoder.writeInstruction(tagged Tag_IO_3META io_0);
encoder.writeInstruction(tagged Tag_IO_3META io_1);
encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE pmu_0);
encoder.writeInstruction(tagged Tag_IO_3META io_2);
encoder.writeInstruction(tagged Tag_IO_3META io_3);
encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE pmu_1);
 encoder.close();
 $finish(0);
 endseq);
endmodule
endpackage
