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
    Reg#(Int#(32))   rg_data_in_idx     <- mkReg(0);
    Reg#(Int#(32))   rg_token_in_idx    <- mkReg(1);
    Reg#(Int#(32))   rg_token_out_idx   <- mkReg(0);
    Reg#(Int#(32))   rg_data_out_idx    <- mkReg(1);
    Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);

    // NOTE: Do not index vectors with runtime Int#(32) here (illegal). When you
    // actually use the FIFOs, select via case/mux on the indices.

    // ================== INPUT -> C grid ==================
    // Send DATA (PUT port 0) from inputs[rg_data_in_idx]
    rule send_data_in (c_grid_can_put(x, y, 0));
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
    rule send_token_in (c_grid_can_put(x, y, 1));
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
    rule recv_token_out (c_grid_can_get(x, y, 0));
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
    rule recv_data_out (c_grid_can_get(x, y, 1));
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
                    state            = tagged Valid ReconfigurableMemoryUnitState{};
                    rg_prev_location  <= buff.prevLocation;
                end
            endcase
        end
        else begin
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
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(ReconfigurableMemoryUnitConfig cfg);
    method Action set_state(ReconfigurableMemoryUnitState st);
    method Bool active();
endinterface

module mkReconfigurableMemoryUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id,
    Int#(32) x,
    Int#(32) y
) (ReconfigurableMemoryUnit_IFC);

    // Core uses Tag_Data world; add adapters to convert Tag_Inner <-> Tag_Data
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessage)) core_inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) core_outputs <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(ReconfigurableMemoryUnitConfig)) last_cfg <- mkReg(tagged Invalid);

    // Adapt incoming: Tag_Inner for my stream -> Tag_Data for core; otherwise passthrough
    rule adapt_in;
        for (Integer i = 0; i < valueOf(NUM_INPUTS); i = i + 1) begin
            if (inputs[i].notEmpty) begin
                let m = inputs[i].first;
                if (m.body matches tagged Tag_Inner .d &&& isValid(my_id) &&& m.id.sid == my_id.Valid.sid &&& tpl_3(d) == unpack(zeroExtend(id))) begin
                    inputs[i].deq;
                    core_inputs[i].enq(ChannelMessage { body: tagged Tag_Data tuple2(tpl_1(d), tpl_2(d)), id: m.id, ctr: m.ctr });
                end else begin
                    if (outputs[i].notFull) begin
                        outputs[i].enq(m);
                        inputs[i].deq;
                    end
                end
            end
        end
    endrule

    // Adapt outgoing: Tag_Data from core -> Tag_Inner (stage+1)
    rule adapt_out;
        for (Integer i = 0; i < valueOf(NUM_OUTPUTS); i = i + 1) begin
            if (core_outputs[i].notEmpty &&& outputs[i].notFull) begin
                let m = core_outputs[i].first;
                core_outputs[i].deq;
                if (m.body matches tagged Tag_Data .d) begin
                    outputs[i].enq(ChannelMessage { body: tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), unpack(zeroExtend(id)) + 1), id: m.id, ctr: m.ctr });
                end else begin
                    outputs[i].enq(m);
                end
            end
        end
    endrule

    let memoryunit <- mkMemoryUnit(core_inputs, core_outputs, x, y);

    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(ReconfigurableMemoryUnitConfig cfg);
        last_cfg <= tagged Valid cfg;
        let state <- memoryunit.allocate(tuple2(tagged Valid cfg, tagged Invalid)); 
        return state;
    endmethod

    method Action set_state(ReconfigurableMemoryUnitState st);
        if (last_cfg matches tagged Valid .cfg) begin
            let _ <- memoryunit.allocate(tuple2(tagged Valid cfg, tagged Valid st));
        end
    endmethod

        method Bool active();
                return True;
        endmethod
endmodule


endpackage
