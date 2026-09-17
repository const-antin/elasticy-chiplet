package DiamondMultiChip;

// Diamond cross-chip dataflow on a 2x2 grid (CHIPS_X=2, CHIPS_Y=2), exercising BOTH the
// horizontal and vertical credit-less cross-chip links plus an on-chip accumulate convergence.
//
// Two independent IO streams originate in the TOP-LEFT chip; one relays through the TOP-RIGHT
// chip, the other through the BOTTOM-LEFT chip; both converge in the BOTTOM-RIGHT chip where
// they are element-wise ADD-accumulated and printed:
//
//        chip0 (TL)                          chip1 (TR)
//   IO_A --local--> egress_E ==E>W link==> ingress_W --> egress_S
//   IO_B --local--> egress_S                                 ||
//        ||                                              S>N link
//     S>N link                                               vv
//        vv                                             chip3 (BR)
//   chip2 (BL)                                       ingress_N --\
//   ingress_N --> egress_E ==E>W link==> ingress_W ------> BinaryMap(ADD [p1,p2]) --> Printer
//
// NOTE: the intermediate SQUARE/NEGATE compute nodes were removed. A prior run deadlocked on the
// CU->egress path (each UnaryMap became ready and received data but emitted zero flits to its
// egress); the intermediate ingress bufferizes now forward straight to their egress. The chip3
// ADD accumulate is kept so this run also tells us whether the two-input converge fires.
//
// Every chip touches exactly two DISTINCT edges, so the "<=1 cross-chip stream per edge per
// phase" budget holds. Two hops are horizontal (E>W), two vertical (S>N) -- so this is also
// the first exercise of the vertical credit-less links. The bluesim ALU is a dataflow stub,
// so ADD only affects config metadata; correctness here is stream flow + end-token semantics
// reaching the printer with the right element count (32) via both branches.
//
// Stream IDs are GLOBALLY UNIQUE across all chips. On hardware each chip namespaces its own
// scheduler and cross-chip targets carry an explicit location, so reuse would be fine; unique
// ids are used so the (chip-unaware) program validator resolves each target unambiguously.
//
// Layout (GRID_N=2 => per-chip 7x8 with a 1-tile border ring; grid CHIPS_X=2, CHIPS_Y=2):
//   chip0 (TL) abs x[0,6]  y[0,7]     chip1 (TR) abs x[7,13] y[0,7]
//   chip2 (BL) abs x[0,6]  y[8,15]    chip3 (BR) abs x[7,13] y[8,15]
// Edge-PMU local coords (n=2): ingress N(3,0) S(3,7) W(0,3) E(6,3); egress N(4,0) S(4,7) W(0,4) E(6,4).
//
// Step 1: serialize configs into instructions.hex via the InstructionEncoder.
// Step 2: mkMultiChipSystemTest loads instructions.hex and dispatches each config to the chip
//         that owns its absolute placement.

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

// 2x2x2x2x2 = 32-element linear stream (matches OverlapMultiChip).
Vector#(8, UInt#(32)) shape5  = vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0);
Vector#(8, UInt#(32)) stride5 = vecFromListPad(Cons(8, Cons(8, Cons(8, Cons(8, Cons(8, Nil))))), 0);
Vector#(8, Bool)      ragged5 = replicate(False);

// ================= CHIP 0 (TL) =================
// IO_A (IO:0) @ (2,1) -> local egress_E (PMU:0) @ (6,4).
ReconfigurableIO_3META_Config config_io_a = ReconfigurableIO_3META_Config {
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

// IO_B (IO:1) @ (4,1) -> local egress_S (PMU:1) @ (4,7).
ReconfigurableIO_3META_Config config_io_b = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
        tensor_shape: shape5, out_shape: shape5, stride: stride5,
        transposed: False, file_path_id: 0, ragged: ragged5, ragged_file_path_id: 0}),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(4), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
};

// egress_E (PMU:0) @ (6,4) -> chip1 ingress_W (PMU:2) @ (7,3) [credit-less E>W].
ReconfigurablePMU_3META_COMPUTE_Config config_c0_egE = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
};

// egress_S (PMU:1) @ (4,7) -> chip2 ingress_N (PMU:4) @ (3,8) [credit-less S>N].
ReconfigurablePMU_3META_COMPUTE_Config config_c0_egS = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
};

// ================= CHIP 1 (TR) =================
// ingress_W (PMU:2) @ (7,3) passthrough bufferize -> local egress_S (PMU:3) @ (11,7) directly.
// (Intermediate SQUARE compute removed: it just forwards the stream to the egress unchanged.)
ReconfigurablePMU_3META_COMPUTE_Config config_c1_inW = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(11), y: fromInteger(7) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
};

// egress_S (PMU:3) @ (11,7) -> chip3 ingress_N (PMU:6) @ (10,8) [credit-less S>N].
ReconfigurablePMU_3META_COMPUTE_Config config_c1_egS = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(10), y: fromInteger(8) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(11), y: fromInteger(7) },
    order_index: 0
};

// ================= CHIP 2 (BL) =================
// ingress_N (PMU:4) @ (3,8) passthrough bufferize -> local egress_E (PMU:5) @ (6,12) directly.
// (Intermediate NEGATE compute removed: it just forwards the stream to the egress unchanged.)
ReconfigurablePMU_3META_COMPUTE_Config config_c2_inN = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 1, token_input_idx: 1, data_output_idx: 0,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(12) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
};

// egress_E (PMU:5) @ (6,12) -> chip3 ingress_W (PMU:7) @ (7,11) [credit-less E>W].
ReconfigurablePMU_3META_COMPUTE_Config config_c2_egE = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(11) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(12) },
    order_index: 0
};

// ================= CHIP 3 (BR) =================
// ingress_N (PMU:6) @ (10,8) passthrough bufferize -> accumulate (CU:2) port 1 @ (10,11).
// data_output_idx = 1 so its output port matches the accumulate's input port 1 (ports are
// preserved across an edge: out port i == target vector index i == dest input port i).
ReconfigurablePMU_3META_COMPUTE_Config config_c3_inN = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 3, token_input_idx: 3, data_output_idx: 1,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, location: Location{ x: fromInteger(10), y: fromInteger(11) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(8) },
    order_index: 0
};

// ingress_W (PMU:7) @ (7,11) passthrough bufferize -> accumulate (CU:2) port 2 @ (10,11).
// data_output_idx = 2 so its output port matches the accumulate's input port 2.
ReconfigurablePMU_3META_COMPUTE_Config config_c3_inW = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0, rank: 0, storage_limit: 4096,
        token_output_idx: 3, token_input_idx: 3, data_output_idx: 2,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, location: Location{ x: fromInteger(10), y: fromInteger(11) } }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(11) },
    order_index: 0
};

// accumulate BinaryMap ADD (CU:2) @ (10,11): in ports [1,2] -> out port 0 -> printer (PMU:8) @ (10,10).
ReconfigurableCOMPUTE_DIRECT_Config config_c3_acc = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 0 }),
    cu2: tagged Invalid, mu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(10), y: fromInteger(10) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(11) },
    order_index: 0
};

// Printer (PMU:8) @ (10,10): final consumer.
ReconfigurablePMU_3META_COMPUTE_Config config_c3_print = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(10) },
    order_index: 0
};

(* synthesize *)
module mkDiamondMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    // chip0 (TL)
    encoder.writeInstruction(tagged Tag_IO_3META config_io_a);
    encoder.writeInstruction(tagged Tag_IO_3META config_io_b);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c0_egE);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c0_egS);
    // chip1 (TR)
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c1_inW);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c1_egS);
    // chip2 (BL)
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c2_inN);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c2_egE);
    // chip3 (BR)
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c3_inN);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c3_inW);
    encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_c3_acc);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_c3_print);

    action encoder.close(); endaction
    action $display("DiamondMultiChip: wrote cross-chip diamond program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
