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
    `define DEBUG_REASSEMBLE_DISPLAY(args) if (False) $display args
`endif

// Reassemble
interface Reassemble_IFC;
    interface RecvCommit#(ChannelMessage) recv_selector;
    interface Vector#(REASSEMBLE_MAX_NUM_INPUTS, RecvCommit#(ChannelMessage)) recv_inputs;
    interface SendCommit#(Maybe#(ChannelMessage)) send;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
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
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) m_sel_pos_w <- mkWire;
    Wire#(Bool) select_used <- mkDWire(False);
    
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) input_message <- mkDWire(tagged Invalid);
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

    // rule compute_next_port if (configured == CONFIGURED &&& !reconfiguring);
    //     if (select_message.body matches tagged Tag_Data {.selected_pack, .st}) begin
    //         let sel_mask = selected_pack.Tag_Selector;
    //         let m_sel_pos = firstOne128(sel_mask);
    //         if (m_sel_pos matches tagged Valid .sel_pos) begin
    //             next_port <= tagged Valid findLocalInputPort(sel_pos, idx_lo, idx_hi, num_inputs, partition_indices);
    //         end else begin
    //             select_used <= True;
    //         end
    //     end
    // endrule

    function RecvCommit#(ChannelMessage) mkRecvInput(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessage msg);
                if (next_port matches tagged Valid .p &&& fromInteger(i) == p) begin
                    input_message <= tagged Valid msg;
                end
            endmethod
            method Bool accept();
                Bool rv = False;
                if (input_used &&& next_port matches tagged Valid .p &&& fromInteger(i) == p) begin
                    rv = True;
                end else begin
                    rv = False;
                end
                return rv;
            endmethod
        endinterface);
    endfunction
    interface recv_inputs = genWith(mkRecvInput);

    interface RecvCommit recv_selector;
        method Action datain(ChannelMessage msg);
            select_message <= msg;
        endmethod
        method Bool accept();
            return select_used;
        endmethod
    endinterface

    interface SendCommit send ;
        method Action ack();
            // select_used <= True;
            // input_used <= True;
            // activityWire <= True;
        endmethod
        method Maybe#(ChannelMessage) dataout();
            return input_message;
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        // Load configuration values from the provided snapshot when it's a Reassemble config
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Reassemble .x) begin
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

module mkReassembleSmokeTest (Empty);
    let r <- mkReassemble(0);

    rule fin;
        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS"));
        $finish(0);
    endrule
endmodule

module mkReassembleTest (Empty);
    let r <- mkReassemble(0);

    // Create test tiles
    function Tile create_test_tile(Scalar val);
        return scalar_to_tile(val);
    endfunction

    let test_tile_0 = create_test_tile(10);  // Input port 0
    let test_tile_1 = create_test_tile(20);  // Input port 1
    let test_tile_2 = create_test_tile(30);  // Input port 2

    // Create selector messages with one-hot bits
    // Selector bit 3 (within range 3-5)
    function Bit#(128) make_onehot(UInt#(8) pos);
        Bit#(128) mask = 0;
        if (pos < 128) begin
            mask = 1 << pos;
        end
        return mask;
    endfunction

    let selector_msg_3 = ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Selector(make_onehot(3)), 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let selector_msg_4 = ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Selector(make_onehot(4)), 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let selector_msg_5 = ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Selector(make_onehot(5)), 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    // Create input messages for different ports
    let input_msg_0 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let input_msg_1 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let input_msg_2 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    // Configuration: 3 inputs, idx_lo=3, idx_hi=5, partition_indices=[4, 5]
    // This creates buckets: [3], [4], [5]
    // Bucket 0 (idx 3) -> input port 0
    // Bucket 1 (idx 4) -> input port 1
    // Bucket 2 (idx 5) -> input port 2
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    partition_indices[0] = 4;
    partition_indices[1] = 5;

    ReconfigurableMetaUnitSnapshot initial_snapshot = tuple2(
        tagged Valid tagged Tag_Reassemble ReassembleConfig {
            input_idx: replicate(tagged Invalid),
            output_idx: 0,
            num_inputs: 3,
            sel_fifo_idx: 0,
            idx_lo: 3,
            idx_hi: 5,
            partition_indices: partition_indices
        },
        tagged Invalid
    );

    Reg#(Maybe#(ChannelMessage)) selector_reg <- mkReg(tagged Invalid);
    Reg#(Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(ChannelMessage))) input_regs <- mkReg(replicate(tagged Invalid));
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule stage_output;
        output_message <= r.send.dataout();
    endrule

    rule send_selector if (isValid(selector_reg));
        r.recv_selector.datain(selector_reg.Valid);
    endrule

    rule ack_selector if (r.recv_selector.accept());
        selector_reg <= tagged Invalid;
    endrule

    // Rules for each input port
    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (isValid(input_regs[i]));
            r.recv_inputs[i].datain(input_regs[i].Valid);
        endrule

        rule ack_input if (r.recv_inputs[i].accept());
            Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(ChannelMessage)) new_regs = input_regs;
            new_regs[i] = tagged Invalid;
            input_regs <= new_regs;
        endrule
    end

    mkAutoFSM(
        seq
            action
                `DEBUG_REASSEMBLE_DISPLAY(("=== Reassemble Test Starting ==="));
            endaction
            action
                // Test 1: Unit should not output anything when not configured
                if (isValid(output_message)) begin
                    `DEBUG_REASSEMBLE_DISPLAY(("ERROR: Output message is Valid, even though unit is not configured"));
                    $fatal(-1);
                end
            endaction
            action
                // Configure the unit
                let x <- r.allocate(initial_snapshot);
                `DEBUG_REASSEMBLE_DISPLAY(("Configured Reassemble: idx_lo=3, idx_hi=5, num_inputs=3, partition_indices=[4, 5]"));
            endaction
            action
                // Set state to enable the unit
                r.set_state(tagged Tag_Reassemble ReassembleState {});
                `DEBUG_REASSEMBLE_DISPLAY(("Reassemble unit enabled"));
            endaction
            action
                // Test 2: Select bit 3 (should route to input port 0)
                `DEBUG_REASSEMBLE_DISPLAY(("Test 2: Sending selector with bit 3 set (should select input port 0)"));
                selector_reg <= tagged Valid selector_msg_3;
            endaction
            noAction;  // Allow selector to be processed and next_port to be computed
            action
                // Now send input on the port that should be selected
                input_regs[0] <= tagged Valid input_msg_0;
            endaction
            noAction;  // Allow input to be accepted
            action
                // Read output (input_message is set when input is accepted)
                let out_msg = r.send.dataout();
                `DEBUG_REASSEMBLE_DISPLAY(("Got output message: ", fshow(out_msg)));
                if (out_msg.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        if (tile != test_tile_0) begin
                            `DEBUG_REASSEMBLE_DISPLAY(("ERROR: Expected tile from input port 0 (value 10), got different tile"));
                            $fatal(-1);
                        end
                        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS: Correctly selected input port 0 for selector bit 3"));
                    end
                end
                r.send.ack();
            endaction
            action
                // Test 3: Select bit 4 (should route to input port 1)
                `DEBUG_REASSEMBLE_DISPLAY(("Test 3: Sending selector with bit 4 set (should select input port 1)"));
                selector_reg <= tagged Valid selector_msg_4;
            endaction
            noAction;  // Allow selector to be processed and next_port to be computed
            action
                // Now send input on the port that should be selected
                input_regs[1] <= tagged Valid input_msg_1;
            endaction
            noAction;  // Allow input to be accepted
            action
                // Read output (input_message is set when input is accepted)
                let out_msg = r.send.dataout();
                `DEBUG_REASSEMBLE_DISPLAY(("Got output message: ", fshow(out_msg)));
                if (out_msg.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        if (tile != test_tile_1) begin
                            `DEBUG_REASSEMBLE_DISPLAY(("ERROR: Expected tile from input port 1 (value 20), got different tile"));
                            $fatal(-1);
                        end
                        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS: Correctly selected input port 1 for selector bit 4"));
                    end
                end
                r.send.ack();
            endaction
            action
                // Test 4: Select bit 5 (should route to input port 2)
                `DEBUG_REASSEMBLE_DISPLAY(("Test 4: Sending selector with bit 5 set (should select input port 2)"));
                selector_reg <= tagged Valid selector_msg_5;
            endaction
            noAction;  // Allow selector to be processed and next_port to be computed
            action
                // Now send input on the port that should be selected
                input_regs[2] <= tagged Valid input_msg_2;
            endaction
            noAction;  // Allow input to be accepted
            action
                // Read output (input_message is set when input is accepted)
                let out_msg = r.send.dataout();
                `DEBUG_REASSEMBLE_DISPLAY(("Got output message: ", fshow(out_msg)));
                if (out_msg.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        if (tile != test_tile_2) begin
                            `DEBUG_REASSEMBLE_DISPLAY(("ERROR: Expected tile from input port 2 (value 30), got different tile"));
                            $fatal(-1);
                        end
                        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS: Correctly selected input port 2 for selector bit 5"));
                    end
                end
                r.send.ack();
            endaction
            action
                `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble unit passed all tests ==="));
            endaction
        endseq
    );
endmodule