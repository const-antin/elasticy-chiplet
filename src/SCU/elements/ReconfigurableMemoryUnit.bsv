package ReconfigurableMemoryUnit;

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
import CPMUGrid::*;
import Configs::*;

// -----------------------------------------------------------------------------
// Defaults (may be overridden by enclosing package)
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

// -------------------- PMU Unit --------------------
interface MemoryUnit;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) allocate(ReconfigurableMemoryUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkMemoryUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) input_fifos,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  output_fifos, 
    Int#(32) x, 
    Int#(32) y
) (MemoryUnit);

    // avoid shadowing
    Reg#(UInt#(32))  rg_rank            <- mkReg(1);
    Reg#(Bool)       rg_allocated       <- mkReg(False);
    Reg#(Int#(32))   rg_data_in_idx     <- mkReg(0);
    Reg#(Int#(32))   rg_token_in_idx    <- mkReg(1);
    Reg#(Int#(32))   rg_token_out_idx   <- mkReg(0);
    Reg#(Int#(32))   rg_data_out_idx    <- mkReg(1);
    Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);

    // NOTE: Do not index vectors with runtime Int#(32) here (illegal). When you
    // actually use the FIFOs, select via case/mux on the indices.

    // ================== INPUT -> C grid ==================
    // Send DATA (PUT port 0) from inputs[rg_data_in_idx]
    rule send_data_in (rg_allocated && (c_grid_can_put(x, y, 0)));
        ChannelMessage m = ?;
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
        ChannelMessage m = ?;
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
            0: output_fifos[0].enq(m);
            1: output_fifos[1].enq(m);
            2: output_fifos[2].enq(m);
            3: output_fifos[3].enq(m);
        endcase
    endrule

    // Drain DATA_OUT (GET port 1) into outputs[rg_data_out_idx]
    rule recv_data_out (rg_allocated && (c_grid_can_get(x, y, 1)));
        let w = truncate(c_grid_get_bits(x, y, 1));
        let m = c2ch(w);                 // must be Msg_Data or Msg_End per C side
        case (rg_data_out_idx)
            0: output_fifos[0].enq(m);
            1: output_fifos[1].enq(m);
            2: output_fifos[2].enq(m);
            3: output_fifos[3].enq(m);
        endcase
    endrule

    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState))
    allocate(ReconfigurableMemoryUnitSnapshot snapshot);
        Maybe#(ReconfigurableMemoryUnitState) state = tagged Invalid;

        // If a valid config is provided, latch it and return a valid (empty) state
        if (tpl_1(snapshot) matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    c_grid_set_pmu_rank(y, x, unpack(pack(buff.rank)));
                    rg_rank         <= buff.rank;
                    rg_data_in_idx  <= buff.data_input_idx;
                    rg_token_in_idx <= buff.token_input_idx;
                    rg_token_out_idx<= buff.token_output_idx;
                    rg_data_out_idx <= buff.data_output_idx;
                    rg_allocated    <= True;
                    state            = tagged Valid ReconfigurableMemoryUnitState{};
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

    method Bool active();
        return True;
    endmethod
endmodule

// -------------------- Reconfigurable wrapper --------------------
interface ReconfigurableMemoryUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) configure(ReconfigurableMemoryUnitSnapshot ns);
    method Bool active();
endinterface

module mkReconfigurableMemoryUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs,
    Bit#(4) id,
    Int#(32) x,
    Int#(32) y
) (ReconfigurableMemoryUnit_IFC);

    let memoryunit <- mkMemoryUnit(inputs, outputs, x, y);

    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState))
    configure(ReconfigurableMemoryUnitSnapshot ns);
        let state <- memoryunit.allocate(ns); 
        return state;
    endmethod
    
        method Bool active();
                return True;
        endmethod
endmodule


endpackage
