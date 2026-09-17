package VerticalMultiChip;

// Isolated test of the VERTICAL credit-less cross-chip link (chip0 -> chip2, S>N edge).
// Mirrors OverlapMultiChip (which tested the horizontal E>W link) but crosses the south edge
// instead, so it exercises the vertical data-edge bridge and the S/N egress/ingress tiles in
// isolation -- the simplest possible vertical-link regression, easy to debug on its own before
// the full diamond.
//
//   IO (chip0) --local--> egress_S (chip0 south border) ==S>N credit-less link==>
//     ingress_N (chip2 north border, passthrough bufferize) --local--> PMU printer (chip2)
//
// Layout (GRID_N=2 => per-chip 7x8; grid CHIPS_X=2, CHIPS_Y=2):
//   chip0 (TL) abs x[0,6] y[0,7];  chip2 (BL) abs x[0,6] y[8,15].
// Edge-PMU local coords (n=2): egress S (4,7); ingress N (3,0). PMU grid 0 = local (3,2).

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

// IO (IO:0) @ (2,1) -> local egress_S (PMU:0) @ (4,7).
ReconfigurableIO_3META_Config config_io = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
        tensor_shape: shape5, out_shape: shape5, stride: stride5,
        transposed: False, file_path_id: 0, ragged: ragged5, ragged_file_path_id: 0}),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
};

// egress_S (PMU:0) @ (4,7) -> chip2 ingress_N (PMU:1) @ (3,8) [credit-less S>N vertical link].
ReconfigurablePMU_3META_COMPUTE_Config config_egS = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
};

// ingress_N (PMU:1) @ (3,8) passthrough bufferize -> local printer (PMU:2) @ (3,10).
ReconfigurablePMU_3META_COMPUTE_Config config_inN = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(10) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
};

// Printer (PMU:2) @ (3,10): final consumer.
ReconfigurablePMU_3META_COMPUTE_Config config_print = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(10) },
    order_index: 0
};

(* synthesize *)
module mkVerticalMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    encoder.writeInstruction(tagged Tag_IO_3META config_io);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_egS);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_inN);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_print);
    action encoder.close(); endaction
    action $display("VerticalMultiChip: wrote vertical cross-chip program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
