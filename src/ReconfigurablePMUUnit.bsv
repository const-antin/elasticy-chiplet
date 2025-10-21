package ReconfigurablePMUUnit;

import Vector::*;
import List::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Operation::*;
import ReconfigurableCU::*;
import CPMUGrid::*;

// -----------------------------------------------------------------------------
// Defaults (may be overridden by enclosing package)
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

// -------------------- Config / State --------------------
typedef struct {
  StreamID  id;
  StopToken rank;
  Int#(32)  data_input_idx;
  Int#(32)  token_output_idx;
  Int#(32)  token_input_idx;
  Int#(32)  data_output_idx;
  Maybe#(StorageAddr) prevLocation;
} BufferizeConfig deriving (Bits, FShow);

typedef union tagged {
  BufferizeConfig Tag_Bufferize;
} ReconfigurablePMUConfig deriving (Bits, FShow);

typedef struct { } ReconfigurablePMUState deriving (Bits, FShow);

typedef Tuple2#(Maybe#(ReconfigurablePMUConfig), Maybe#(ReconfigurablePMUState))
  ReconfigurablePMUSnapshot;

function StreamID getStreamID(ReconfigurablePMUConfig cfg);
  StreamID sid = 0;
  case (cfg) matches
    tagged Tag_Bufferize .c: sid = c.id;
  endcase
  return sid;
endfunction

// -------------------- PMU Unit --------------------
interface PMUUnit_IFC;
  method ActionValue#(Maybe#(ReconfigurablePMUState))
    allocate(ReconfigurablePMUSnapshot snapshot);
endinterface

module mkPMU#(
  Vector#(NUM_INPUTS,  GetS#(ChannelMessage)) input_fifos,
  Vector#(NUM_OUTPUTS, Put#(ChannelMessage))  output_fifos, 
  Integer x, 
  Integer y
) (PMUUnit_IFC);

  // avoid shadowing
  Reg#(StreamID)   rg_id              <- mkReg(0);
  Reg#(StopToken)  rg_rank            <- mkReg(1);
  Reg#(Bool)       rg_allocated       <- mkReg(False);
  Reg#(Int#(32))   rg_data_in_idx     <- mkReg(0);
  Reg#(Int#(32))   rg_token_in_idx    <- mkReg(1);
  Reg#(Int#(32))   rg_token_out_idx   <- mkReg(0);
  Reg#(Int#(32))   rg_data_out_idx    <- mkReg(1);
  Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);

  // NOTE: Do not index vectors with runtime Int#(32) here (illegal). When you
  // actually use the FIFOs, select via case/mux on the indices.

  // TODO: Hook up actual pmu logic to C here

  method ActionValue#(Maybe#(ReconfigurablePMUState))
  allocate(ReconfigurablePMUSnapshot snapshot);
    Maybe#(ReconfigurablePMUState) state = tagged Invalid;

    // If a valid config is provided, latch it and return a valid (empty) state
    if (tpl_1(snapshot) matches tagged Valid .cfg) begin
      case (cfg) matches
        tagged Tag_Bufferize .x: begin
          c_grid_set_pmu_rank(y, x, x.rank);
          rg_id           <= x.id;
          rg_rank         <= x.rank;
          rg_data_in_idx  <= x.data_input_idx;
          rg_token_in_idx <= x.token_input_idx;
          rg_token_out_idx<= x.token_output_idx;
          rg_data_out_idx <= x.data_output_idx;
          rg_allocated    <= True;
          state            = tagged Valid ReconfigurablePMUState{};
          rg_prev_location  <= x.prevLocation;
        end
      endcase
    end
    else begin
      rg_allocated <= False;
      state           = tagged Invalid;
    end

    return state;
  endmethod
endmodule

// -------------------- Reconfigurable wrapper --------------------
interface ReconfigurablePMUUnit_IFC;
  method ActionValue#(Maybe#(ReconfigurablePMUState))
    configure(ReconfigurablePMUSnapshot ns);
endinterface

module mkReconfigurablePMUUnit#(
  Vector#(NUM_INPUTS,  GetS#(ChannelMessage)) inputs,
  Vector#(NUM_OUTPUTS, Put#(ChannelMessage))  outputs,
  Integer x,
  Integer y
) (ReconfigurablePMUUnit_IFC);

  let pmu <- mkPMU(inputs, outputs, x, y);

  method ActionValue#(Maybe#(ReconfigurablePMUState))
  configure(ReconfigurablePMUSnapshot ns);
    let state <- pmu.allocate(ns); 
    return state;
  endmethod
endmodule

endpackage
