import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_PARALLELIZE 0
`define DEBUG_PARALLELIZE_DISPLAY(args) (`DEBUG_PARALLELIZE != 0 ? $display args : noAction)

// Parallelize: split one stream into par_factor lanes, walking an odometer
// over the logical tile grid [grid_rows, grid_cols]. Tile i of a row goes to
// lane (i % par_factor). The emitted physical st is the odometer offset:
// 0 inside a row, 1 when the lane's row slice ends (i + pf >= cols), and
// t_st + 2 at the final corner. t_st is forwarded unchanged.
// Mirrors dfsim hwsim-df/operators/parallelize.rs.
//
// End handling: dfsim broadcasts an out-of-band Message::End to every
// configured lane unconditionally, regardless of whether that lane ever
// carried data. Each lane here buffers its most recent flit and releases it
// when the lane's next flit arrives (so the lane's true final `st` is known
// before it's sent); when the input stream ends, flushing happens in two
// sequential sub-phases so the two message kinds never contend for the same
// output wire in one cycle: first every lane's held data flit (if any) is
// flushed as a plain Tag_Data, then a separate Tag_EndToken is sent to every
// active lane (whether or not it ever held data), mirroring dfsim's
// unconditional per-output Message::End.
interface Parallelize_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessageBits))) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef struct {
    Data      d;
    StopToken st;
    TileSt    t_st;
} ParHeldFlit deriving (Bits, FShow, Eq);

(* synthesize *)
module mkParallelize#(
    Bit#(4) stage_position
    ) (Parallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkConfigReg(replicate(False));

    // Config
    Reg#(UInt#(8))  rg_par_factor <- mkConfigReg(2);
    Reg#(UInt#(16)) rg_grid_rows  <- mkConfigReg(1);
    Reg#(UInt#(16)) rg_grid_cols  <- mkConfigReg(1);

    // Odometer state: column index i (0..cols), row index j (0..rows)
    Reg#(UInt#(16)) rg_i <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_j <- mkConfigReg(0);

    // Per-lane held flit (most recent tile routed to that lane)
    Vector#(NUM_PORTS, Reg#(Maybe#(ParHeldFlit))) held <- replicateM(mkConfigReg(tagged Invalid));
    Reg#(Bool) rg_flushing <- mkConfigReg(False);
    Reg#(Bool) rg_ending <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_flit_id <- mkRegU;

    // Multi-recipient tracking (flush emits on several lanes at once)
    Reg#(Vector#(NUM_PORTS, Bool)) recipients_pending <- mkConfigReg(replicate(False));
    Wire#(Vector#(NUM_PORTS, Bool)) recipients_this_cycle <- mkDWire(replicate(False));
    PulseWire compute_ran <- mkPulseWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Bool) absorb_only <- mkDWire(False);
    Wire#(Maybe#(Tuple2#(UInt#(16), UInt#(16)))) w_next_ij <- mkDWire(tagged Invalid);
    Wire#(Maybe#(Tuple2#(UInt#(TLog#(NUM_PORTS)), ParHeldFlit))) w_new_held <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // ------------------------------------------------------------------
    // Normal operation: route the incoming flit to its odometer lane,
    // emitting the lane's previously held flit (if any).
    // ------------------------------------------------------------------
    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !rg_flushing &&&
                     input_message.body matches tagged Tag_Data .inner_tuple);
        let inner_data = tpl_1(inner_tuple);
        let in_st = tpl_2(inner_tuple);
        let t_st = tpl_3(inner_tuple);

        // Odometer step (dfsim step_odometer)
        UInt#(16) pf = extend(rg_par_factor);
        UInt#(16) lane_wide = rg_i % pf;
        UInt#(TLog#(NUM_PORTS)) lane = truncate(lane_wide);

        StopToken out_st = 0;
        if (rg_i + pf >= rg_grid_cols) begin
            out_st = 1;
            if (rg_j + 1 == rg_grid_rows)
                out_st = unpack(pack(t_st)) + 2;
        end
        UInt#(16) j_new = (rg_i + 1 == rg_grid_cols)
                              ? ((rg_j + 1 == rg_grid_rows) ? 0 : rg_j + 1)
                              : rg_j;
        UInt#(16) i_new = (rg_i + 1 == rg_grid_cols) ? 0 : rg_i + 1;

        ParHeldFlit incoming = ParHeldFlit { d: inner_data, st: out_st, t_st: t_st };

        w_next_ij <= tagged Valid tuple2(i_new, j_new);
        w_new_held <= tagged Valid tuple2(lane, incoming);
        rg_flit_id <= input_message.id;

        if (held[lane] matches tagged Valid .h) begin
            // Emit the lane's held flit; the new flit replaces it on ack.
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
            // Lane's first flit: absorb without emitting anything.
            absorb_only <= True;
            compute_ran.send();
        end

        `DEBUG_PARALLELIZE_DISPLAY(("[%0t] Parallelize: i=%0d j=%0d lane=%0d out_st=%0d t_st=%0d",
            $time, rg_i, rg_j, lane, out_st, t_st));
    endrule

    // ------------------------------------------------------------------
    // Flush: the stream ended; release every lane's held flit.
    // ------------------------------------------------------------------
    rule flush if (!reconfiguring &&& configured == CONFIGURED &&& rg_flushing);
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

    // Second flush sub-phase: once every held data flit has been drained,
    // send a bare Tag_EndToken to every active lane -- not just lanes that
    // happened to hold data -- matching dfsim's unconditional per-output
    // Message::End.
    rule emit_end_token if (!reconfiguring &&& configured == CONFIGURED &&& rg_ending);
        Vector#(NUM_PORTS, Bool) recv = replicate(False);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (active_local_outputs[k]) begin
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

        if (rg_ending) begin
            // Ending completes when every active lane acked its Tag_EndToken.
            if (all_dequeued && has_work) begin
                rg_ending <= False;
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
        end else if (rg_flushing) begin
            // Data-flush sub-phase completes when every recipient acked its
            // held flit (or immediately, if no lane ever held one); then move
            // on to the end-broadcast sub-phase.
            if (all_dequeued && has_work) begin
                rg_flushing <= False;
                rg_ending <= True;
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
        end else if (input_message.body matches tagged Tag_EndToken) begin
            // Bare control message: no data payload to forward or downstream
            // ack to wait on (has_work/done would never go true on a pure
            // End-only cycle, deadlocking entry into the flush phases).
            // Accept it unconditionally and enter the flush state machine
            // directly, mirroring dfsim's dequeue-then-terminate on
            // Message::End.
            accept_wire <= True;
            rg_flushing <= True;
            rg_flit_id <= input_message.id;
        end else begin
            Bool absorbing = absorb_only;
            Bool done = (absorbing || (all_dequeued && has_work));
            accept_wire <= done;
            if (done) begin
                if (w_new_held matches tagged Valid {.lane, .flit})
                    held[lane] <= tagged Valid flit;
                if (w_next_ij matches tagged Valid {.ni, .nj}) begin
                    rg_i <= ni;
                    rg_j <= nj;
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
                if (!dequeued[k]) begin
                    r = output_messages[k];
                end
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
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Parallelize .x) begin
            rg_par_factor <= x.par_factor;
            rg_grid_rows  <= x.grid_rows;
            rg_grid_cols  <= x.grid_cols;
            rg_i <= 0;
            rg_j <= 0;
            rg_flushing <= False;
            rg_ending <= False;
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                held[k] <= tagged Invalid;
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
            for (UInt#(32) k = 0; k < fromInteger(valueOf(NUM_PORTS)); k = k + 1) begin
                if (x.output_idx[k] matches tagged Valid .v2 &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                    local_active[count] = True;
                    count = count + 1;
                end
            end
            active_local_outputs <= local_active;
            recipients_pending <= replicate(False);
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            active_local_outputs <= replicate(False);
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
