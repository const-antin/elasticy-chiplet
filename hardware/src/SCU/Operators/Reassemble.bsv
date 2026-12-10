import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_REASSEMBLE 0
`define DEBUG_REASSEMBLE_DISPLAY(args) (`DEBUG_REASSEMBLE != 0 ? $display args : noAction)

// Reassemble: reads a 128-bit multi-hot selector bitmask, and for EVERY set
// bit (ascending), resolves the local input port and locks onto it, forwarding
// every message from that port (with st += st_add applied only on the
// boundary flit where st|et satisfies hold_rank) until the boundary flit or
// an End is seen, then advances to the next set bit. Once the mask is
// exhausted, waits for the next selector tile. Mirrors dfsim
// hwsim-df/operators/reassemble.rs's per-port lock-and-drain semantics.
interface Reassemble_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_selector;
    interface Vector#(REASSEMBLE_MAX_NUM_INPUTS, RecvCommit#(ChannelMessageBits)) recv_inputs;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkReassemble#(
    Bit#(4) stage_position
    ) (Reassemble_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(TLog#(NUM_PORTS))) num_inputs <- mkReg(0);
    Reg#(UInt#(8)) idx_lo <- mkReg(0);
    Reg#(UInt#(8)) idx_hi <- mkReg(0);
    Reg#(Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION)))) partition_indices <- mkReg(replicate(0));
    Reg#(StopToken) hold_rank <- mkReg(0);

    // Multi-hot sequential lock-and-drain state.
    Reg#(Bit#(256)) rg_mask <- mkReg(0);
    Reg#(Maybe#(UInt#(TLog#(NUM_PORTS)))) rg_locked <- mkReg(tagged Invalid);
    Reg#(StopToken) rg_st_add <- mkReg(0);

    // Sticky "the selector channel itself has delivered its own final
    // flit" latch. Once this is true AND the last mask it ever sent has
    // been fully consumed (rg_mask == 0) AND we're not mid-drain of
    // whatever was locked last (rg_locked invalid), no further port can
    // EVER be selected again -- this is both necessary and sufficient for
    // "Reassemble is done" (mirrors dfsim reassemble.rs's `ended.iter().all()
    // && sel_ended` check, specialized to this module's sequential
    // lock-and-drain design: a configured-but-never-selected port's own
    // End is allowed to sit unconsumed upstream rather than requiring this
    // unit to visit every port explicitly).
    Reg#(Bool) rg_sel_ended <- mkReg(False);

    // Set once the completion condition above is reached; a dedicated rule
    // (see `emit_final_end`) then holds a single terminal Tag_EndToken
    // stable on `output_message` every cycle until SendCommit.ack() actually
    // consumes it, using this cycle's `select_message.id` latched below.
    Reg#(Bool) rg_ending <- mkReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    // Clear-on-ack path: the `if (rg_ending)` branch in `compute` proposes
    // clearing this every cycle it fires, but only `send.ack()` (the actual
    // consumer) commits it, so backpressure re-offers the same terminal
    // token while genuine consumption stops it instead of resending forever.
    RWire#(Bool) next_ending <- mkRWire();

    RWire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_locked <- mkRWire();
    // Set (independent of `input_used`/`ack()`) when a locked port's own
    // stream delivers Tag_EndToken instead of more data -- a pure
    // control-only event with no data to forward that cycle, so it can't
    // route through the ack()-driven `input_used` path (see `accept()`
    // below and the analogous fix in Deparallelize.bsv/Parallelize.bsv this
    // session for the same "pure End-only cycle" deadlock shape).
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) w_consuming_port <- mkDWire(tagged Invalid);

    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_port <- mkDWire(tagged Invalid);
    PulseWire pick_bit_now <- mkPulseWire;
    PulseWire fetch_selector_now <- mkPulseWire;

    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) input_messages <- replicateM(mkDWire(tagged Invalid));

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    // Deliberately Maybe#(...) via mkDWire, NOT a plain mkWire: a plain
    // Wire#(t)'s read carries an implicit "was this written THIS cycle"
    // condition, and that condition was the actual root cause of an earlier,
    // more serious bug in this module's history (see git blame / the task
    // report) -- `compute`'s -aggressive-conditions-derived CAN_FIRE
    // implicitly required (branch_A_cond || branch_B_cond ||
    // select_message-was-written) because select_message was read (bare,
    // via mkWire) only in branch C's guard. That made `compute` structurally
    // unable to fire AT ALL on a cycle where the unit is genuinely idle
    // (not locked, mask empty) with no selector traffic arriving that same
    // cycle -- exactly the state a correct "everything's done" check needs
    // to observe live. A workaround that latched an idle+mask-empty flag
    // ONE CYCLE DELAYED (the only idle state reachable, since it's the one
    // immediately following a fetch) compiled and even passed its own test,
    // but was actually a premature-completion bug: right after a fetch the
    // mask is freshly populated and about to be drained, not empty, so the
    // delayed flag reported "done" while real data was still in flight.
    // mkDWire has an explicit always-valid default (tagged Invalid) and no
    // such implicit per-cycle write requirement, so `compute` can now
    // freely fire and test the LIVE "idle, mask empty, selector ended"
    // condition every single cycle, with no delay and no implicit
    // fire-ability coupling to whether a selector tile happens to arrive
    // that same cycle.
    Wire#(Maybe#(ChannelMessage)) select_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // Priority-encode the LOWEST '1' bit position in a 128-bit selector, i.e.
    // ascending order (mirrors dfsim's `remaining.trailing_zeros()` loop in
    // hwsim-df/operators/reassemble.rs). At each halving step we prefer the
    // LOWER half when it has any bit set, only falling back to (and
    // offsetting into) the upper half when the lower half is entirely zero.
    function Maybe#(UInt#(8)) firstOne128(Bit#(256) x);
        let rv = tagged Invalid;
        if (x != 0) begin
            UInt#(8) pos = 0;
            Bit#(128) w128=(x[127:0]!=0)?x[127:0]:x[255:128];
            if(x[127:0]==0) pos=128;
            Bit#(64) w64=(w128[63:0]!=0)?w128[63:0]:w128[127:64];
            if(w128[63:0]==0) pos=pos+64;
            Bit#(32) w32 = (w64[31:0] != 0) ? w64[31:0] : w64[63:32];
            if (w64[31:0] == 0) pos = pos + 32;
            Bit#(16) w16 = (w32[15:0] != 0) ? w32[15:0] : w32[31:16];
            if (w32[15:0] == 0) pos = pos + 16;
            Bit#(8) w8 = (w16[7:0] != 0) ? w16[7:0] : w16[15:8];
            if (w16[7:0] == 0) pos = pos + 8;
            Bit#(4) w4 = (w8[3:0] != 0) ? w8[3:0] : w8[7:4];
            if (w8[3:0] == 0) pos = pos + 4;
            Bit#(2) w2 = (w4[1:0] != 0) ? w4[1:0] : w4[3:2];
            if (w4[1:0] == 0) pos = pos + 2;
            if (w2[0] == 0) pos = pos + 1;
            rv = tagged Valid pos;
        end
        return rv;
    endfunction

    // Map a selected global index into a local input bucket using idx_lo/idx_hi
    // and partition_indices. Returns `tagged Invalid` when `sel_pos` falls
    // outside this Reassemble's covered [idx_lo, idx_hi] range or otherwise
    // matches no bucket -- idx_lo/idx_hi exist specifically so a Reassemble
    // can cover a sub-range of a larger, shared global selector, so foreign
    // (out-of-range) set bits are expected traffic, not an edge case. This
    // must NOT be conflated with "bucket 0 matched" (both used to return
    // plain `0`): in the multi-hot rewrite, every set bit in the mask gets
    // processed, so a foreign bit silently defaulting to local port 0 would
    // spuriously lock onto and drain a real tile from that port on every
    // single foreign selector iteration -- silent data corruption, not just
    // a one-off spurious read like in the old single-bit design.
    function Maybe#(UInt#(TLog#(NUM_PORTS))) findLocalInputPort(
        UInt#(8) sel_pos,
        UInt#(8) idx_lo_val,
        UInt#(8) idx_hi_val,
        UInt#(TLog#(NUM_PORTS)) num_inputs_val,
        Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices_val
    );
        Maybe#(UInt#(TLog#(NUM_PORTS))) rv = tagged Invalid;
        if (sel_pos >= idx_lo_val &&& sel_pos <= idx_hi_val) begin
            UInt#(8) bucket_lo = 0;
            UInt#(8) bucket_hi = 0;
            Bool bucket_found = False;
            for (UInt#(32) b = 0; b < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); b = b + 1) begin
                if (b < unpack(extend(pack(num_inputs_val)))) begin
                    if (b == 0) begin
                        bucket_lo = idx_lo_val;
                    end else begin
                        UInt#(8) temp = partition_indices_val[b - 1];
                        bucket_lo = unpack(zeroExtend(pack(temp)));
                    end
                    if (truncate(b) == unpack(pack(num_inputs_val)) - 1) begin
                        bucket_hi = idx_hi_val;
                    end else begin
                        bucket_hi = unpack(zeroExtend(pack(partition_indices_val[b] - 1)));
                    end
                    if (!bucket_found &&& sel_pos >= bucket_lo &&& sel_pos <= bucket_hi) begin
                        bucket_found = True;
                        rv = tagged Valid truncate(b);
                    end
                end
            end
        end
        return rv;
    endfunction

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (rg_ending) begin
            // Terminal Tag_EndToken: hold it stable on the output wire
            // every cycle until SendCommit.ack() actually consumes it.
            // output_message is a DWire and reverts to Invalid unless
            // re-driven every cycle -- a one-shot emission here would
            // silently drop the end token under backpressure (the bug
            // class found and fixed in Deparallelize.bsv/Partition.bsv
            // earlier this session). Lives inside `compute` rather than a
            // separate rule per the scheduling-cycle note further down
            // (a separate rule needing rg_locked's post-ack() value here
            // would recreate the same conflict already diagnosed once).
            next_ending.wset(False);
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: rg_final_id
            };
        end else if (rg_locked matches tagged Valid .lp &&&
            input_messages[lp] matches tagged Valid .msg &&&
            msg.body matches tagged Tag_Data .inner_tuple) begin
            // Drain the locked port; promote st on the boundary flit that
            // releases the lock.
            let data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st = tpl_3(inner_tuple);
            Bool boundary = (st >= hold_rank);
            StopToken out_st = boundary ? (st + rg_st_add) : st;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(data, out_st, t_st),
                id: msg.id
            };
            next_port <= tagged Valid lp;
            if (boundary) next_locked.wset(tagged Invalid);
        end else if (rg_locked matches tagged Valid .lp &&&
            input_messages[lp] matches tagged Valid .msg &&&
            msg.body matches tagged Tag_EndToken) begin
            // dfsim: "the drain stops ... when the port produces an
            // in-band Message::End" -- the locked port's own stream ended
            // before ever hitting a boundary flit. Consume it and release
            // the lock (move on to the next selector bit); nothing is
            // forwarded downstream for this event alone (this port's own
            // stream ending doesn't necessarily mean Reassemble's OUTPUT
            // stream is ending -- other ports/bits may still have data).
            // Without this branch `compute` has no case that matches a
            // locked port showing Tag_EndToken instead of Tag_Data, so
            // rg_locked would never clear and the whole state machine
            // would deadlock permanently on this port's End.
            next_locked.wset(tagged Invalid);
            w_consuming_port <= tagged Valid lp;
        end else if (!isValid(rg_locked) &&& rg_mask != 0) begin
            // Between drains: pick the next set bit and lock onto its port.
            // No data forwarded this cycle; consumed via its own pulse
            // (mirrors AR_Random's control-input consumption), decoupled
            // from the data-ack path since there is no output to ack yet.
            //
            // The bit is cleared from rg_mask unconditionally, whether or
            // not it resolves to a local port: a foreign bit (outside
            // [idx_lo, idx_hi], or otherwise unmatched) belongs to a
            // different Reassemble sharing this same global selector, and
            // must be dropped here rather than defaulting onto local port 0
            // (see findLocalInputPort's comment). Only a resolved bit
            // actually locks onto a port.
            if (firstOne128(rg_mask) matches tagged Valid .pos) begin
                if (findLocalInputPort(pos, idx_lo, idx_hi, num_inputs, partition_indices) matches tagged Valid .np) begin
                    rg_locked <= tagged Valid np;
                    pick_bit_now.send();
                end
                rg_mask <= rg_mask & ~(256'b1 << pos);
            end
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&&
                     select_message matches tagged Valid .sel_msg &&&
                     sel_msg.body matches tagged Tag_Data .sel_tuple) begin
            // Fetch a fresh selector mask.
            let sel_data = tpl_1(sel_tuple); let sel_st = tpl_2(sel_tuple); let sel_tst = tpl_3(sel_tuple);
            if (sel_data matches tagged Tag_Tile .selector) begin
                rg_mask <= truncate(selector);
                rg_st_add <= sel_st - hold_rank + 1;
                fetch_selector_now.send();
            end
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&& !rg_sel_ended &&&
                     select_message matches tagged Valid .sel_msg &&&
                     sel_msg.body matches tagged Tag_EndToken) begin
            // The selector channel itself delivered its own final flit.
            // Latch it (persistent -- read by the "definitive completion"
            // branch below on a later cycle) and consume it via the same
            // pulse used for a fresh mask fetch, since both are "we just
            // consumed whatever select_message currently holds" events.
            rg_sel_ended <= True;
            rg_final_id <= sel_msg.id;
            fetch_selector_now.send();
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&& rg_sel_ended &&& !rg_outputs_end_token_acked[0]) begin
            // Definitive completion: the selector channel has delivered its
            // own final flit (rg_sel_ended) and every bit of the last mask
            // it ever sent has been fully consumed (rg_mask == 0), and
            // we're not mid-drain of whatever was locked last (the first
            // `if` above didn't match) -- so no further port can EVER be
            // selected again. This holds even for a port that is configured
            // (counted in num_inputs) but never once selected by any mask
            // over this config's whole lifetime -- such a port's own
            // upstream End may be left unconsumed, which is fine since
            // nothing will ever read from it again. Without this branch,
            // waiting on every individual port's End (as dfsim's reference
            // loop literally does) would make completion permanently
            // unsatisfiable for such a port, and since
            // ReconfigurableMetaUnit.bsv ANDs all_outputs_end_token_dequeued()
            // into the MU-wide done signal, that would hang the whole MU.
            //
            // Tests the LIVE condition directly (no delayed/latched proxy
            // register): this is safe now that select_message is a
            // mkDWire-backed Maybe (see its declaration) rather than a
            // mkWire with an implicit per-cycle write requirement, so
            // `compute` can fire and evaluate this branch on every cycle,
            // including cycles with no selector traffic at all -- which is
            // exactly the "genuinely idle" cycle this branch needs to
            // observe. rg_mask == 0 here is this cycle's CURRENT value (an
            // earlier branch's write above takes effect next cycle), so
            // this cannot fire on the same cycle a non-empty mask is
            // freshly fetched -- only once it (and any lock) has actually
            // drained.
            //
            // This must live here (inside `compute`, gated only on
            // registers `compute` already owns) rather than in a separate
            // rule or inside ack(): the condition can become true on a
            // cycle with no output to ack at all, and a separate rule
            // reading rg_locked creates a genuine scheduling cycle with
            // ack()'s conditional write to rg_locked (confirmed by bsc:
            // "the condition of rule `drain_output` depends on the firing
            // of that rule" through send_ack's enable -> send_dataout's
            // return value). Sets rg_ending, which the `if (rg_ending)`
            // branch at the top of this same rule then uses to hold the
            // real terminal Tag_EndToken stable on the output every cycle
            // until it's actually acked.
            rg_ending <= True;
        end
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecvInput(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[i] <= tagged Valid unpack(msg_bits);
            endmethod
            method Bool accept();
                // NOTE: `&&&`-chained pattern guards (e.g. `x &&& y matches
                // tagged Valid .p &&& ...`) are only legal inside an `if`/rule
                // guard, not directly in a `return` expression -- bsc rejects
                // that with a parse error. Route through an `if` instead,
                // mirroring the pre-rewrite accept() below.
                Bool rv = False;
                if (input_used &&& next_port matches tagged Valid .p &&& fromInteger(i) == p) begin
                    rv = True;
                end else if (input_used && maybe_channel_inner_stream_end(output_message)) begin
                    rv = True;
                end else if (w_consuming_port matches tagged Valid .p &&& fromInteger(i) == p) begin
                    // Pure control-only consumption: the locked port's own
                    // Tag_EndToken is being absorbed this cycle with no
                    // data forwarded, so it can't route through the
                    // input_used/ack() path above (nothing to ack yet).
                    rv = True;
                end
                return rv;
            endmethod
        endinterface);
    endfunction
    interface recv_inputs = genWith(mkRecvInput);

    interface RecvCommit recv_selector;
        method Action datain(ChannelMessageBits msg_bits);
            select_message <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return fetch_selector_now;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            // Reaching here with output_message == Tag_EndToken is only
            // possible once `rg_ending` gated the emission (see `compute`),
            // which itself only happens once the "definitive completion"
            // condition (selector ended, mask/lock drained) has already
            // been verified -- no further completeness check needed here.
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            input_used <= True;
            if (next_locked.wget() matches tagged Valid .v) begin
                rg_locked <= v;
            end
            if (next_ending.wget() matches tagged Valid .v) begin
                rg_ending <= v;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .cfg &&& cfg matches tagged Tag_Reassemble .x) begin
            partition_indices <= x.partition_indices;
            num_inputs <= x.num_inputs;
            idx_lo <= x.idx_lo;
            idx_hi <= x.idx_hi;
            hold_rank <= x.hold_rank;
            rg_mask <= 0;
            rg_locked <= tagged Invalid;
            rg_st_add <= 0;
            rg_sel_ended <= False;
            rg_ending <= False;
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
