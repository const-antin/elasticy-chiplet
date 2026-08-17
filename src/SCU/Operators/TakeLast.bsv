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

// Keeps only the last real tile of each sub-stream, discarding the rest.
// Two boundary kinds mark "last":
//
//  1. The real inline end token (end_token == 1): that tile is forwarded
//     immediately, token preserved -- the original single-invocation
//     behavior. The upstream Scan already marks its genuinely-final tile
//     via Select's trigger-driven design, so no ctr/tc/inclusive
//     parameters are needed (unlike Filter).
//
//  2. Per-invocation closes, for a Scan cycled through MULTIPLE
//     invocations off one static config (multi-invocation streams carry
//     only ONE end token, on the globally-last tile -- EndToken is a
//     single bit, so it cannot mark interior invocation boundaries).
//     Those boundaries ride the stop token instead: the fold output's
//     `st` (taken from the real streamed operand via BinaryMap's
//     tokens_from_input_1, never from the loop-carried state) closes one
//     level deeper on each invocation's final fold tile than on interior
//     steps. So each arriving tile is HELD until its successor arrives:
//     a successor with a strictly SMALLER st proves the held tile was
//     invocation-final (emit it, end_token=0), an equal-or-deeper st
//     proves it was interior (drop it). Uniform single-invocation
//     streams have no st drops, so only rule 1 ever fires and the
//     original behavior is preserved exactly.
//
// The hold-one-tile lookahead cannot deadlock: interior tiles always
// have an immediate successor from the same fold, and the genuinely
// final tile is released by rule 1, not by lookahead. When the held tile
// must be emitted AND the arriving tile carries the end token (only
// possible on malformed streams -- the global end closes the deepest
// level, so its st cannot be smaller than the held tile's -- but handled
// for robustness), the held tile goes out first and the input is left
// unaccepted for one cycle, then taken by rule 1 with the hold register
// already cleared. Mirrors hwsim's `Cfg::TakeLast` (`elements/meta.rs`)
// and dfsim's `hwsim-df/operators/take_last.rs`.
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

    // The held candidate tile (packed message): the most recent real tile,
    // pending its successor's verdict. CReg port order follows scheduling
    // order: port 0 = set_new_config reset (reconfiguration precedes
    // compute via `reconfiguring`), port 1 = compute's read and the
    // drop-path commit rule's write, port 2 = the ack-path commit.
    Reg#(Maybe#(ChannelMessageBits)) held[3] <- mkCReg(3, tagged Invalid);

    // Staged next-held value, committed on ack (output path) or by
    // commit_dropped (drop path) -- FilterLastTile.bsv-style staging, so
    // held only advances when this cycle's decision actually lands.
    RWire#(Maybe#(ChannelMessageBits)) next_held <- mkRWire();
    // Whether accepting the input rides on this cycle's output being
    // acked (False: the input stays queued this cycle -- the emit-held-
    // plus-end collision described above).
    Wire#(Bool) consume_input_on_ack <- mkDWire(True);

    rule commit_dropped if (dropped_this_cycle);
        if (next_held.wget() matches tagged Valid .v) begin
            held[1] <= v;
        end
    endrule

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .data_tuple) begin
            let {inner_data, st, end_token, t_st} = data_tuple;

            Bool emit_held = False;
            ChannelMessage held_msg = unpack(0);
            if (held[1] matches tagged Valid .hbits) begin
                held_msg = unpack(hbits);
                if (held_msg.body matches tagged Tag_Inner .held_tuple) begin
                    let {h_data, h_st, h_et, h_t_st} = held_tuple;
                    emit_held = h_st > st;
                end
            end

            if (emit_held) begin
                output_message <= tagged Valid held_msg;
                if (end_token == 1) begin
                    // Both must go out; held first, input re-presented next
                    // cycle against a cleared hold register.
                    next_held.wset(tagged Invalid);
                    consume_input_on_ack <= False;
                end else begin
                    next_held.wset(tagged Valid pack(input_message));
                end
            end else if (end_token == 1) begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, end_token, t_st),
                    id: input_message.id
                };
                next_held.wset(tagged Invalid);
            end else begin
                // Interior-or-final verdict pending: hold it, consume input.
                next_held.wset(tagged Valid pack(input_message));
                dropped_this_cycle.send();
            end
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return (output_enqueued && consume_input_on_ack) || dropped_this_cycle;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_TakeLast .x) begin
            configured <= CONFIGURED;
            held[0] <= tagged Invalid;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            held[0] <= tagged Invalid;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_TAKE_LAST_DISPLAY(("TakeLast: ack"));
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            if (next_held.wget() matches tagged Valid .v) begin
                held[2] <= v;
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
