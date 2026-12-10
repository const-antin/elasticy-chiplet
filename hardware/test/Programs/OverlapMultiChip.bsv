package OverlapMultiChip;

// Cross-chip variant of the Overlap program (IO AR_Linear -> PMU Printer), demonstrating
// the full credit-less cross-chip streaming pattern with a dedicated egress + ingress pair:
//
//   IO(chip0) --local--> EGRESS(chip0 east border) ==credit-less link==> INGRESS(chip1 west
//   border, passthrough bufferize) --local--> PMU printer(chip1 interior)
//
// Key properties (see CrossChipCompilerRequirements.md):
//   - The SOURCE targets a LOCAL, always-ready egress on its own chip, so its readiness
//     handshake resolves immediately with no cross-chip round trip.
//   - The EGRESS is a lean single-meta-node forwarder (all stages Invalid) that drains onto
//     the credit-less link. The cross-chip data hop is credit-exempt (VCInterconnect skips
//     credits for off-chip targets/sources), so no credit crosses the boundary.
//   - The INGRESS is an ordinary edge PMU configured as a passthrough bufferize (ready:True),
//     so it is scheduled immediately, absorbs the stream into its unbounded spill hierarchy,
//     and forwards to the final printer as fast as the printer accepts.
//
// Step 1 of the two-step flow: this module serializes the configs into instructions.hex via
// the InstructionEncoder. Step 2 (mkMultiChipSystemTest in src/System/MultiChipSystem.bsv)
// loads instructions.hex and dispatches each config to the chip that owns its placement.
//
// Layout (GRID_N=2 => per-chip 7x8 with a 1-tile border ring; grid is CHIPS_X=2, CHIPS_Y=2):
//   This program uses only the BOTTOM row (chips 0 and 1); chips 2 and 3 stay idle and
//   report finished immediately. chip 0 covers absolute x in [0,6], chip 1 covers x in [7,13].
//   IO      abs (1..) -> chip 0 : local (2,1)  [IO tile 0]
//   EGRESS  abs (6,4) -> chip 0 : east-border egress PMU (local (6,4))
//   INGRESS abs (7,3) -> chip 1 : west-border ingress PMU (local (0,3)); passthrough bufferize
//   PMU     abs (10,2)-> chip 1 : interior grid PMU 0 (local (3,2)); final consumer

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

// Producer: IO AR_Linear on chip 0 (local (2,1)), targeting the LOCAL EGRESS at absolute
// (6,4) (StreamID id:2 PMU). Because the egress is on the same chip and always-ready, the
// source's handshake stays entirely local -- no cross-chip round trip.
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
    tensor_shape: vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0),
    out_shape: vecFromListPad(Cons(2, Cons(2, Cons(2, Cons(2, Cons(2, Nil))))), 0),
    stride: vecFromListPad(Cons(8, Cons(8, Cons(8, Cons(8, Cons(8, Nil))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False), ragged_file_path_id: 0}),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(6), y: fromInteger(4) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };

// Egress: lean forwarder PMU on chip 0's east border at absolute (6,4), StreamID id:2 PMU.
// All stages Invalid => it forwards received data straight to its target. Its target is the
// INGRESS on chip 1 at absolute (7,3); the data leaves chip 0 onto the credit-less link.
// ready:True so it comes online immediately and the source never waits on it.
ReconfigurablePMU_3META_COMPUTE_Config config_egress = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(7), y: fromInteger(3) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };

// Ingress bufferize: PMU on chip 1's west border at absolute (7,3), StreamID id:1 PMU.
// Configured as a passthrough bufferize (pmu1); meta (mu1..mu3) and compute (cu1) are Invalid
// so they pass data straight through to the group output. ready:True => scheduled
// immediately; it absorbs the cross-chip stream and forwards to the final PMU printer at
// absolute (10,2) (StreamID id:0) as fast as the printer accepts.
ReconfigurablePMU_3META_COMPUTE_Config config_ingress = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        data_input_idx: 0,
        rank: 0,
        storage_limit: 4096,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 0,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False,
        passthrough: True
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(10), y: fromInteger(2) } }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };

// Consumer: PMU Printer on chip 1 at absolute (10,2) (interior grid PMU 0), StreamID id:0.
// Waits for the ingress bufferize's request.
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0}),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Nil, tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(10), y: fromInteger(2) },
    order_index: 0
 };

(* synthesize *)
module mkOverlapMultiChipSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    encoder.writeInstruction(tagged Tag_IO_3META config_0);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_egress);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_ingress);
    encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
    action encoder.close(); endaction
    action $display("OverlapMultiChip: wrote cross-chip program to instructions.hex"); $finish(0); endaction
  endseq);
endmodule

endpackage
