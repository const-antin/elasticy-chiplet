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

// Reassemble
interface Reassemble_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_selector;
    interface Vector#(REASSEMBLE_MAX_NUM_INPUTS, RecvCommit#(ChannelMessageBits)) recv_inputs;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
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
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) next_port <- mkDWire(tagged Invalid);
    Wire#(Bool) select_used <- mkDWire(False);
    
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) input_messages <- replicateM(mkDWire(tagged Invalid));

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(ChannelMessage) select_message <- mkWire;

    // Priority-encode the first '1' bit position in a 128-bit selector.
    function Maybe#(UInt#(8)) firstOne128(Bit#(128) x);
        let rv = tagged Invalid;
        if (x != 0) begin
            UInt#(8) pos = 0;
            Bit#(64) w64 = (x[127:64] != 0) ? x[127:64] : x[63:0];
            if (x[127:64] != 0) pos = pos + 64;
            Bit#(32) w32 = (w64[63:32] != 0) ? w64[63:32] : w64[31:0];
            if (w64[63:32] != 0) pos = pos + 32;
            Bit#(16) w16 = (w32[31:16] != 0) ? w32[31:16] : w32[15:0];
            if (w32[31:16] != 0) pos = pos + 16;
            Bit#(8) w8 = (w16[15:8] != 0) ? w16[15:8] : w16[7:0];
            if (w16[15:8] != 0) pos = pos + 8;
            Bit#(4) w4 = (w8[7:4] != 0) ? w8[7:4] : w8[3:0];
            if (w8[7:4] != 0) pos = pos + 4;
            Bit#(2) w2 = (w4[3:2] != 0) ? w4[3:2] : w4[1:0];
            if (w4[3:2] != 0) pos = pos + 2;
            if (w2[1] != 0) pos = pos + 1;
            rv = tagged Valid pos;
        end
        return rv;
    endfunction

    // Map the selected global index into a local input bucket using idx_lo/idx_hi
    // and partition_indices. If the selected bit falls outside our covered range
    // do nothing. Otherwise, find which bucket contains the selected index and
    // return the corresponding input port (from input_idx).
    function UInt#(TLog#(NUM_PORTS)) findLocalInputPort(
        UInt#(8) sel_pos,
        UInt#(8) idx_lo_val,
        UInt#(8) idx_hi_val,
        UInt#(TLog#(NUM_PORTS)) num_inputs_val,
        Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices_val
    );
        UInt#(TLog#(NUM_PORTS)) rv = 0;
        if (sel_pos >= idx_lo_val &&& sel_pos <= idx_hi_val) begin
            // compute bucket boundaries: [idx_lo] ++ partition_indices ++ [idx_hi+1]
            UInt#(8) bucket_lo = 0;
            UInt#(8) bucket_hi = 0;
            Bool bucket_found = False;
            // iterate over num_inputs buckets
            for (UInt#(32) b = 0; b < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); b = b + 1) begin
                if (b < unpack(extend(pack(num_inputs_val)))) begin
                    // bucket start
                    if (b == 0) begin
                        bucket_lo = idx_lo_val;
                    end else begin
                        UInt#(7) temp = partition_indices_val[b - 1];
                        bucket_lo = unpack(zeroExtend(pack(temp)));
                    end
                    // bucket end (inclusive)
                    if (truncate(b) == unpack(pack(num_inputs_val)) - 1) begin
                        bucket_hi = idx_hi_val;
                    end else begin
                        bucket_hi = unpack(zeroExtend(pack(partition_indices_val[b] - 1)));
                    end

                    if (!bucket_found &&& sel_pos >= bucket_lo &&& sel_pos <= bucket_hi) begin
                        // found the local bucket - map bucket index to input port
                        bucket_found = True;
                        rv = truncate(b);
                    end
                end
            end
        end
        return rv;
    endfunction

    rule compute_next_port if (!reconfiguring &&& configured == CONFIGURED &&& 
                                select_message.body matches tagged Tag_Inner .selector_tuple &&& 
                                tpl_1(selector_tuple) matches tagged Tag_Tile .selector);
        let sel_mask = truncate(selector);
        let m_sel_pos = firstOne128(sel_mask);
        `DEBUG_REASSEMBLE_DISPLAY(("m_sel_pos: ", fshow(m_sel_pos)));
        if (m_sel_pos matches tagged Valid .sel_pos) begin
            let np = findLocalInputPort(truncate(sel_pos), idx_lo, idx_hi, num_inputs, partition_indices);
            `DEBUG_REASSEMBLE_DISPLAY(("np: ", fshow(np)));
            next_port <= tagged Valid np;
            if (input_messages[np] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                    id: msg.id
                };
            end 
        end
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecvInput(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[i] <= tagged Valid unpack(msg_bits);
            endmethod
            method Bool accept();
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
            return select_used;
        endmethod
    endinterface

    interface SendCommit send ;
        method Action ack();
            select_used <= True;
            input_used <= True;
            activityWire <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        // Load configuration values from the provided snapshot when it's a Reassemble config
        if (new_config matches tagged Valid .cfg &&& cfg matches tagged Tag_Reassemble .x) begin
            // Directly write whole vectors once to avoid multiple writes in one rule
            partition_indices <= x.partition_indices;
            num_inputs <= x.num_inputs;
            idx_lo <= x.idx_lo;
            idx_hi <= x.idx_hi;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;

        // Reassemble has no internal state to snapshot/restore; return Invalid
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Reassemble ReassembleState {};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Reassemble .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule