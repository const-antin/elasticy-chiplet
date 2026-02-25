import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PROMOTE_OUTER
    `define DEBUG_PROMOTE_OUTER_DISPLAY(args) $display args
`else
    `define DEBUG_PROMOTE_OUTER_DISPLAY(args) if (False) $display args
`endif

typedef 4 PROMOTE_NUM_INPUTS;
typedef 4 PROMOTE_NUM_OUTPUTS;

// The STeP-Version of PromoteOuter looks into the future using a peek_next function. 
// This would be extremely costly for us, which is why I decided to rewrite a STeP-PromoteOuter into this: 
// Broadcast -> |
//              |       PromoteOuter -> | Output.
//           -> |
// If the promote outer just dequeues one of the inputs initially, this allows for PromoteOuter to emulate peek_next behavior.

interface PromoteOuter_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessage) recv_1;
    interface RecvCommit#(ChannelMessage) recv_2;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface

typedef enum { 
    INPUT_1,
    INPUT_2
} DelayedInput deriving (Bits, FShow, Eq);

function DelayedInput flip_delayed_input(DelayedInput di);
    case (di) is
        INPUT_1: return INPUT_2;
        INPUT_2: return INPUT_1;
    endcase
endfunction

(* synthesize *)
module mkPromoteOuter#(
    Bit#(4) stage_position
    ) (PromoteOuter_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
        
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(DelayedInput) delayed_input <- mkReg(INPUT_1);

    Wire#(ChannelMessage) input_1 <- mkWire;
    Wire#(ChannelMessage) input_2 <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    
    PulseWire dequeued <- mkPulseWireOR;
    PulseWire deq_both <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (delayed_input == INPUT_1) begin
            if (input_1.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (input_2.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input} 
                &&& data matches tagged Tag_End) begin


                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token),
                        id: input_1.id,
                        ctr: input_1.ctr
                    };
                end else begin 
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: input_1.id,
                        ctr: input_1.ctr
                    };
                end 
            end 
        end else begin 
            if (input_2.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (input_1.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input}
                &&& data matches tagged Tag_End) begin
                    
                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token),
                        id: input_2.id,
                        ctr: input_2.ctr
                    };
                end else begin 
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(data, st, inner_count + 1, end_token),
                        id: input_2.id,
                        ctr: input_2.ctr
                    };
                end 
            end 
        end 
    endrule

    interface SendCommit send; 
        method Action ack();
            dequeued.send();
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    interface RecvCommit recv_1;
        method Action datain(ChannelMessage msg);
            input_1 <= msg;
        endmethod

        method Bool accept();
            return dequeued &&& (delayed_input == INPUT_1 || deq_both);
        endmethod
    endinterface 

    interface RecvCommit recv_2;
        method Action datain(ChannelMessage msg);
            input_2 <= msg;
        endmethod

        method Bool accept();
            return dequeued &&& (delayed_input == INPUT_2 || deq_both);
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_PromoteOuter .x) begin 
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_PromoteOuter PromoteOuterState {delayed_input: delayed_input};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        // Promote currently has no internal state to restore
        if (state matches tagged Tag_PromoteOuter .promote_outer_state &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            delayed_input <= promote_outer_state.delayed_input;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // PromoteOuter has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            delayed_input <= INPUT_1;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
