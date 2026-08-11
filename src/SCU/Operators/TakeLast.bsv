import Types::*;
import Vector::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_TAKE_LAST
    `define DEBUG_TAKE_LAST_DISPLAY(args) $display args
`else
    `define DEBUG_TAKE_LAST_DISPLAY(args) if (False) $display args
`endif

interface TakeLast_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

// Discards every real tile except the one that already carries the real
// end token, forwarding only that tile (with its end token preserved).
// Needs no ctr/tc/inclusive parameters at all, unlike Filter -- the
// upstream stream (e.g. a Scan's `next`/`output` tap) already marks its
// own genuinely-final tile with end_token=1 via Select's trigger-driven
// design (the answer is captured before the run starts and applied to
// the real last step), so "is this the last one" is already answered by
// the incoming token itself, not something TakeLast has to (re)compute
// from a separate ctr stream.
(* synthesize *)
module mkTakeLast#(
    Bit#(4) stage_position
    ) (TakeLast_IFC);

    Wire#(ChannelMessage) input_message <- mkWire;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    PulseWire output_enqueued <- mkPulseWire;
    PulseWire dropped_this_cycle <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .data_tuple) begin
            let {inner_data, st, end_token, t_st} = data_tuple;

            if (end_token == 1) begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, end_token, t_st),
                    id: input_message.id
                };
            end else begin
                dropped_this_cycle.send();
            end
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return output_enqueued || dropped_this_cycle;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_TakeLast .x) begin
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_TAKE_LAST_DISPLAY(("TakeLast: ack"));
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            output_enqueued.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
