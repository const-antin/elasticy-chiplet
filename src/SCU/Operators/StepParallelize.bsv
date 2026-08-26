import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_STEPPARALLELIZE 0
`define DEBUG_STEPPARALLELIZE_DISPLAY(args) (`DEBUG_STEPPARALLELIZE != 0 ? $display args : noAction)

// StepParallelize: split one stream into par_factor lanes, holding the
// current lane for switch_cycles[current] qualifying (st >= rank) messages
// before round-robin advancing to (current+1) % par_factor. Unlike
// Parallelize (odometer-driven, recomputes st from a fixed grid position),
// StepParallelize forwards st/t_st unchanged and uses rank purely as a
// switch-trigger threshold. switch_cycles == [1;N] degenerates to plain
// round-robin. Mirrors dfsim hwsim-df/operators/step_parallelize.rs.
//
// End handling: mirrors dfsim exactly at the boundary -- when the input
// stream ends, first flush every lane's still-held data flit (plain
// Tag_Data, no end marker riding along), then broadcast a standalone
// Tag_EndToken to every ACTIVE lane (0..par_factor-1), regardless of
// whether that lane ever held a flit (dfsim: "for o in &self.outputs { ...
// Message::End }" is unconditional over every configured output).
interface StepParallelize_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessageBits))) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef struct {
    Data      d;
    StopToken st;
    TileSt    t_st;
} StepParHeldFlit deriving (Bits, FShow, Eq);

(* synthesize *)
module mkStepParallelize#(
    Bit#(4) stage_position
    ) (StepParallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    Reg#(UInt#(8)) rg_par_factor <- mkConfigReg(2);
    Reg#(StopToken) rg_rank <- mkConfigReg(0);
    Reg#(Vector#(NUM_PORTS, UInt#(8))) rg_switch_cycles <- mkConfigReg(replicate(1));

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_current <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_hits <- mkConfigReg(0);

    Vector#(NUM_PORTS, Reg#(Maybe#(StepParHeldFlit))) held <- replicateM(mkConfigReg(tagged Invalid));
    Reg#(Bool) rg_flushing <- mkConfigReg(False);
    // Phase B of flushing: data has been drained, now broadcasting a
    // standalone Tag_EndToken to every active lane.
    Reg#(Bool) rg_end_flushing <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_flit_id <- mkRegU;

    Reg#(Vector#(NUM_PORTS, Bool)) recipients_pending <- mkConfigReg(replicate(False));
    Wire#(Vector#(NUM_PORTS, Bool)) recipients_this_cycle <- mkDWire(replicate(False));
    PulseWire compute_ran <- mkPulseWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Bool) absorb_only <- mkDWire(False);
    Wire#(Maybe#(Tuple2#(UInt#(TLog#(NUM_PORTS)), UInt#(8)))) w_next_lane_hits <- mkDWire(tagged Invalid);
    Wire#(Maybe#(Tuple2#(UInt#(TLog#(NUM_PORTS)), StepParHeldFlit))) w_new_held <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !rg_flushing &&&
                     input_message.body matches tagged Tag_Data .inner_tuple);
        let data = tpl_1(inner_tuple);
        let in_st = tpl_2(inner_tuple);
        let t_st = tpl_3(inner_tuple);

        UInt#(TLog#(NUM_PORTS)) lane = rg_current;
        UInt#(TLog#(NUM_PORTS)) pf = truncate(rg_par_factor);

        Bool qualifies = (in_st >= rg_rank);
        UInt#(8) new_hits = qualifies ? rg_hits + 1 : rg_hits;
        Bool switch_now = qualifies && (new_hits >= rg_switch_cycles[lane]);
        UInt#(TLog#(NUM_PORTS)) next_lane = switch_now ? ((lane + 1 == pf) ? 0 : lane + 1) : lane;
        UInt#(8) next_hits = switch_now ? 0 : new_hits;

        StepParHeldFlit incoming = StepParHeldFlit { d: data, st: in_st, t_st: t_st };

        w_next_lane_hits <= tagged Valid tuple2(next_lane, next_hits);
        w_new_held <= tagged Valid tuple2(lane, incoming);
        rg_flit_id <= input_message.id;

        if (held[lane] matches tagged Valid .h) begin
            Vector#(NUM_PORTS, Bool) recv = replicate(False);
            recv[lane] = True;
            recipients_pending <= recv;
            recipients_this_cycle <= recv;
            compute_ran.send();
            output_messages[lane] <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(h.d, h.st, h.t_st),
                id: input_message.id
            };
        end else begin
            absorb_only <= True;
            compute_ran.send();
        end

        `DEBUG_STEPPARALLELIZE_DISPLAY(("[%0t] StepParallelize: lane=%0d hits=%0d st=%0d",
            $time, lane, rg_hits, in_st));
    endrule

    // Phase A: drain every lane's still-held data flit (no end marker).
    rule flush if (!reconfiguring &&& configured == CONFIGURED &&& rg_flushing &&& !rg_end_flushing);
        Vector#(NUM_PORTS, Bool) recv = replicate(False);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (held[k] matches tagged Valid .h) begin
                recv[k] = True;
                output_messages[k] <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(h.d, h.st, h.t_st),
                    id: rg_flit_id
                };
            end
        end
        recipients_pending <= recv;
        recipients_this_cycle <= recv;
        compute_ran.send();
    endrule

    // Phase B: broadcast a standalone Tag_EndToken to every active lane
    // (0..par_factor-1), unconditionally -- matches dfsim's unconditional
    // "for o in &self.outputs { enqueue Message::End }", so a lane that
    // never buffered any flit still gets its terminal end marker.
    rule emit_end_token if (!reconfiguring &&& configured == CONFIGURED &&& rg_flushing &&& rg_end_flushing);
        Vector#(NUM_PORTS, Bool) recv = replicate(False);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (fromInteger(k) < rg_par_factor) begin
                recv[k] = True;
                output_messages[k] <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: rg_flit_id
                };
            end
        end
        recipients_pending <= recv;
        recipients_this_cycle <= recv;
        compute_ran.send();
    endrule

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        Vector#(NUM_PORTS, Bool) who = compute_ran ? recipients_this_cycle : recipients_pending;
        Bool all_dequeued = True;
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (who[k])
                all_dequeued = all_dequeued && (new_dequeued[k] || dequeued[k]);
        end
        Bool has_work = compute_ran || (pack(who) != 0);

        if (rg_flushing &&& !rg_end_flushing) begin
            // Phase A complete: every held flit has been ack'd. Move on to
            // broadcasting the terminal Tag_EndToken (phase B) instead of
            // finishing here.
            if (all_dequeued && has_work) begin
                rg_end_flushing <= True;
                for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                    held[k] <= tagged Invalid;
                function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                mapM_(set_false, dequeued);
                if (!compute_ran) recipients_pending <= replicate(False);
            end else if (!all_dequeued) begin
                for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                    if (who[k])
                        dequeued[k] <= new_dequeued[k] || dequeued[k];
                end
            end
        end else if (rg_flushing &&& rg_end_flushing) begin
            // Phase B complete: every active lane has ack'd its Tag_EndToken.
            if (all_dequeued && has_work) begin
                rg_flushing <= False;
                rg_end_flushing <= False;
                rg_outputs_end_token_acked[1] <= True;
                function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                mapM_(set_false, dequeued);
                if (!compute_ran) recipients_pending <= replicate(False);
            end else if (!all_dequeued) begin
                for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                    if (who[k])
                        dequeued[k] <= new_dequeued[k] || dequeued[k];
                end
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            // Bare control message, no data payload to forward or wait on
            // downstream acks for: accept it unconditionally and enter the
            // flush state machine directly (mirrors dfsim's dequeue-then-
            // terminate on Message::End).
            accept_wire <= True;
            rg_flushing <= True;
            rg_flit_id <= input_message.id;
        end else begin
            Bool done = (absorb_only || (all_dequeued && has_work));
            accept_wire <= done;
            if (done) begin
                if (w_new_held matches tagged Valid {.lane, .flit})
                    held[lane] <= tagged Valid flit;
                if (w_next_lane_hits matches tagged Valid {.nl, .nh}) begin
                    rg_current <= nl;
                    rg_hits <= nh;
                end
                function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                mapM_(set_false, dequeued);
                if (!compute_ran) recipients_pending <= replicate(False);
            end else if (!all_dequeued) begin
                for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                    if (who[k])
                        dequeued[k] <= new_dequeued[k] || dequeued[k];
                end
            end
        end
    endrule

    function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer k);
        return (interface SendCommit;
            method Action ack();
                new_dequeued[k] <= True;
            endmethod
            method Maybe#(ChannelMessageBits) dataout();
                Maybe#(ChannelMessage) r = tagged Invalid;
                if (!dequeued[k]) r = output_messages[k];
                return fmap(pack, r);
            endmethod
        endinterface);
    endfunction

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface send = genWith(mkSendInterface);

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_StepParallelize .x) begin
            rg_par_factor <= x.par_factor;
            rg_rank <= x.rank;
            rg_switch_cycles <= x.switch_cycles;
            rg_current <= 0;
            rg_hits <= 0;
            rg_flushing <= False;
            rg_end_flushing <= False;
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                held[k] <= tagged Invalid;
            recipients_pending <= replicate(False);
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            configured <= CONFIGURED;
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
