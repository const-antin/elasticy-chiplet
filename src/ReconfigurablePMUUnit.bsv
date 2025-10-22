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
  Int#(32) x, 
  Int#(32) y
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

  // ---- helpers: pack/unpack StopToken <-> Int#(32)
  function UInt#(32) toI32_ST(StopToken st); return unpack(pack(st)); endfunction
  function StopToken toST(Int#(32) i);      return unpack(pack(i));   endfunction

  // ================== INPUT -> C grid ==================
  // Send DATA (PUT port 0) from inputs[rg_data_in_idx]
  rule send_data_in (rg_allocated && (c_grid_can_put(x, y, 0)));
    let m;
    case (rg_data_in_idx)
        0: begin
                m = input_fifos[0].first;
                input_fifos[0].deq;
            end
        1: begin
                m = input_fifos[1].first;
                input_fifos[1].deq;
            end
        2: begin
                m = input_fifos[2].first;
                input_fifos[2].deq;
            end
        3: begin
                m = input_fifos[3].first;
                input_fifos[3].deq;
            end
    endcase
    case (m.body) matches
        tagged Tag_Data  .pair: begin
            let d = tpl_1(pair);
            let st = tpl_2(pair);                    
            case (d) matches
                tagged Tag_Tile .t: 
                    c_grid_put_bits(pack(x), pack(y), 0, 0, st, 0, 0, t);
            endcase
        end
        tagged Tag_EndToken     : c_grid_put_bits(pack(x), pack(y), 0, 2, 0, 0, 0, 0);
        default            : noAction; // ignore tokens on data_in
    endcase
  endrule

  // Send TOKEN (PUT port 1) from inputs[rg_token_in_idx]
  rule send_token_in (rg_allocated && (c_grid_can_put(x, y, 1)));
    let m;
    case (rg_token_in_idx)
    0: begin
        m = input_fifos[0].first;
            input_fifos[0].deq;
        end
    1: begin
        m = input_fifos[1].first;
            input_fifos[1].deq;
        end
    2: begin
        m = input_fifos[2].first;
            input_fifos[2].deq;
        end
    3: begin
        m = input_fifos[3].first;
            input_fifos[3].deq;
        end
    endcase
    case (m.body) matches
        tagged Tag_Data  .pair: begin
            let d = tpl_1(pair);
            let st = tpl_2(pair);                    
            case (d) matches
                tagged Tag_Ref .r: 
                    c_grid_put_bits(pack(x), pack(y), 1, 1, st, tpl_1(r), (tpl_2(r) ? 1 : 0), 0);
            endcase
        end
        tagged Tag_EndToken     : c_grid_put_bits(pack(x), pack(y), 1, 2, 0, 0, 0, 0);
        default            : noAction; // ignore data on token_in
    endcase
  endrule

  // ================== C grid -> OUTPUT ==================
  // Drain TOKEN_OUT (GET port 0) into outputs[rg_token_out_idx]
  rule recv_token_out (rg_allocated && (c_grid_can_get(x, y, 0)));
    let w = truncate(c_grid_get_bits(x, y, 0));
    let m = c2ch(w);                 // must be Msg_Token or Msg_End per C side
    case (rg_token_out_idx)
      0: output_fifos[0].put(m);
      1: output_fifos[1].put(m);
      2: output_fifos[2].put(m);
      3: output_fifos[3].put(m);
    endcase
  endrule

  // Drain DATA_OUT (GET port 1) into outputs[rg_data_out_idx]
  rule recv_data_out (rg_allocated && (c_grid_can_get(x, y, 1)));
    let w = truncate(c_grid_get_bits(x, y, 1));
    let m = c2ch(w);                 // must be Msg_Data or Msg_End per C side
    case (rg_data_out_idx)
      0: output_fifos[0].put(m);
      1: output_fifos[1].put(m);
      2: output_fifos[2].put(m);
      3: output_fifos[3].put(m);
    endcase
  endrule

  method ActionValue#(Maybe#(ReconfigurablePMUState))
  allocate(ReconfigurablePMUSnapshot snapshot);
    Maybe#(ReconfigurablePMUState) state = tagged Invalid;

    // If a valid config is provided, latch it and return a valid (empty) state
    if (tpl_1(snapshot) matches tagged Valid .cfg) begin
      case (cfg) matches
        tagged Tag_Bufferize .buff: begin
          c_grid_set_pmu_rank(y, x, unpack(pack(buff.rank)));
          rg_id           <= buff.id;
          rg_rank         <= buff.rank;
          rg_data_in_idx  <= buff.data_input_idx;
          rg_token_in_idx <= buff.token_input_idx;
          rg_token_out_idx<= buff.token_output_idx;
          rg_data_out_idx <= buff.data_output_idx;
          rg_allocated    <= True;
          state            = tagged Valid ReconfigurablePMUState{};
          rg_prev_location  <= buff.prevLocation;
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
  Int#(32) x,
  Int#(32) y
) (ReconfigurablePMUUnit_IFC);

  let pmu <- mkPMU(inputs, outputs, x, y);

  method ActionValue#(Maybe#(ReconfigurablePMUState))
  configure(ReconfigurablePMUSnapshot ns);
    let state <- pmu.allocate(ns); 
    return state;
  endmethod
endmodule

endpackage
