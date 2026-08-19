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
    // Per-output "has this port already consumed its copy of the broadcast
    // terminal Tag_EndToken" flag (mirrors ParallelHelper.bsv's
    // end_port_dequeued): gates `compute` so an already-acked port isn't
    // re-offered a duplicate on a later cycle while the other is still
    // catching up, and the shared `rg_outputs_end_token_acked` completion
    // flag below only latches once BOTH are true.
    Vector#(2, Reg#(Bool)) end_dequeued <- replicateM(mkConfigReg(False));
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(ChannelMessage) input_1 <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message_1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_message_2 <- mkDWire(tagged Invalid);

    PulseWire dequeued_1 <- mkPulseWireOR;
    PulseWire dequeued_2 <- mkPulseWireOR;
    // Set inside `compute` (which already reads the raw `input_1` Wire under
    // a rule guard) so the always-ready `recv.accept()` value method never
    // has to read `input_1` directly -- same fix already applied elsewhere
    // this session (e.g. ParallelHelper.bsv's w_is_end).
    Wire#(Bool) w_is_end_token <- mkDWire(False);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule mark_fully_ended if (!reconfiguring &&& configured == CONFIGURED &&&
                              end_dequeued[0] &&& end_dequeued[1]);
        rg_outputs_end_token_acked[1] <= True;
    endrule

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (input_1.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            if (current_output == Output1) begin
                // $display("Sending message to output 1");
                output_message_1 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(data, st, t_st),
                    id: input_1.id
                };
            end else begin
                // $display("Sending message to output 2");
                output_message_2 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(data, st, t_st),
                    id: input_1.id
                };
            end
        end if (input_1.body matches tagged Tag_EndToken) begin
            w_is_end_token <= True;
            // Broadcast the single terminal End to both outputs, but only to
            // whichever port(s) haven't already consumed their copy.
            if (!end_dequeued[0]) begin
                output_message_1 <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: input_1.id
                };
            end
            if (!end_dequeued[1]) begin
                output_message_2 <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: input_1.id
                };
            end
        end
    endrule

    rule activity_and_flip if ((dequeued_1 || dequeued_2) && !reconfiguring &&& input_1.body matches tagged Tag_Data .inner_tuple);
        // $display("Activity and flip");
        current_output <= flip_current_output(current_output);
    endrule 

    interface SendCommit send_1;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message_1)) end_dequeued[0] <= True;
            else dequeued_1.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message_1);
        endmethod
    endinterface

    interface SendCommit send_2;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message_2)) end_dequeued[1] <= True;
            else dequeued_2.send();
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
            return dequeued_1 || dequeued_2 || (w_is_end_token && end_dequeued[0] && end_dequeued[1]);
        endmethod
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Rotate .x) begin
            current_output <= Output1;
            configured <= CONFIGURED;
            end_dequeued[0] <= False;
            end_dequeued[1] <= False;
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
