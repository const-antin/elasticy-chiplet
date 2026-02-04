
import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/Reassemble.bsv"

module mkReassembleSmokeTest (Test);
    let r <- mkReassemble(0);

    rule fin;
        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS"));
        test_success();
    endrule
endmodule

module mkReassembleTest (Test);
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
    function Tile make_onehot(UInt#(8) pos);
        Bit#(128) mask = 0;
        if (pos < 128) begin
            mask = 1 << pos;
        end
        return zeroExtend(mask);
    endfunction

    let selector_msg_3 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile(make_onehot(3)), 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let selector_msg_4 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile(make_onehot(4)), 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let selector_msg_5 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile(make_onehot(5)), 0, 0, 0),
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
                    test_failure();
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
                            test_failure();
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
                            test_failure();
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
                            test_failure();
                        end
                        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS: Correctly selected input port 2 for selector bit 5"));
                    end
                end
                r.send.ack();
            endaction
            action
                `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble unit passed all tests ==="));
                test_success();
            endaction
        endseq
    );
endmodule