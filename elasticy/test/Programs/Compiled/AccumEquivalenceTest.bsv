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
// Accumulation Equivalence Test
//
// Two parallel dataflow paths receive the same 384-tile AR_Linear stream
// (out_shape = [3, 4, 8, 4, 1]) and accumulate it:
//
//   Path A: IO(0) -> AccumBigTile_L1(rank=3) + scratchpad -> AccumBigTile_L2(rank=3) + scratchpad -> Printer
//   Path B: IO(1) -> PMU(rank=2, accum_rank=4) -> Printer
//
// Both should produce 12 identical output tiles (3 rows of 4 tiles).
//
// Stop token hierarchy (1 trailing extent-1 dim, matching real GEMM pattern):
//   st=1: within 4-tile row
//   st=2: end of row
//   st=3: end of K=8 row-group
//   st=4: end of N*K=32 row block
//   st=5: end of stream (end_token=1)
//
// Grid placements (GRID_N=4):
//   IO:  top row (1,0),(3,0),(5,0),(7,0); left col (0,1),(0,3),(0,5),(0,7); bottom (1,9)...(7,9)
//   CU:  (2*c+2, 2*r+2) for c,r in 0..3
//   PMU: alternating rows; q=0: (2,1),(4,1),(6,1),(8,1); q=1: (1,2),(3,2),(5,2),(7,2); ...
// ============================================================================

// Path A source: IO group 0 -> CU:0 port 3
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
        output_idx: 3,
        tensor_shape: vecFromListPad(Cons(3, Cons(4, Cons(8, Cons(4, Cons(1, Nil))))), 0),
        out_shape:    vecFromListPad(Cons(3, Cons(4, Cons(8, Cons(4, Cons(1, Nil))))), 0),
        stride:       vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Nil))))), 0),
        transposed: False,
        file_path_id: 0,
        ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False),
        ragged_file_path_id: -1
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(0) },
    order_index: 0
};

// Path B source: IO group 1 -> PMU:2 port 3
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
        output_idx: 3,
        tensor_shape: vecFromListPad(Cons(3, Cons(4, Cons(8, Cons(4, Cons(1, Nil))))), 0),
        out_shape:    vecFromListPad(Cons(3, Cons(4, Cons(8, Cons(4, Cons(1, Nil))))), 0),
        stride:       vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Nil))))), 0),
        transposed: False,
        file_path_id: 0,
        ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil))))), False),
        ragged_file_path_id: -1
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(0) },
    order_index: 0
};

// --- Path A: Two-stage AccumBigTile chain ---

// AccumBigTile L1 (rank=3): ext input port 3, scratchpad port 0, output port 2
ReconfigurableCOMPUTE_DIRECT_Config config_2 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 3, partial_input_idx: 0, partial_output_idx: 0, output_idx: 2 }),
    cu2: tagged Invalid,
    mu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
};

// Scratchpad PMU for L1 (rank=2, no accum_rank)
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(1) },
    order_index: 0
};

// AccumBigTile L2 (rank=3) + Printer: ext input port 2, scratchpad port 0, output port 1
ReconfigurableCOMPUTE_DIRECT_Config config_4 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 2, partial_input_idx: 0, partial_output_idx: 0, output_idx: 1 }),
    cu2: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(2) },
    order_index: 0
};

// Scratchpad PMU for L2 (rank=2, no accum_rank)
ReconfigurablePMU_3META_COMPUTE_Config config_5 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(1) },
    order_index: 0
};

// --- Path B: Single PMU accumulator ---

// PMU accumulator (rank=2, accum_rank=4): input port 3, output port 0
ReconfigurablePMU_3META_COMPUTE_Config config_6 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4, accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    cu1: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
};

// Printer-only CU for Path B output: receives on port 0
ReconfigurableCOMPUTE_DIRECT_Config config_7 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Invalid,
    cu2: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
};


(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  mkAutoFSM(seq
    while (idx < 8)
      action
        case (idx)
          0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
          1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
          2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_2);
          3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
          4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_4);
          5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_5);
          6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_6);
          7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_7);
          default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("AccumEquivalenceTest: wrote 8 configs to instructions.hex"); $finish(0); endaction
  endseq);
endmodule
endpackage
