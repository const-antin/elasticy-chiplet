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

    RWire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_locked <- mkRWire();

    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_port <- mkDWire(tagged Invalid);
    PulseWire pick_bit_now <- mkPulseWire;
    PulseWire fetch_selector_now <- mkPulseWire;

    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) input_messages <- replicateM(mkDWire(tagged Invalid));

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(ChannelMessage) select_message <- mkWire;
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
    // and partition_indices — unchanged from the previous implementation.
    function UInt#(TLog#(NUM_PORTS)) findLocalInputPort(
        UInt#(8) sel_pos,
        UInt#(8) idx_lo_val,
        UInt#(8) idx_hi_val,
        UInt#(TLog#(NUM_PORTS)) num_inputs_val,
        Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices_val
    );
        UInt#(TLog#(NUM_PORTS)) rv = 0;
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
                        rv = truncate(b);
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
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(data, out_st, et, t_st),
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
            if (firstOne128(rg_mask) matches tagged Valid .pos) begin
                let np = findLocalInputPort(pos, idx_lo, idx_hi, num_inputs, partition_indices);
                rg_locked <= tagged Valid np;
                rg_mask <= rg_mask & ~(128'b1 << pos);
                pick_bit_now.send();
            end
        end else if (!isValid(rg_locked) &&& rg_mask == 0 &&&
                     select_message.body matches tagged Tag_Inner .sel_tuple) begin
            // Fetch a fresh selector mask.
            let {sel_data, sel_st, sel_et, sel_tst} = sel_tuple;
            if (sel_data matches tagged Tag_Tile .selector) begin
                rg_mask <= truncate(selector);
                rg_st_add <= sel_st - hold_rank + 1;
                fetch_selector_now.send();
            end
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
            select_message <= unpack(msg_bits);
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
