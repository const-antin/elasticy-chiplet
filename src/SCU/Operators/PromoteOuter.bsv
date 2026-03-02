import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import ConfigReg::*;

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

    interface RecvCommit#(ChannelMessageBits) recv_1;
    interface RecvCommit#(ChannelMessageBits) recv_2;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

typedef enum {
    DelayedIn1,
    DelayedIn2
} DelayedInput deriving (Bits, FShow, Eq);

function DelayedInput flip_delayed_input(DelayedInput di);
    DelayedInput result;
    if (di == DelayedIn1) result = DelayedIn2;
    else result = DelayedIn1;
    return result;
endfunction

(* synthesize *)
module mkPromoteOuter#(
    Bit#(4) stage_position
    ) (PromoteOuter_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
        
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(DelayedInput) delayed_input <- mkConfigReg(DelayedIn1);

    Wire#(ChannelMessage) input_1 <- mkWire;
    Wire#(ChannelMessage) input_2 <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    
    PulseWire dequeued <- mkPulseWireOR;
    PulseWire deq_both <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (delayed_input == DelayedIn1) begin
            if (input_1.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (end_token == 1) begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token),
                        id: input_1.id,
                        ctr: input_1.ctr
                    };
                end else if (input_2.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input} 
                &&& data matches tagged Tag_EndToken) begin

                    $display("Case a");
                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token_input),
                        id: input_1.id,
                        ctr: input_1.ctr
                    };
                end else begin 
                    $display("Case b");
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
                if (end_token == 1) begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token),
                        id: input_2.id,
                        ctr: input_2.ctr
                    };
                end else if (input_1.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input}
                    &&& data matches tagged Tag_EndToken) begin
                    $display("Case c");
                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token_input),
                        id: input_2.id,
                        ctr: input_2.ctr
                    };
                end else if (input_1.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input}) begin
                    $display("Case d");
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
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
            delayed_input <= flip_delayed_input(delayed_input);
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod 
    endinterface 

    interface RecvCommit recv_1;
        method Action datain(ChannelMessageBits msg_bits);
            input_1 <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued &&& (delayed_input == DelayedIn1 || deq_both);
        endmethod
    endinterface 

    interface RecvCommit recv_2;
        method Action datain(ChannelMessageBits msg_bits);
            input_2 <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued &&& (delayed_input == DelayedIn2 || deq_both);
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
            state = tagged Valid tagged Tag_PromoteOuter PromoteOuterState {delayed_input_1: (delayed_input == DelayedIn1)};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        // Promote currently has no internal state to restore
        if (state matches tagged Tag_PromoteOuter .promote_outer_state &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            delayed_input <= promote_outer_state.delayed_input_1 ? DelayedIn1 : DelayedIn2;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // PromoteOuter has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            delayed_input <= DelayedIn1;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
