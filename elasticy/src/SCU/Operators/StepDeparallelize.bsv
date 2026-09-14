import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_STEPDEPARALLELIZE 0
`define DEBUG_STEPDEPARALLELIZE_DISPLAY(args) (`DEBUG_STEPDEPARALLELIZE != 0 ? $display args : noAction)

// StepDeparallelize: merge up to NUM_PORTS input lanes into one output,
// locking onto the current lane and clipping its st to min(st, rank) until
// switch_cycles[current] qualifying (st >= rank) messages have been
// forwarded, then round-robin advancing to the next non-ended lane. A lane's
// own Tag_EndToken forces hand-off immediately (even below switch_cycles),
// consumed silently with no output; only once every lane has ended is a
// single standalone Tag_EndToken emitted downstream. Mirrors dfsim
// hwsim-df/operators/step_deparallelize.rs; generalizes Deparallelize's
// fixed 2-lane resync to par_factor lanes.
//
// Implementation note: ordinary-data lane-switch bookkeeping is computed in
// `compute_data` (guarded on input_messages[rg_current] actually being
// driven this cycle) and latched into a DWire, only committed once
// `send.ack` observes the corresponding Tag_Data actually consumed
// downstream. A lane's Tag_EndToken has no output to wait an ack on, so
// `compute_end` commits its state directly and flags `w_silent_consumed`
// for `accept()` instead. Once every lane has ended, `rg_all_ended` latches
// and `emit_final_end` keeps re-driving the terminal Tag_EndToken every
// cycle until it's genuinely acked -- a one-shot DWire write would
// otherwise silently drop it under backpressure.
interface StepDeparallelize_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef struct {
    Bool switch_now;
    UInt#(TLog#(NUM_PORTS)) advance_to;
    UInt#(8) new_hits;
} StepDeparAckDecision deriving (Bits, FShow, Eq);

(* synthesize *)
module mkStepDeparallelize#(
    Bit#(4) stage_position
    ) (StepDeparallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    Reg#(UInt#(8)) rg_par_factor <- mkConfigReg(2);
    Reg#(StopToken) rg_rank <- mkConfigReg(0);
    Reg#(Vector#(NUM_PORTS, UInt#(8))) rg_switch_cycles <- mkConfigReg(replicate(1));

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_current <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_hits <- mkConfigReg(0);
    Reg#(Vector#(NUM_PORTS, Bool)) rg_ended <- mkConfigReg(replicate(False));

    Vector#(NUM_PORTS, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued_wire <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // Bookkeeping for `send.ack`, latched by `compute_data` (see note above).
    Wire#(StepDeparAckDecision) w_ack_decision <- mkDWire(StepDeparAckDecision {
        switch_now: False, advance_to: 0, new_hits: 0
    });

    // A lane's own Tag_EndToken hands off (or terminates) immediately, with
    // no output riding on it for a non-final hand-off -- so it can't go
    // through the same "wait for send.ack" staging the data path uses.
    // `w_silent_consumed` tells `accept()` to dequeue this lane's End with
    // no output ack to wait for; state is committed directly in
    // `compute_end`. Once every lane has ended, `rg_all_ended` latches and a
    // separate rule keeps re-driving the terminal Tag_EndToken every cycle
    // until it's genuinely acked. `next_all_ended` is the clear-on-ack path:
    // `emit_final_end` proposes clearing it every cycle it fires, but only
    // `send.ack` (called by the actual consumer) commits that into
    // `rg_all_ended`, so backpressure (no ack this cycle) leaves the latch
    // set and the same Tag_EndToken is re-offered next cycle instead of
    // being silently dropped -- and, symmetrically, it stops being re-offered
    // once truly consumed instead of resending forever.
    Wire#(Bool) w_silent_consumed <- mkDWire(False);
    Reg#(Bool) rg_all_ended <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    RWire#(Bool) next_all_ended <- mkRWire();

    function Bool allLanesEnded(Vector#(NUM_PORTS, Bool) ended, UInt#(8) pfactor);
        Bool all_ended = True;
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            UInt#(8) k8 = fromInteger(k);
            if (k8 < pfactor)
                all_ended = all_ended && ended[k];
        end
        return all_ended;
    endfunction

    // First non-ended lane at or after `from`, wrapping around within
    // [0, par_factor). Only meaningful once at least one lane is not ended.
    function UInt#(TLog#(NUM_PORTS)) nextOpenLane(UInt#(TLog#(NUM_PORTS)) from, Vector#(NUM_PORTS, Bool) ended, UInt#(8) pfactor);
        UInt#(TLog#(NUM_PORTS)) pf = truncate(pfactor);
        UInt#(TLog#(NUM_PORTS)) cand = from;
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (ended[cand])
                cand = (cand + 1 == pf) ? 0 : cand + 1;
        end
        return cand;
    endfunction

    // Lane index immediately after `from`, wrapping at par_factor. A
    // count-based (switch_cycles) round-robin switch must move off the
    // current lane even when that lane is not itself ended -- nextOpenLane
    // alone would just return `from` unchanged in that case, since
    // ended[from] is False, so we seed the search one lane further on.
    function UInt#(TLog#(NUM_PORTS)) laneAfter(UInt#(TLog#(NUM_PORTS)) from, UInt#(8) pfactor);
        UInt#(TLog#(NUM_PORTS)) pf = truncate(pfactor);
        return (from + 1 == pf) ? 0 : from + 1;
    endfunction

    rule compute_data if (!reconfiguring &&& configured == CONFIGURED &&& !rg_all_ended &&&
                     input_messages[rg_current].body matches tagged Tag_Data .inner_tuple);
        let data = tpl_1(inner_tuple);
        let st = tpl_2(inner_tuple);
        let t_st = tpl_3(inner_tuple);

        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(data, min(st, rg_rank), t_st),
            id: input_messages[rg_current].id
        };

        Bool qualifies = (st >= rg_rank);
        UInt#(8) new_hits = qualifies ? rg_hits + 1 : rg_hits;
        Bool switch_now;
        UInt#(TLog#(NUM_PORTS)) advance_to;
        if (qualifies && new_hits >= rg_switch_cycles[rg_current]) begin
            switch_now = True;
            advance_to = nextOpenLane(laneAfter(rg_current, rg_par_factor), rg_ended, rg_par_factor);
        end else begin
            switch_now = False;
            advance_to = rg_current;
        end

        w_ack_decision <= StepDeparAckDecision {
            switch_now: switch_now, advance_to: advance_to, new_hits: new_hits
        };

        `DEBUG_STEPDEPARALLELIZE_DISPLAY(("[%0t] StepDeparallelize: lane=%0d st=%0d rank=%0d switch_now=%0d advance_to=%0d",
            $time, rg_current, st, rg_rank, switch_now, advance_to));
    endrule

    // A lane's own Tag_EndToken forces hand-off immediately (even below
    // switch_cycles), matching dfsim: `self.ended[k] = true; ...; if all
    // ended { emit End } else { current = next_open_lane(...) }`. Committed
    // directly (not staged through send.ack/w_ack_decision) since there is
    // no output riding on a non-final hand-off to wait an ack on.
    rule compute_end if (!reconfiguring &&& configured == CONFIGURED &&& !rg_all_ended &&&
                     input_messages[rg_current].body matches tagged Tag_EndToken);
        Vector#(NUM_PORTS, Bool) ended_next = rg_ended;
        ended_next[rg_current] = True;
        Bool all_ended = allLanesEnded(ended_next, rg_par_factor);

        rg_ended <= ended_next;
        w_silent_consumed <= True;

        if (all_ended) begin
            rg_all_ended <= True;
            rg_final_id <= input_messages[rg_current].id;
        end else begin
            rg_current <= nextOpenLane(rg_current, ended_next, rg_par_factor);
            rg_hits <= 0;
        end

        `DEBUG_STEPDEPARALLELIZE_DISPLAY(("[%0t] StepDeparallelize: lane=%0d ended all_ended=%0d",
            $time, rg_current, all_ended));
    endrule

    // Holds the single trailing Tag_EndToken stable on the output wire
    // every cycle until SendCommit.ack() actually consumes it -- a DWire
    // reverts to Invalid each cycle unless re-driven, so a one-shot
    // emission here would silently drop the end token under backpressure.
    // Proposes clearing rg_all_ended every time it fires; only takes effect
    // if send.ack() commits it this same cycle (see next_all_ended above).
    rule emit_final_end if (!reconfiguring &&& configured == CONFIGURED &&& rg_all_ended);
        next_all_ended.wset(False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_final_id
        };
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecvInterface(Integer k);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[k] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return (dequeued_wire || w_silent_consumed) && (rg_current == fromInteger(k));
            endmethod
        endinterface);
    endfunction
    interface recv = genWith(mkRecvInterface);

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
            dequeued_wire <= True;

            if (next_all_ended.wget() matches tagged Valid .v) begin
                rg_all_ended <= v;
            end

            // Only the data path's w_ack_decision needs committing here --
            // once rg_all_ended is set, this ack is for the terminal
            // Tag_EndToken (handled above) and there is no lane/hits state
            // left to advance.
            if (!rg_all_ended) begin
                let decision = w_ack_decision;
                if (decision.switch_now) begin
                    rg_hits <= 0;
                    rg_current <= decision.advance_to;
                end else begin
                    rg_hits <= decision.new_hits;
                end
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_StepDeparallelize .x) begin
            rg_par_factor <= x.par_factor;
            rg_rank <= x.rank;
            rg_switch_cycles <= x.switch_cycles;
            rg_current <= 0;
            rg_hits <= 0;
            rg_ended <= replicate(False);
            rg_all_ended <= False;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_all_ended <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
