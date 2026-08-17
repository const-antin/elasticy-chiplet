import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_REASSEMBLE
    `define DEBUG_REASSEMBLE_DISPLAY(args) $display args
`else
    `define DEBUG_REASSEMBLE_DISPLAY(args) ;
`endif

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
    Reg#(Bit#(128)) rg_mask <- mkReg(0);
    Reg#(Maybe#(UInt#(TLog#(NUM_PORTS)))) rg_locked <- mkReg(tagged Invalid);
    Reg#(StopToken) rg_st_add <- mkReg(0);

    // Sticky per-local-port "this port's own stream has delivered its final
    // (et=1) flit" bits. Used (together with num_inputs) to gate
    // all_outputs_end_token_dequeued so it only fires once EVERY port that is
    // actually in use has individually ended -- not just the first one that
    // happens to drain to completion. Ports can structurally finish at
    // different selector iterations (whichever global bit each covers can
    // stop being selected earlier than others), so latching "done" on the
    // first et=1 forwarded to output would under-report how much work
    // remains and could let the SCU controller reconfigure/tear down this
    // unit while other locked ports still have pending data.
    Reg#(Bit#(REASSEMBLE_MAX_NUM_INPUTS)) rg_ports_ended <- mkReg(0);
    RWire#(UInt#(TLog#(NUM_PORTS))) next_port_ended <- mkRWire();

    // Sticky "the selector channel itself has delivered its own final
    // flit" latch -- see rg_definitively_done below.
    Reg#(Bool) rg_sel_ended <- mkReg(False);

    // Sticky "no further port can ever be selected again" latch, set once
    // in `compute` (see the branch below) and OR'd into
    // all_outputs_end_token_dequeued(). A plain Reg, not a port of the
    // rg_outputs_end_token_acked CReg below, just to keep this independent
    // of that CReg's existing port-ordering contract with ack().
    Reg#(Bool) rg_definitively_done <- mkReg(False);

    RWire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_locked <- mkRWire();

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
    function Maybe#(UInt#(8)) firstOne128(Bit#(128) x);
        let rv = tagged Invalid;
        if (x != 0) begin
            UInt#(8) pos = 0;
            Bit#(64) w64 = (x[63:0] != 0) ? x[63:0] : x[127:64];
            if (x[63:0] == 0) pos = pos + 64;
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
                        UInt#(7) temp = partition_indices_val[b - 1];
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

    // Single-bit mask for local port `p` (p is always < REASSEMBLE_MAX_NUM_INPUTS
    // by construction of findLocalInputPort's bucket search above).
    function Bit#(REASSEMBLE_MAX_NUM_INPUTS) portBit(UInt#(TLog#(NUM_PORTS)) p);
        Bit#(REASSEMBLE_MAX_NUM_INPUTS) m = 1 << p;
        return m;
    endfunction

    // Bitmask with exactly the low `n` bits set -- used to mask off unused
    // (never-configured) local input ports when checking "have all active
    // ports ended".
    function Bit#(REASSEMBLE_MAX_NUM_INPUTS) activeMask(UInt#(TLog#(NUM_PORTS)) n);
        Bit#(REASSEMBLE_MAX_NUM_INPUTS) m = 0;
        for (Integer b = 0; b < valueOf(REASSEMBLE_MAX_NUM_INPUTS); b = b + 1) begin
            if (fromInteger(b) < n) m[b] = 1;
        end
        return m;
    endfunction

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (rg_locked matches tagged Valid .lp &&&
            input_messages[lp] matches tagged Valid .msg &&&
            msg.body matches tagged Tag_Inner .inner_tuple) begin
            // Drain the locked port; promote st on the boundary flit that
            // releases the lock (or on the port's own End).
            let {data, st, et, t_st} = inner_tuple;
            Bool boundary = (st >= hold_rank) || (et == 1);
            StopToken out_st = boundary ? (st + rg_st_add) : st;
            EndToken et_out = 0;
            if (rg_sel_ended) begin
                et_out = et;
            end
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(data, out_st, et_out, t_st),
                id: msg.id
            };
            next_port <= tagged Valid lp;
            if (boundary) next_locked.wset(tagged Invalid);
            if (et == 1) next_port_ended.wset(lp);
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
                rg_mask <= rg_mask & ~(128'b1 << pos);
            end
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&&
                     select_message matches tagged Valid .sel_msg &&&
                     sel_msg.body matches tagged Tag_Inner .sel_tuple) begin
            // Fetch a fresh selector mask.
            let {sel_data, sel_st, sel_et, sel_tst} = sel_tuple;
            if (sel_data matches tagged Tag_Tile .selector) begin
                rg_mask <= truncate(selector);
                rg_st_add <= sel_st - hold_rank + 1;
                // Latch (sticky) whether this was the selector channel's own
                // final flit. Needed for the definitive completion check
                // below: once the selector itself has ended AND the mask it
                // last delivered is fully consumed, NO further port can ever
                // be selected again -- this is what actually closes the
                // "configured port that's never selected" hole (see the
                // branch below), since that port's own rg_ports_ended bit
                // can otherwise never be set.
                rg_sel_ended <= rg_sel_ended || (sel_et == 1);
                fetch_selector_now.send();
            end
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&& rg_sel_ended) begin
            // Definitive completion, independent of rg_ports_ended: the
            // selector channel has delivered its own final flit
            // (rg_sel_ended) and every bit of the last mask it ever sent
            // has been fully consumed (rg_mask == 0), and we're not
            // mid-drain of whatever was locked last (the first `if` above
            // didn't match) -- so no further port can EVER be selected
            // again. This holds even for a port that is configured (counted
            // in num_inputs) but never once selected by any mask over this
            // config's whole lifetime, whose own bit in rg_ports_ended can
            // therefore never be set. Without this, such a port would make
            // ack()'s rg_ports_ended check permanently unsatisfiable, and
            // since ReconfigurableMetaUnit.bsv ANDs
            // all_outputs_end_token_dequeued() into the MU-wide done
            // signal, that hangs the whole MU.
            //
            // Tests the LIVE condition directly (no delayed/latched proxy
            // register): this is safe now that select_message is a
            // mkDWire-backed Maybe (see its declaration) rather than a
            // mkWire with an implicit per-cycle write requirement, so
            // `compute` can fire and evaluate this branch on every cycle,
            // including cycles with no selector traffic at all -- which is
            // exactly the "genuinely idle" cycle this branch needs to
            // observe. rg_mask == 0 here is this cycle's CURRENT value
            // (branch C's write above takes effect next cycle), so this
            // cannot fire on the same cycle a non-empty mask is freshly
            // fetched -- only once it (and any lock) has actually drained.
            //
            // This must live here (inside `compute`, gated only on
            // registers `compute` already owns) rather than in a separate
            // rule or inside ack(): the condition can become true on a
            // cycle with no output to ack at all, and a separate rule
            // reading rg_locked creates a genuine scheduling cycle with
            // ack()'s conditional write to rg_locked (confirmed by bsc:
            // "the condition of rule `drain_output` depends on the firing
            // of that rule" through send_ack's enable -> send_dataout's
            // return value). Writes rg_definitively_done (a plain Reg, not
            // a CReg port) -- see that register's declaration for why.
            rg_definitively_done <= True;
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
            Bit#(REASSEMBLE_MAX_NUM_INPUTS) ports_ended_next = rg_ports_ended;
            if (next_port_ended.wget() matches tagged Valid .p) begin
                ports_ended_next = rg_ports_ended | portBit(p);
                rg_ports_ended <= ports_ended_next;
            end
            if (maybe_channel_inner_stream_end(output_message) &&&
                (ports_ended_next & activeMask(num_inputs)) == activeMask(num_inputs)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            input_used <= True;
            if (next_locked.wget() matches tagged Valid .v) begin
                rg_locked <= v;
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
            rg_ports_ended <= 0;
            rg_sel_ended <= False;
            rg_definitively_done <= False;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1] || rg_definitively_done;
    endmethod
endmodule
