
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_ACCUM
`define DEBUG_ACCUM_DISPLAY(args) $display args
`else
`define DEBUG_ACCUM_DISPLAY(args) if (False) $display args
`endif

interface Accum_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkAccum#(
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (Accum_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    Wire#(Maybe#(Tile)) next_acc <- mkWire;

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire activity <- mkPulseWireOR;

    PulseWire input_used <- mkPulseWireOR;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule run_accum if (!reconfiguring &&& configured == CONFIGURED);
        // Only operate on our selected input port)
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            // If accumulator is invalid, start new accumulation
            let in_tile = tpl_1(inner_tuple).Tag_Tile;
            Tile new_acc = ?;
            if (isValid(acc)) begin
                new_acc = compute_binary(acc.Valid, in_tile, opc);
            end else begin
                new_acc = in_tile;
            end

            // If the stage counter >= rank, produce output and clear accumulator
            if (tpl_2(inner_tuple) >= rank) begin
                let out_rank = tpl_2(inner_tuple) - rank;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile new_acc, out_rank, tpl_3(inner_tuple) + 1, tpl_4(inner_tuple)),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
            end else begin
                next_acc <= tagged Valid new_acc;
                input_used.send();
                activity.send();
            end
        end
    endrule 
    
    rule update_acc if (input_used);
        acc <= next_acc;
    endrule

    rule update_activity; 
        activityWire <= activity;
    endrule 

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin 
            rank <= x.rank; opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_Accum AccumulateState { acc: acc };
        end
        return state;
    endmethod 

    method Action set_state(ReconfigurableComputeUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Accum .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            acc <= s.acc;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            acc <= tagged Invalid;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface SendCommit send;
        method Action ack();
            input_used.send();
            activity.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface
    
    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_used;
        endmethod
    endinterface
endmodule

function Tile addBF16(Tile x, Tile y, Opcode opc);
    return add_tile(x, y);
endfunction