package ReconfigurableMMU;

import Vector::*;
import List::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Operation::*;                 // for MATMUL_FP32
import ReconfigurableCU::*;          // CU config/state + mkReconfigurableComputeUnit

// -----------------------------------------------------------------------------
// External sizing comes from the enclosing template (same as your compute files)
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

// -----------------------------------------------------------------------------
// Matmul config/state (mirrors how your generator emits Reconfigurable* unions)
typedef struct {
  StreamID                 id;
  Vector#(2, Int#(32))     input_idx;   // [lhs, rhs]
  Int#(32)                 output_idx;  // output fifo index
} MatmulConfig deriving (Bits, FShow);

typedef union tagged {
  MatmulConfig Tag_Matmul;
} ReconfigurableMatmulConfig deriving (Bits, FShow);

// Keep state lightweight; you can expand later (e.g., FIFO snapshots)
typedef struct {
  // reserved
} ReconfigurableMatmulState deriving (Bits, FShow);

// -----------------------------------------------------------------------------
// Unit IFACE (matches your compute unit style)
interface ReconfigurableMMUUnit_IFC;
  method ActionValue#(Maybe#(ReconfigurableMatmulState))
    configure(Tuple2#(Maybe#(ReconfigurableMatmulConfig), Maybe#(ReconfigurableMatmulState)) ns);
endinterface

// -----------------------------------------------------------------------------
// Implementation: thin wrapper over the CU that programs BinaryMap(MATMUL_FP32)
module mkReconfigurableMMUUnit#(
  // NOTE: callers pass map(qGet, stage_in[s]) and map(qPut, stage_out[s])
  Vector#(NUM_INPUTS,  GetS#(ChannelMessage)) inputs,
  Vector#(NUM_INPUTS,  Put#(ChannelMessage)) outputs
) (ReconfigurableMMUUnit_IFC);

  // Reuse the proven CU datapath; we'll just translate MatmulConfig -> BinaryMapConfig
  ReconfigurableComputeUnit_IFC cu <- mkReconfigurableComputeUnit(inputs, outputs);

  // Helper: CU cfg wrapper
  function ReconfigurableComputeUnitConfig bmCfgFromMatmul(MatmulConfig mc);
    // If your BinaryMapConfig expects a different Vector length, adjust here.
    // Using the indices directly keeps it consistent with your generator.
    let bm = BinaryMapConfig {
      opc:        MATMUL_FP32,
      id:         mc.id,
      input_idx:  mc.input_idx,     // Vector#(2, Int#(32)) -> CU’s expected vector
      output_idx: mc.output_idx
    };
    return tagged Tag_BinaryMap bm;
  endfunction

  method ActionValue#(Maybe#(ReconfigurableMatmulState))
  configure(Tuple2#(Maybe#(ReconfigurableMatmulConfig),
                    Maybe#(ReconfigurableMatmulState)) ns);

    let m_cfg  = tpl_1(ns);
    let m_s_in = tpl_2(ns);

    case (m_cfg) matches
      // Valid config -> program CU
      tagged Valid .cfg: case (cfg) matches
        tagged Tag_Matmul .mc: begin
          let cu_cfg = bmCfgFromMatmul(mc);
          // CU expects Maybe cfg/state
          let _old <- cu.configure(tuple2(tagged Valid cu_cfg, tagged Invalid));
        end
      endcase

      // No new config -> leave CU as-is
      tagged Invalid: begin
        let _ <- cu.configure(tuple2(tagged Invalid, tagged Invalid));
      end
    endcase

    // Propagate PMM state as-is (or Invalid if none)
    return m_s_in;
  endmethod

endmodule

endpackage
