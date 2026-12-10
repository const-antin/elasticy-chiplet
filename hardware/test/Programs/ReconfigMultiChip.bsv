package ReconfigMultiChip;

// Reconfiguration test for the credit-less cross-chip path. Two streams cross the SAME gap
// (chip0 east edge -> chip1 west edge) in two sequential phases (order_index 0 then 1). The
// egress and ingress EDGE TILES are physically reused and reconfigured between phases; each
// phase routes to a DIFFERENT final printer, proving the edge tiles (and in particular the
// always-active passthrough ingress) correctly finish phase 0, reset, and re-arm for phase 1.
//
//   Phase 0 (order 0):
//     IO0 (chip0) -> egress_E (chip0) ==E>W==> ingress_W (chip1) -> printer_A (chip1 @ (10,2))
//   Phase 1 (order 1), same egress_E + ingress_W tiles, reconfigured:
//     IO1 (chip0) -> egress_E (chip0) ==E>W==> ingress_W (chip1) -> printer_B (chip1 @ (12,2))
//
// The scheduler runs all order-0 streams to completion, then reconfigures the shared tiles and
// runs the order-1 streams. Both phases use the single chip0-east egress/ingress pair, so the
// "<=1 cross-chip stream per edge PER PHASE" budget holds (one per phase).
//
// Layout (GRID_N=2 => per-chip 7x8; grid CHIPS_X=2, CHIPS_Y=2):
//   chip0 (TL) abs x[0,6] y[0,7];  chip1 (TR) abs x[7,13] y[0,7].
// Reused tiles: IO local (2,1); egress_E local (6,4) -> abs (6,4); ingress_W local (0,3) -> abs (7,3).
// Printers: grid PMU 0 local (3,2) -> abs (10,2); grid PMU 1 local (5,2) -> abs (12,2).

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

// ============================ PHASE 0 (order_index 0) ============================
// IO0 (IO:0) @ (2,1) -> egress_E (PMU:0) @ (6,4).
ReconfigurableIO_3META_Config config_io0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
        tensor_shape: shape5, out_shape: shape5, stride: stride5,
        transposed: False, file_path_id: 0, ragged: ragged5, ragged_file_path_id: 0}),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
};

// egress_E (PMU:0) @ (6,4) -> chip1 ingress_W (PMU:1) @ (7,3) [credit-less E>W].
ReconfigurablePMU_3META_COMPUTE_Config config_eg0 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
};

// ingress_W (PMU:1) @ (7,3) passthrough bufferize -> printer_A (PMU:2) @ (10,2).
ReconfigurablePMU_3META_COMPUTE_Config config_in0 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(10), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
};

// printer_A (PMU:2) @ (10,2): phase-0 consumer.
ReconfigurablePMU_3META_COMPUTE_Config config_prA = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(2) },
    order_index: 0
};

// ============================ PHASE 1 (order_index 1) ============================
// Same IO / egress_E / ingress_W tiles, reconfigured; routes to a DIFFERENT printer.
// IO1 (IO:1) @ (2,1) -> egress_E (PMU:3) @ (6,4).
ReconfigurableIO_3META_Config config_io1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
        tensor_shape: shape5, out_shape: shape5, stride: stride5,
        transposed: False, file_path_id: 0, ragged: ragged5, ragged_file_path_id: 0}),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 1
};

// egress_E (PMU:3) @ (6,4) -> chip1 ingress_W (PMU:4) @ (7,3) [same tiles, phase 1].
ReconfigurablePMU_3META_COMPUTE_Config config_eg1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 1
};

// ingress_W (PMU:4) @ (7,3) passthrough bufferize -> printer_B (PMU:5) @ (12,2) [DIFFERENT target].
ReconfigurablePMU_3META_COMPUTE_Config config_in1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(12), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 1
};

// printer_B (PMU:5) @ (12,2): phase-1 consumer (different tile than printer_A).
ReconfigurablePMU_3META_COMPUTE_Config config_prB = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(12), y: fromInteger(2) },
    order_index: 1
};

(* synthesize *)
module mkReconfigMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    // Phase 0
    encoder.writeInstruction(tagged Tag_IO_3META config_io0);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_eg0);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_in0);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_prA);
    // Phase 1
    encoder.writeInstruction(tagged Tag_IO_3META config_io1);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_eg1);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_in1);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_prB);

    action encoder.close(); endaction
    action $display("ReconfigMultiChip: wrote 2-phase reconfiguration program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
