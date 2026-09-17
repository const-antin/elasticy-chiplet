package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;
import TestBase::*;

// ==========================================================================
// Figure 6 Ragged-Shape Sweep — Parameterized PackedConfigs
//
// MatmulT: A[batch, ≤M, K] × B[N, K]^T → C[batch, ≤M, N]
// N = K in all sweep entries.
//
// Change these four parameters per sweep point:
//   [4,  ≤64,  64] × [64, 64]  →  BATCH=4,  MAX_M=64,  KN=64
//   [6,  ≤96,  96] × [96, 96]  →  BATCH=6,  MAX_M=96,  KN=96
//   [8,  ≤128, 32] × [32, 32]  →  BATCH=8,  MAX_M=128, KN=32
//   [12, ≤192, 32] × [32, 32]  →  BATCH=12, MAX_M=192, KN=32
// ==========================================================================

Integer pBATCH   = 8;     // batch count
Integer pMAX_M   = 128;   // max M extent (ragged dimension)
Integer pKN      = 32;    // K = N dimension
Integer pHW      = 16;    // hardware tile size

// Derived (all must be whole numbers — set pMAX_M and pKN to multiples of pHW)
Integer pM_TILES  = pMAX_M / pKN;   // M tiles per batch element
Integer pKN_TILES = pKN / pHW;      // hw tiles per logical tile dim
Integer pTOTAL_X  = pBATCH * pM_TILES;

// File-path ids
Integer pX_FILE   = 0;
Integer pW_FILE   = 3;
Integer pRAGGED_FILE = -1;  // -1 = no ragged extents file (use defaults)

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

// ========================= Group Configurations =========================

// --- config_0: x reader (ragged M dimension) ---
// Pre-downtile shape: [BATCH, M_TILES]
// After downtile tile_dims [KN_TILES, KN_TILES]:
//   out_shape = [BATCH, M_TILES, KN_TILES, KN_TILES]
//   ragged on dim 1 (M_TILES varies per batch element)
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
      output_idx: fromInteger(0),
      tensor_shape: vecFromListPad(
        Cons(fromInteger(pBATCH),
        Cons(fromInteger(pM_TILES),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(pKN_TILES), Nil)))), fromInteger(0)),
      out_shape: vecFromListPad(
        Cons(fromInteger(pBATCH),
        Cons(fromInteger(pM_TILES),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(pKN_TILES), Nil)))), fromInteger(0)),
      stride: vecFromListPad(
        Cons(fromInteger(pM_TILES * pKN_TILES * pKN_TILES),
        Cons(fromInteger(pKN_TILES * pKN_TILES),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(1), Nil)))), fromInteger(0)),
      transposed: False,
      file_path_id: fromInteger(pX_FILE),
      ragged: vecFromListPad(
        Cons(False, Cons(True, Cons(False, Cons(False, Nil)))), False),
      ragged_file_path_id: fromInteger(pRAGGED_FILE)
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Invalid,
      Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) }
 };

// --- config_1: weight reader (transposed, no ragging) ---
// Pre-downtile shape: [TOTAL_X] (repeated by downtiler formatting)
// After downtile: [TOTAL_X, KN_TILES, KN_TILES]
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
      output_idx: fromInteger(1),
      tensor_shape: vecFromListPad(
        Cons(fromInteger(pTOTAL_X),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(pKN_TILES), Nil))), fromInteger(0)),
      out_shape: vecFromListPad(
        Cons(fromInteger(pTOTAL_X),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(pKN_TILES), Nil))), fromInteger(0)),
      stride: vecFromListPad(
        Cons(fromInteger(pKN_TILES * pKN_TILES),
        Cons(fromInteger(pKN_TILES),
        Cons(fromInteger(1), Nil))), fromInteger(0)),
      transposed: True,
      file_path_id: fromInteger(pW_FILE),
      ragged: replicate(False),
      ragged_file_path_id: -1
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 },
      Cons(tagged Invalid,
      Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) }
 };

// --- config_2: output (printer / address writer) ---
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Invalid,
    mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: fromInteger(0) },
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(
      Cons(tagged Invalid,
      Cons(tagged Invalid,
      Cons(tagged Invalid,
      Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(1) }
 };

// --- config_3: PMU 0 — Bufferize(rank 1) + Broadcast + RepeatRef(rank 0) ---
Vector#(4, Maybe#(UInt#(TLog#(NUM_PORTS)))) broadcast_outputs_pmu_0 =
  cons(tagged Valid fromInteger(0),
  cons(tagged Valid fromInteger(1),
  cons(tagged Invalid,
  cons(tagged Invalid, nil))));

ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
      rank: fromInteger(1),
      data_input_idx: fromInteger(0),
      token_output_idx: fromInteger(0),
      token_input_idx: fromInteger(2),
      data_output_idx: fromInteger(2),
      storage_limit: fromInteger(999)
    }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
      input_idx: fromInteger(0),
      output_idx: broadcast_outputs_pmu_0
    }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig {
      input_data: fromInteger(3),
      input_ref: fromInteger(1),
      output_idx: fromInteger(3),
      rank: fromInteger(0)
    }),
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 },
      Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) }
 };

// --- config_4: PMU 1 — Bufferize(rank 2) + Broadcast + RepeatRef(rank 1) ---
Vector#(4, Maybe#(UInt#(TLog#(NUM_PORTS)))) broadcast_outputs_pmu_1 =
  cons(tagged Valid fromInteger(1),
  cons(tagged Valid fromInteger(2),
  cons(tagged Invalid,
  cons(tagged Invalid, nil))));

ReconfigurablePMU_3META_COMPUTE_Config config_4 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
      rank: fromInteger(2),
      data_input_idx: fromInteger(1),
      token_output_idx: fromInteger(3),
      token_input_idx: fromInteger(3),
      data_output_idx: fromInteger(1),
      storage_limit: fromInteger(999)
    }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
      input_idx: fromInteger(1),
      output_idx: broadcast_outputs_pmu_1
    }),
    mu2: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig {
      input_data: fromInteger(0),
      input_ref: fromInteger(2),
      output_idx: fromInteger(2),
      rank: fromInteger(1)
    }),
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(
      Cons(tagged Invalid,
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 },
      Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) }
 };

// --- config_6: MMU — BinaryMap + Accumulate ---
ReconfigurableMATMUL_0PRE_0POST_Config config_6 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {
      input_idx: vecFromListPad(
        Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0),
      output_idx: fromInteger(1)
    }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig {
      opc: ADD_BF16,
      rank: fromInteger(1),
      init: fromInteger(0),
      input_idx: fromInteger(1),
      output_idx: fromInteger(0)
    }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 },
      Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 },
      Cons(tagged Invalid,
      Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) }
 };

// ========================= Smoke Test =========================

(* synthesize *)
module mkPackedConfigsSmoke(Test);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(7))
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
    action $display("PackedConfigs: touched all configs (0..6)"); test_success(); endaction
  endseq);
endmodule

endpackage
