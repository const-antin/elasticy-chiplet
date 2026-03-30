import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_DEPARALLELIZE `define DEBUG_DEPARALLELIZE_DISPLAY(args) $display args `else `define DEBUG_DEPARALLELIZE_DISPLAY(args) if (False) $display args `endif

interface Deparallelize_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkDeparallelize#(
    Bit#(4) stage_position
    ) (Deparallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) do_a <- mkConfigReg(True);

    Wire#(ChannelMessage) input_a_message <- mkWire;
    Wire#(ChannelMessage) input_b_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued_wire <- mkDWire(False);
    Wire#(Bool) a_used <- mkDWire(False);
    Wire#(Bool) b_used <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    rule compute_a if (!reconfiguring &&& configured == CONFIGURED &&& do_a);
        if (input_a_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, 0),
                id: input_a_message.id
            };
        end
    endrule

    rule compute_b if (!reconfiguring &&& configured == CONFIGURED &&& !do_a);
        if (input_b_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                id: input_b_message.id
            };
        end
    endrule

    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return a_used;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return b_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued_wire <= True;
            if (do_a) begin
                a_used <= True;
            end else begin
                b_used <= True;
            end
            do_a <= !do_a;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Deparallelize .x) begin
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            do_a <= True;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
            next_configured = NOT_SELECTED;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
