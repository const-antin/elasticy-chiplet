package OverlapMultiChip;

// Cross-chip variant of the Overlap program (IO AR_Linear -> PMU Printer).
// Step 1 of the two-step flow: this module serializes the configs into
// instructions.hex via the InstructionEncoder. Step 2 (mkMultiChipSystemTest in
// src/System/MultiChipSystem.bsv) loads instructions.hex and dispatches each config
// to the chip that owns its placement.
//
// Layout (GRID_N=2 => per-chip 5x6; CHIPS_X=2, CHIPS_Y=1):
//   chip 0 covers absolute x in [0,4], chip 1 covers absolute x in [5,9].
//   IO  placed at absolute (1,5) -> chip 0 (local (1,5)).
//   PMU placed at absolute (7,1) -> chip 1 (local (2,1)).
// The IO targets the PMU at absolute (7,1); its request is routed to chip 1's
// scheduler corner (5,0), and the reconfig/data flow crosses the chip boundary.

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

// Producer: IO AR_Linear on chip 0, targeting the PMU on chip 1 at absolute (7,1).
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
    tensor_shape: vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0),
    out_shape: vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0),
    stride: vecFromListPad(Cons(8, Cons(8, Cons(8, Cons(8, Cons(8, Nil))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: 0}),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(1) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };

// Consumer: PMU Printer on chip 1 at absolute (7,1). Waits for the IO's request.
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0}),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 0
 };

(* synthesize *)
module mkOverlapMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    encoder.writeInstruction(tagged Tag_IO_3META config_0);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
    action encoder.close(); endaction
    action $display("OverlapMultiChip: wrote cross-chip program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
