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
// Needs no ctr/tc/inclusive parameters at all, unlike Filter. Two boundary
// kinds mark "last":
//
//  1. Interior per-invocation closes, for a Scan cycled through MULTIPLE
//     invocations off one static config. These ride the stop token: the
//     fold output's `st` (taken from the real streamed operand via
//     BinaryMap's tokens_from_input_1, never from the loop-carried state)
//     closes one level deeper on each invocation's final fold tile than on
//     interior steps. So each arriving tile is HELD until its successor
//     arrives: a successor with a strictly SMALLER st proves the held tile
//     was invocation-final (emit it), an equal-or-deeper st proves it was
//     interior (drop it).
//
//  2. The end of the whole stream, which is now a standalone out-of-band
//     Tag_EndToken message rather than an inline flag on a tile. That
//     message releases whatever tile is still held (the globally-final
//     one, which by definition has no successor to judge it), and then a
//     second phase forwards a bare terminal Tag_EndToken of its own.
//
// Because the stream end is out-of-band, the held tile and the end are
// never carried by the same message, so the two never collide on the
// output port -- the flush is acked first, and only then does the
// terminal-token phase begin. The hold-one-tile lookahead cannot deadlock:
// interior tiles always have an immediate successor from the same fold,
// and the genuinely final tile is released by rule 2, not by lookahead.
// Uniform single-invocation streams have no st drops, so only rule 2 ever
// fires and the original single-tile behavior is preserved exactly.
// Mirrors hwsim's `Cfg::TakeLast` (`elements/meta.rs`) and dfsim's
// `hwsim-df/operators/take_last.rs`.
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
    PulseWire bare_end_this_cycle <- mkPulseWire;
    // Phase 2: the buffered final tile (if any) has been flushed; now hold
    // a standalone Tag_EndToken stable on the output every cycle until
    // it's genuinely acked (output_message is a DWire and would otherwise
    // drop the token under backpressure). rg_end_done then stops it from
    // being re-offered a second time afterward.
    //
    // A CReg because two places legitimately start this phase in different
    // cycles: `compute` when the end arrives with nothing held (port 1), and
    // ack() when the flushed final tile is taken (port 2). Port 0 is
    // set_new_config's reset.
    Reg#(Bool) rg_ending[3] <- mkCReg(3, False);
    Reg#(Bool) rg_end_done <- mkReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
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
    // Set when this cycle's output is the end-token-driven flush of the
    // held tile, so ack() knows to move on to the terminal-token phase
    // (an interior per-invocation emission must NOT do that).
    PulseWire flush_this_cycle <- mkPulseWire;

    rule commit_dropped if (dropped_this_cycle);
        if (next_held.wget() matches tagged Valid .v) begin
            held[1] <= v;
        end
    endrule

    // Both message kinds are dispatched inside ONE rule on purpose. Split
    // across two rules they end up with identical predicates -- the tag test
    // sits in the rule BODY, so it never reaches the predicate, and both
    // rules read the same `input_message` wire and write the same
    // `next_held`/`output_message`. bsc then resolves the conflict by having
    // the data rule block the end-token rule outright, which silently kills
    // the entire end-of-stream path (the schedule dump says as much:
    // "Blocking rules: compute"). Mirrors Select's single-`compute` shape.
    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending[1]);
        case (input_message.body) matches
            tagged Tag_Data .data_tuple: begin
                let st = tpl_2(data_tuple);

                Bool emit_held = False;
                ChannelMessage held_msg = unpack(0);
                if (held[1] matches tagged Valid .hbits) begin
                    held_msg = unpack(hbits);
                    if (held_msg.body matches tagged Tag_Data .held_tuple) begin
                        emit_held = tpl_2(held_tuple) > st;
                    end
                end

                if (emit_held) begin
                    // The held tile closed an interior invocation: emit it
                    // and hold the arriving tile in its place.
                    output_message <= tagged Valid held_msg;
                    next_held.wset(tagged Valid pack(input_message));
                end else begin
                    // Interior-or-final verdict pending: hold it, consume
                    // input.
                    next_held.wset(tagged Valid pack(input_message));
                    dropped_this_cycle.send();
                end
            end
            tagged Tag_EndToken: begin
                rg_final_id <= input_message.id;
                if (held[1] matches tagged Valid .hbits) begin
                    // The globally-final tile: no successor will ever judge
                    // it, so the stream end itself releases it. ack() then
                    // starts the terminal-token phase.
                    output_message <= tagged Valid unpack(hbits);
                    next_held.wset(tagged Invalid);
                    flush_this_cycle.send();
                end else begin
                    // Nothing held (empty stream, or the last tile already
                    // went out as an interior close): no data to flush, go
                    // straight to the end-broadcast phase.
                    rg_ending[1] <= True;
                    bare_end_this_cycle.send();
                end
            end
        endcase
    endrule

    rule emit_final_end_token if (!reconfiguring &&& configured == CONFIGURED &&& rg_ending[1] &&& !rg_end_done);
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
            held[0] <= tagged Invalid;
            rg_ending[0] <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            held[0] <= tagged Invalid;
            rg_ending[0] <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_TAKE_LAST_DISPLAY(("TakeLast: ack"));
            if (flush_this_cycle) begin
                // This ack is for the end-token-driven flush of the final
                // data tile -- move on to broadcasting the standalone
                // terminal Tag_EndToken. Interior per-invocation emissions
                // land here too but must not start that phase. `rg_final_id`
                // was already latched by `compute` from the end message.
                rg_ending[2] <= True;
            end else if (rg_ending[2] &&& maybe_channel_inner_stream_end(output_message)) begin
                rg_end_done <= True;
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
