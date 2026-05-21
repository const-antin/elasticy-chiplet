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

interface Rotate_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_1;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_2;
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    Output1,
    Output2
} CurrentOutput deriving (Bits, FShow, Eq);

function CurrentOutput flip_current_output(CurrentOutput co);
    CurrentOutput next_co;
    if (co == Output1) next_co = Output2;
    else next_co = Output1;
    return next_co;
endfunction

(* synthesize *)
module mkRotate#(
    Bit#(4) stage_position
    ) (Rotate_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
        
    Reg#(CurrentOutput) current_output <- mkReg(Output1);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    PulseWire end_token_pulse_a <- mkPulseWire;
    PulseWire end_token_pulse_b <- mkPulseWire;

    rule latch_end_token if (end_token_pulse_a || end_token_pulse_b);
        rg_outputs_end_token_acked[1] <= True;
    endrule

    Wire#(ChannelMessage) input_1 <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message_1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_message_2 <- mkDWire(tagged Invalid);
    
    PulseWire dequeued_1 <- mkPulseWireOR;
    PulseWire dequeued_2 <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (input_1.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (current_output == Output1) begin
                // $display("Sending message to output 1");
                output_message_1 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                    id: input_1.id,
                    ctr: input_1.ctr
                };
            end else begin 
                // $display("Sending message to output 2");
                output_message_2 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                    id: input_1.id,
                    ctr: input_1.ctr
                };
            end 
        end 
    endrule

    rule activity_and_flip if ((dequeued_1 || dequeued_2) && !reconfiguring &&& input_1.body matches tagged Tag_Inner .inner_tuple);
        // $display("Activity and flip");
        current_output <= flip_current_output(current_output);
    endrule 

    interface SendCommit send_1; 
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message_1)) end_token_pulse_a.send();
            dequeued_1.send();
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message_1);
        endmethod 
    endinterface 

    interface SendCommit send_2; 
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message_2)) end_token_pulse_b.send();
            dequeued_2.send();
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message_2);
        endmethod 
    endinterface 

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_1 <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued_1 || dequeued_2;
        endmethod
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Rotate .x) begin 
            current_output <= Output1;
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
