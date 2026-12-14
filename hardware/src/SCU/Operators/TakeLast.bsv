import Types::*;
import Vector::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_TAKE_LAST 0
`define DEBUG_TAKE_LAST_DISPLAY(args) (`DEBUG_TAKE_LAST != 0 ? $display args : noAction)

interface TakeLast_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

// Keeps the last LOGICAL tile of each sub-stream, discarding the rest.
// Needs no ctr/tc/inclusive parameters at all, unlike Filter: a tile
// qualifies iff its `t_st >= rank`, the same absolute per-tile test every
// other boundary-detecting operator here uses (see Accum, Flatten,
// EagerMerge). The stream's own end is a standalone out-of-band
// Tag_EndToken, forwarded verbatim after the data.
//
// The test is on `t_st`, never on `st`. A logical tile that has been
// downtiled arrives as several physical tiles, each an independent loop
// carry (its own Select control context), so ALL of them have to survive,
// and `t_st` is the only token that identifies them as one group: it closes
// logical levels only, so it is identical across a logical tile's physical tiles
// and unaffected by physical churn (downtiling, scatter, lane merges).
//
// `st` cannot express this, which is what an earlier version of this
// operator got wrong. It held one tile and emitted it when the successor
// arrived with a strictly smaller `st`, on the theory that a drop in `st`
// marks an invocation close. But `st` counts how many innermost PHYSICAL
// dims roll over together, so for a downtiled (1,3,2,2) Scan output it
// repeats 0,1,0,2 within every step: the drops inside a step read as
// closes, and the final step's leading physical tiles read as interior. That
// emitted 6 tiles where the reader declared 4 and deadlocked flash
// attention's multictx_s4 on the surplus. Holding one tile per context
// instead is not an option either -- a Tile is 256 bits and there are
// MAX_SCAN_CONTEXTS (256) of them -- and the absolute test needs no state
// at all.
//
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
    // Phase 2: the data is done; now hold a standalone Tag_EndToken stable
    // on the output every cycle until it's genuinely acked (output_message
    // is a DWire and would otherwise drop the token under backpressure).
    // rg_end_done then stops it from being re-offered a second time.
    //
    // A CReg to pin the scheduling order: port 0 = set_new_config's reset
    // (reconfiguration precedes compute via `reconfiguring`), port 1 =
    // `compute`'s set and `emit_final_end_token`'s guard, port 2 = ack()'s
    // read. ack() must read a LATER port than compute writes: it also reads
    // `output_message`, which compute drives, so it has to be scheduled
    // after compute -- and a same-port CReg read would demand the opposite
    // order, closing a combinational cycle through send_dataout.
    Reg#(Bool) rg_ending[3] <- mkCReg(3, False);
    Reg#(Bool) rg_end_done <- mkReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // Logical-tile level the scanned axis closes at, compared against a
    // message's t_st. Not an st-space rank: see the module comment.
    Reg#(TileSt) rg_rank <- mkReg(0);

    // Both message kinds are dispatched inside ONE rule on purpose. Split
    // across two rules they end up with identical predicates -- the tag test
    // sits in the rule BODY, so it never reaches the predicate, and both
    // rules read the same `input_message` wire and write the same
    // `output_message`. bsc then resolves the conflict by having the data
    // rule block the end-token rule outright, which silently kills the
    // entire end-of-stream path (the schedule dump says as much: "Blocking
    // rules: compute"). Mirrors Select's single-`compute` shape.
    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending[1]);
        case (input_message.body) matches
            tagged Tag_Data .data_tuple: begin
                if (tpl_3(data_tuple) >= rg_rank) begin
                    // Part of the final logical tile. Left on the output
                    // until acked; under backpressure `compute` simply
                    // re-offers it next cycle, since nothing was consumed.
                    output_message <= tagged Valid input_message;
                end else begin
                    // Interior: consume without forwarding.
                    dropped_this_cycle.send();
                end
            end
            tagged Tag_EndToken: begin
                // Every qualifying tile already went out as it arrived, so
                // there is nothing buffered to flush first: consume the end
                // and go straight to the terminal-token phase.
                rg_final_id <= input_message.id;
                rg_ending[1] <= True;
                bare_end_this_cycle.send();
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
            rg_rank <= x.rank;
            rg_ending[0] <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_ending[0] <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_TAKE_LAST_DISPLAY(("TakeLast: ack"));
            if (rg_ending[2] &&& maybe_channel_inner_stream_end(output_message)) begin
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
