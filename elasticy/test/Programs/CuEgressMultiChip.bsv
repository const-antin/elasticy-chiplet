package CuEgressMultiChip;

// Minimal isolation of PROBLEM A: a request-driven compute unit (CU) feeding an egress that
// forwards across ONE credit-less cross-chip hop. This is the simplest topology that puts a
// ready:False CU immediately upstream of an egress -- no convergence, no second hop, no
// arithmetic that matters (bluesim ALU is a stub) -- so if it hangs at CU->egress we have
// reproduced A in isolation, and if it streams then A only manifests with the longer
// two-cross-chip-hop activation chain of the diamond.
//
//   IO(chip0) --local--> CU:NEGATE(chip0, ready:False) --local--> egress_E(chip0 east border)
//     ==E>W credit-less link==> ingress_W(chip1 west border, passthrough) --local--> printer(chip1)
//
// vs OverlapMultiChip (which works): identical except OverlapMultiChip has NO CU between the IO
// source and the egress. The only delta is the inserted request-driven CU producer, which is
// exactly the suspect for A (CU output request round-trip / response head-of-line blocking).
//
// Runs against the existing mkMultiChipSystemTest binary (only this program module recompiles).
//
// Layout (GRID_N=2 => per-chip 7x8; grid CHIPS_X=2, CHIPS_Y=2). Uses only the bottom row.
//   IO      chip0 local (2,1) -> abs (2,1)
//   CU      chip0 local (3,3) -> abs (3,3)      [interior compute tile]
//   egress  chip0 east border  -> abs (6,4)
//   ingress chip1 west border  -> abs (7,3)     [passthrough bufferize]
//   printer chip1 grid PMU 0   -> abs (10,2)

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

Vector#(8, UInt#(32)) shape5  = vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0);
Vector#(8, UInt#(32)) stride5 = vecFromListPad(Cons(8, Cons(8, Cons(8, Cons(8, Cons(8, Nil))))), 0);
Vector#(8, Bool)      ragged5 = replicate(False);

// IO (IO:0) @ (2,1) -> local CU (CU:0) @ (3,3) port 0.
ReconfigurableIO_3META_Config config_io = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
        tensor_shape: shape5, out_shape: shape5, stride: stride5,
        transposed: False, file_path_id: 0, ragged: ragged5, ragged_file_path_id: 0}),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
};

// CU NEGATE (CU:0) @ (3,3): in port 0 -> out port 0 -> local egress_E (PMU:2) @ (6,4).
// ready:False -> activated by IO's producer request; then it must request the egress and
// stream. This is the leg under test.
ReconfigurableCOMPUTE_DIRECT_Config config_cu = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 }),
    cu2: tagged Invalid, mu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 0
};

// egress_E (PMU:2) @ (6,4) all-Invalid forwarder -> chip1 ingress_W (PMU:1) @ (7,3) [E>W].
ReconfigurablePMU_3META_COMPUTE_Config config_egE = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
};

// ingress_W (PMU:1) @ (7,3) passthrough bufferize -> local printer (PMU:0) @ (10,2).
ReconfigurablePMU_3META_COMPUTE_Config config_inW = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(10), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
};

// Printer (PMU:0) @ (10,2): final consumer.
ReconfigurablePMU_3META_COMPUTE_Config config_print = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(2) },
    order_index: 0
};

(* synthesize *)
module mkCuEgressMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    encoder.writeInstruction(tagged Tag_IO_3META config_io);
    encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_cu);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_egE);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_inW);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_print);
    action encoder.close(); endaction
    action $display("CuEgressMultiChip: wrote minimal CU->egress isolation program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
