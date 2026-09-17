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

// ============================================================================
// Minimal single-PMU "store one stream, then replay it" program.
//
//   IO(id 0) --data--> PMU(id 0, Bufferize self-loop repeat feeder) --data--> Printer(CU id 0)
//                       \__ self-loop token (pid 1) __/
//
// The IO generates a synthetic incrementing stream of
//     product(out_shape) = 64 * 8 * 8 * 1 = 4096 tiles
// into one rank-4 group. On-chip capacity per PMU is SETS*FRAMES_PER_SET = 1024
// tiles, so this is ~4 PMUs' worth: it overflows the feeder's on-chip and starts
// the on-chip -> neighbor -> off-chip spill chain. The feeder then replays the
// entire chain twice (repeat count = 2).
//
// This mirrors the [0,2] feeder in ParGemm4_1152 (rank-4 self-loop Bufferize
// repeat feeder, 4 active dims with innermost extent 1) but with everything else
// stripped away, so it runs in a tiny fraction of the cycles and needs no system
// recompile -- just rebuild this program package and `make b_sim`.
//
// TUNABLE: the leading out_shape/tensor_shape dim (64) sets the stream length.
//   tiles = DIM0 * 8 * 8. Borrowing is NOT distance-bounded, so if the feeder
//   keeps borrowing neighbor on-chip space and never reaches off-chip (PMU_SNAP
//   oc_tiles_w stays 0 on the feeder), bump DIM0: 64->4096t (~4 PMUs),
//   128->8192t (~8 PMUs), 256->16384t (~16 PMUs), etc.
// ============================================================================

// ---- IO source: synthetic incrementing stream into PMU id 0, data port 2 ----
ReconfigurableIO_3META_Config config_io = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
        output_idx: 2,
        tensor_shape: vecFromListPad(Cons(64, Cons(8, Cons(8, Cons(4, Nil)))), 0),
        out_shape:    vecFromListPad(Cons(64, Cons(8, Cons(8, Cons(1, Nil)))), 0),
        stride:       vecFromListPad(Cons(64, Cons(8, Cons(1, Cons(1, Nil)))), 0),
        transposed: False, file_path_id: 0,
        ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False),
        ragged_file_path_id: -1}),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid,
             Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 },
             Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 0
 };

// ---- PMU feeder: store the stream, self-loop-repeat it twice, emit to printer.
//      Modeled on ParGemm4_1152 config_9 (internally consistent self-loop). ----
ReconfigurablePMU_3META_COMPUTE_Config config_pmu = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        rank: 4, data_input_idx: 2, token_output_idx: 1, token_input_idx: 1,
        data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 2, rank: 4, promotes: True },
        parallel: tagged Invalid }),
    mu1: tagged Invalid /* self-loop repeat replaces RepeatStatic */,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
             Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU },  pid: 0 },
             Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 },
             Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
 };

// ---- Sink: printer drains the replayed data so the feeder never backpressures
//      for a missing consumer. ----
ReconfigurableCOMPUTE_DIRECT_Config config_printer = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid,
    cu2: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  mkAutoFSM(seq
    action encoder.writeInstruction(tagged Tag_IO_3META config_io);          endaction
    action encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_pmu); endaction
    action encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_printer);endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: single-PMU spill+replay loaded"); endaction
  endseq);
endmodule
endpackage
