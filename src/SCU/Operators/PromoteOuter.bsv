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
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_1;
    interface RecvCommit#(ChannelMessageBits) recv_2;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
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
        

    Reg#(DelayedInput) delayed_input <- mkConfigReg(DelayedIn1);

    Wire#(ChannelMessage) input_1 <- mkWire;
    Wire#(ChannelMessage) input_2 <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    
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

                    // $display("Case a");
                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token_input),
                        id: input_1.id,
                        ctr: input_1.ctr
                    };
                end else begin 
                    // $display("Case b");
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
                    // $display("Case c");
                    deq_both.send();
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, end_token_input),
                        id: input_2.id,
                        ctr: input_2.ctr
                    };
                end else if (input_1.body matches tagged Tag_Inner {.data, .st_input, .inner_count_input, .end_token_input}) begin
                    // $display("Case d");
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
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
            dequeued.send();
            delayed_input <= flip_delayed_input(delayed_input);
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

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_PromoteOuter .x) begin 
            delayed_input <= DelayedIn1;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod
    

    
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
