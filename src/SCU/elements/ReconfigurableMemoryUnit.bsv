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
import SpecialFIFOs::*;

// -----------------------------------------------------------------------------
// Defaults (may be overridden by enclosing package)
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

// -------------------- PMU Unit --------------------
interface MemoryUnit;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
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
    Reg#(Int#(32))   rg_data_in_idx     <- mkReg(0);
    Reg#(Int#(32))   rg_token_in_idx    <- mkReg(1);
    Reg#(Int#(32))   rg_token_out_idx   <- mkReg(0);
    Reg#(Int#(32))   rg_data_out_idx    <- mkReg(1);
    Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);
    Reg#(Maybe#(ReconfigurableMemoryUnitConfig)) last_cfg <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    // NOTE: Do not index vectors with runtime Int#(32) here (illegal). When you
    // actually use the FIFOs, select via case/mux on the indices.

    // ================== INPUT -> C grid ==================
    // Send DATA (PUT port 0) from inputs[rg_data_in_idx]
    rule send_data_in (c_grid_can_put(x, y, 0) &&& !reconfiguring);
        ChannelMessage m = ?;
        m = input_fifos[rg_data_in_idx].first;
        input_fifos[rg_data_in_idx].deq;
        activityWire <= True;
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
    rule send_token_in (c_grid_can_put(x, y, 1) &&& !reconfiguring);
        ChannelMessage m = ?;
        m = input_fifos[rg_token_in_idx].first;
        input_fifos[rg_token_in_idx].deq;
        activityWire <= True;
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
    rule recv_token_out (c_grid_can_get(x, y, 0) &&& !reconfiguring);
        let w = truncate(c_grid_get_bits(x, y, 0));
        let m = c2ch(w);                 // must be Msg_Token or Msg_End per C side
        output_fifos[rg_token_out_idx].enq(m);
        activityWire <= True;
    endrule

    // Drain DATA_OUT (GET port 1) into outputs[rg_data_out_idx]
    rule recv_data_out (c_grid_can_get(x, y, 1) &&& !reconfiguring);
        let w = truncate(c_grid_get_bits(x, y, 1));
        let m = c2ch(w);                 // must be Msg_Data or Msg_End per C side
        output_fifos[rg_data_out_idx].enq(m);
        activityWire <= True;
    endrule

    // ================== PASSTHROUGH ==================
    // Passthrough rule for ports not being used by the PMU
    rule passthrough if (!reconfiguring);
        Bool any_activity = False;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            // Only passthrough if this port is not being used by the PMU
            let is_data_in = (rg_data_in_idx == unpack(pack(i)));
            let is_token_in = (rg_token_in_idx == unpack(pack(i)));
            let is_token_out = (rg_token_out_idx == unpack(pack(i)));
            let is_data_out = (rg_data_out_idx == unpack(pack(i)));
            
            // Passthrough if this port is not used by PMU and both input and output have data/space
            if (!is_data_in && !is_token_in && !is_token_out && !is_data_out) begin
                if (i < fromInteger(valueOf(NUM_OUTPUTS)) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                    any_activity = True;
                end
            end
        end
        if (any_activity) begin
            activityWire <= True;
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();
        last_cfg <= new_cfg;
        Maybe#(ReconfigurableMemoryUnitState) state = tagged Invalid;

        // If a valid config is provided, latch it and return a valid (empty) state
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    c_grid_set_pmu_rank(y, x, unpack(pack(buff.rank)));
                    rg_rank         <= buff.rank;
                    rg_data_in_idx  <= buff.data_input_idx;
                    rg_token_in_idx <= buff.token_input_idx;
                    rg_token_out_idx<= buff.token_output_idx;
                    rg_data_out_idx <= buff.data_output_idx;
                    state            = tagged Valid ReconfigurableMemoryUnitState{};
                    rg_prev_location  <= buff.prevLocation;
                end
            endcase
        end

        return state;
    endmethod

    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
        reconfiguring.send();
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule


endpackage
