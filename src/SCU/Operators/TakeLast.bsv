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

// Discards every real tile except the last one seen before the stream
// ends, forwarding only that tile -- then, since Tag_EndToken is now a
// standalone out-of-band message (not an inline flag on the tile), a
// second phase forwards a bare terminal Tag_EndToken of its own. Needs no
// ctr/tc/inclusive parameters at all, unlike Filter -- the upstream stream
// (e.g. a Scan's `next`/`output` tap) already delivers its genuinely-final
// tile followed directly by Tag_EndToken, so "is this the last one" is
// answered by simply keeping the most recently buffered tile.
(* synthesize *)
module mkTakeLast#(
    Bit#(4) stage_position
    ) (TakeLast_IFC);

    Wire#(ChannelMessage) input_message <- mkWire;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Maybe#(ChannelMessage)) buffered_last_tile <- mkReg(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    PulseWire output_enqueued <- mkPulseWire;
    PulseWire dropped_this_cycle <- mkPulseWire;
    PulseWire bare_end_this_cycle <- mkPulseWire;
    Wire#(GlobalPortID) w_pending_end_id <- mkDWire(unpack(0));
    // Phase 2: the buffered final tile (if any) has been flushed; now hold
    // a standalone Tag_EndToken stable on the output every cycle until
    // it's genuinely acked (output_message is a DWire and would otherwise
    // drop the token under backpressure). rg_end_done then stops it from
    // being re-offered a second time afterward.
    Reg#(Bool) rg_ending <- mkReg(False);
    Reg#(Bool) rg_end_done <- mkReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule buffer_tile if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending);
        if (input_message.body matches tagged Tag_Data .*) begin
            buffered_last_tile <= tagged Valid input_message;
            dropped_this_cycle.send();
        end
    endrule

    rule emit_on_end_token if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending);
        if (input_message.body matches tagged Tag_EndToken) begin
            w_pending_end_id <= input_message.id;
            if (buffered_last_tile matches tagged Valid .tile) begin
                output_message <= tagged Valid tile;
            end else begin
                // Nothing was ever buffered (empty stream): no data to
                // flush, go straight to the end-broadcast phase.
                bare_end_this_cycle.send();
            end
        end
    endrule

    rule handle_bare_end if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending &&& bare_end_this_cycle);
        rg_ending <= True;
        rg_final_id <= w_pending_end_id;
    endrule

    rule emit_final_end_token if (!reconfiguring &&& configured == CONFIGURED &&& rg_ending &&& !rg_end_done);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_final_id
        };
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return output_enqueued || dropped_this_cycle || bare_end_this_cycle;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_TakeLast .x) begin
            configured <= CONFIGURED;
            buffered_last_tile <= tagged Invalid;
            rg_ending <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            buffered_last_tile <= tagged Invalid;
            rg_ending <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_TAKE_LAST_DISPLAY(("TakeLast: ack"));
            if (!rg_ending) begin
                // This ack is for the flushed final data tile -- move on to
                // broadcasting the standalone terminal Tag_EndToken.
                rg_ending <= True;
                rg_final_id <= w_pending_end_id;
            end else if (maybe_channel_inner_stream_end(output_message)) begin
                rg_end_done <= True;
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
