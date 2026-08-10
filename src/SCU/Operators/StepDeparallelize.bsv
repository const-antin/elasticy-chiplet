import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_STEPDEPARALLELIZE
`define DEBUG_STEPDEPARALLELIZE_DISPLAY(args) $display args
`else
`define DEBUG_STEPDEPARALLELIZE_DISPLAY(args) if (False) $display args
`endif

// StepDeparallelize: merge up to NUM_PORTS input lanes into one output,
// locking onto the current lane and clipping its st to min(st, rank) until
// switch_cycles[current] qualifying (st >= rank) messages have been
// forwarded, then round-robin advancing to the next non-ended lane. A lane's
// own end token forces hand-off immediately (even below switch_cycles), and
// the merged output only carries et=1 once every lane has ended. Mirrors
// dfsim hwsim-df/operators/step_deparallelize.rs; generalizes Deparallelize's
// fixed 2-lane resync to par_factor lanes.
//
// Implementation note: all of the "which lane comes next" bookkeeping is
// computed inside the `compute` rule (guarded on input_messages[rg_current]
// actually being driven this cycle) and latched into DWires. The `send.ack`
// method -- required `always_ready` by SendCommit -- only ever reads those
// DWires, never `input_messages` directly, since a Wire (not DWire) read is
// only valid on cycles where something wrote it, and bsc cannot prove that
// invariant across an always_ready method boundary.
interface StepDeparallelize_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef struct {
    Bool this_ends;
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

    // Bookkeeping for `send.ack`, latched by `compute` (see note above).
    Wire#(StepDeparAckDecision) w_ack_decision <- mkDWire(StepDeparAckDecision {
        this_ends: False, switch_now: False, advance_to: 0, new_hits: 0
    });
    Wire#(Vector#(NUM_PORTS, Bool)) w_ended_next <- mkDWire(replicate(False));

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

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&&
                     input_messages[rg_current].body matches tagged Tag_Inner .inner_tuple);
        let {inner_data, st, end_token, t_st} = inner_tuple;
        Bool this_ends = (end_token == 1);

        Vector#(NUM_PORTS, Bool) ended_next = rg_ended;
        if (this_ends) ended_next[rg_current] = True;
        Bool all_ended = allLanesEnded(ended_next, rg_par_factor);

        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Inner tuple4(inner_data, min(st, rg_rank), all_ended ? 1 : 0, t_st),
            id: input_messages[rg_current].id
        };

        Bool qualifies = (st >= rg_rank);
        UInt#(8) new_hits = qualifies ? rg_hits + 1 : rg_hits;
        Bool switch_now;
        UInt#(TLog#(NUM_PORTS)) advance_to;
        if (this_ends) begin
            switch_now = True;
            advance_to = nextOpenLane(rg_current, ended_next, rg_par_factor);
        end else if (qualifies && new_hits >= rg_switch_cycles[rg_current]) begin
            switch_now = True;
            advance_to = nextOpenLane(laneAfter(rg_current, rg_par_factor), ended_next, rg_par_factor);
        end else begin
            switch_now = False;
            advance_to = rg_current;
        end

        w_ack_decision <= StepDeparAckDecision {
            this_ends: this_ends, switch_now: switch_now, advance_to: advance_to, new_hits: new_hits
        };
        w_ended_next <= ended_next;

        `DEBUG_STEPDEPARALLELIZE_DISPLAY(("[%0t] StepDeparallelize: lane=%0d st=%0d rank=%0d et=%0d all_ended=%0d switch_now=%0d advance_to=%0d",
            $time, rg_current, st, rg_rank, end_token, all_ended, switch_now, advance_to));
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecvInterface(Integer k);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[k] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return dequeued_wire && (rg_current == fromInteger(k));
            endmethod
        endinterface);
    endfunction
    interface recv = genWith(mkRecvInterface);

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
            dequeued_wire <= True;

            let decision = w_ack_decision;
            if (decision.this_ends) begin
                rg_ended <= w_ended_next;
                rg_current <= decision.advance_to;
                rg_hits <= 0;
            end else if (decision.switch_now) begin
                rg_hits <= 0;
                rg_current <= decision.advance_to;
            end else begin
                rg_hits <= decision.new_hits;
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
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
