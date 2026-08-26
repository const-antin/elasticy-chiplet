import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_DEPARALLELIZE 0
`define DEBUG_DEPARALLELIZE_DISPLAY(args) (`DEBUG_DEPARALLELIZE != 0 ? $display args : noAction)

// N-lane serializing merge (dfsim serialize.rs, node note "IR Deparallelize").
// Strict round-robin: one tile per lane per round, lanes 0..par_factor-1 in
// config order. All lanes carry aligned copies of the same loop structure, so
// only the LAST lane's stop token is forwarded; every other lane's tile
// is re-stamped st=0 (dfsim zeroes st on all but the last input); t_st always
// rides through unchanged on every lane.
//
// End handling: dfsim requires every lane to deliver Message::End in the same
// row and forwards exactly one Message::End downstream. Here every lane is
// visited once per round-robin sweep, so each lane's Tag_EndToken turn is
// latched (advancing the round robin without producing output) and a single
// Tag_EndToken is emitted once every configured lane (0..rg_last_lane) has
// been marked ended.
interface Deparallelize_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv;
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
    // Current lane and the highest configured lane (par_factor - 1).
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_lane      <- mkConfigReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_last_lane <- mkConfigReg(1);

    Vector#(NUM_PORTS, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) new_dequeued <- mkDWire(False);
    Wire#(Bool) w_end_turn <- mkDWire(False);
    Reg#(Vector#(NUM_PORTS, Bool)) rg_input_end_token_recv <- mkConfigReg(replicate(False));
    // Once every configured lane has delivered Tag_EndToken, freeze the
    // round robin and latch the id; a separate rule (below) re-drives the
    // terminal Tag_EndToken on `output_message` every cycle from here on,
    // since it's a DWire that reverts to Invalid unless re-asserted -- a
    // one-shot emission would silently drop the end token if the downstream
    // doesn't ack() on that exact cycle (backpressure). `next_all_ended` is
    // the clear-on-ack path: `emit_final_end` proposes clearing it every
    // cycle it fires, but only `send.ack` (the actual consumer) commits that
    // into `rg_all_ended`, so it keeps re-offering under backpressure yet
    // stops once truly consumed instead of resending forever.
    Reg#(Bool) rg_all_ended <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    RWire#(Bool) next_all_ended <- mkRWire();
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule compute_lane if (!reconfiguring &&& configured == CONFIGURED
                              &&& rg_lane == fromInteger(i));
            if (input_messages[i].body matches tagged Tag_Data .inner_tuple) begin
                let data = tpl_1(inner_tuple);
                let st = tpl_2(inner_tuple);
                let t_st = tpl_3(inner_tuple);
                Bool is_last = (rg_lane == rg_last_lane);
                // Non-last lane: physical st zeroed, logical t_st forwarded
                // (dfsim serialize.rs: every lane keeps the tile's logical
                // identity, the row close rides on the last lane only).
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(data,
                                                  is_last ? st : 0,
                                                  t_st),
                    id: input_messages[i].id
                };
            end else if (input_messages[i].body matches tagged Tag_EndToken) begin
                // No output this cycle: the round robin advances on its own
                // (see `advance` below) rather than waiting on a downstream
                // ack for a flit that doesn't exist.
                w_end_turn <= True;
            end
        endrule
    end

    // Sole writer of rg_lane / rg_input_end_token_recv. Advances the
    // round-robin either when downstream commits a Tag_Data flit (ack()
    // pulses new_dequeued) or, with no downstream interaction needed, when
    // the active lane's turn shows Tag_EndToken. Emits the single trailing
    // Tag_EndToken once every configured lane has been marked ended.
    rule advance if (!reconfiguring &&& configured == CONFIGURED &&& !rg_all_ended);
        if (w_end_turn) begin
            Vector#(NUM_PORTS, Bool) next_recv = rg_input_end_token_recv;
            next_recv[rg_lane] = True;
            Bool all_ended = True;
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                if (fromInteger(k) <= rg_last_lane)
                    all_ended = all_ended && next_recv[k];
            rg_input_end_token_recv <= next_recv;
            if (all_ended) begin
                // Freeze the round robin here -- do NOT advance rg_lane
                // until the terminal Tag_EndToken below has actually been
                // acked, otherwise there's nothing left to re-drive it.
                rg_all_ended <= True;
                rg_final_id <= input_messages[rg_lane].id;
            end else begin
                rg_lane <= (rg_lane == rg_last_lane) ? 0 : rg_lane + 1;
            end
        end else if (new_dequeued) begin
            rg_lane <= (rg_lane == rg_last_lane) ? 0 : rg_lane + 1;
        end
    endrule

    // Holds the single trailing Tag_EndToken stable on the output wire
    // every cycle until SendCommit.ack() actually consumes it. Proposes
    // clearing rg_all_ended every time it fires; only takes effect if
    // send.ack() commits it this same cycle (see next_all_ended above) --
    // otherwise the same token keeps being re-offered under backpressure.
    rule emit_final_end if (!reconfiguring &&& configured == CONFIGURED &&& rg_all_ended);
        next_all_ended.wset(False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_final_id
        };
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecv(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[i] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return (rg_lane == fromInteger(i)) && (w_end_turn || new_dequeued);
            endmethod
        endinterface);
    endfunction

    interface recv = genWith(mkRecv);

    interface SendCommit send;
        method Action ack();
            if (output_message matches tagged Valid .m &&& m.body matches tagged Tag_EndToken) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            new_dequeued <= True;

            if (next_all_ended.wget() matches tagged Valid .v) begin
                rg_all_ended <= v;
            end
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
            rg_lane <= 0;
            rg_input_end_token_recv <= replicate(False);
            rg_all_ended <= False;
            // par_factor = number of Valid lanes (a prefix of input_idx).
            UInt#(TLog#(NUM_PORTS)) last = 0;
            for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (isValid(x.input_idx[i])) last = fromInteger(i);
            end
            rg_last_lane <= last;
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
