
import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

typedef 4 ACCUM_RETILE_NUM_INPUTS;
typedef 4 ACCUM_RETILE_NUM_OUTPUTS;

// Definition of the actual meta-units 
interface AccumRetile_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface

// Accum-Retile
(* synthesize *)
module mkAccumRetile#(
    Bit#(4) stage_position
    ) (AccumRetile_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(StopToken) rank <- mkRegU;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Tile) acc <- mkReg(0);
    Wire#(Tile) next_acc <- mkWire;

    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);
    Wire#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) next_col_ptr <- mkWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    PulseWire dequeued <- mkPulseWireOR;
    Wire#(Bool) activityWire <- mkDWire(False);

    rule compute if (
        !reconfiguring &&& 
        configured == CONFIGURED &&& 
        input_message.body matches tagged Tag_Inner .inner_tuple
    );
        let {inner_data, st, inner_count, end_token} = inner_tuple;
        if (inner_data matches tagged Tag_Tile .tile) begin
            let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
            let novel = tile << (fromInteger(shift) * col_ptr);
            let newtile = acc | novel;

            Bool is_last = (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE))) || (st >= rank);

            if (is_last) begin
                let out_rank = st - rank;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile newtile, out_rank, inner_count + 1, end_token),
                    id: input_message.id
                };
                next_col_ptr <= 0;
                next_acc <= 0;
            end else begin
                next_col_ptr <= col_ptr + 1;
                next_acc <= newtile;
                dequeued.send();
            end
        end
    endrule

    rule update_acc if (dequeued);
        acc <= next_acc;
        col_ptr <= next_col_ptr;
        activityWire <= True;
    endrule

    interface SendCommit send;
        method Action ack();
            dequeued.send();
        endmethod

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod
    endinterface

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        configured <= NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .x) begin 
            rank <= x.rank;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_AccumRetile AccumRetileState {acc: acc, col_ptr: col_ptr};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        if (state matches tagged Tag_AccumRetile .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            acc <= s.acc;
            col_ptr <= s.col_ptr;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            acc <= 0;
            col_ptr <= 0;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkAccumRetileSmokeTest (Empty);
    let a <- mkAccumRetile(0);

    rule stop;
        $finish();
    endrule 
endmodule

module mkAccumRetileTest (Empty);
    let a <- mkAccumRetile(0);

    // Helper function to create a test tile with a specific value in all positions
    function Tile create_test_tile(Scalar val);
        return scalar_to_tile(val);
    endfunction

    // Helper function to create a tile with value at a specific column position
    // For AccumRetile, tiles are shifted by (scalar_size * TILE_SIZE) * col_ptr bits
    function Tile create_tile_at_column(Scalar val, UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1)) col_idx);
        Integer scalar_sz = valueOf(SizeOf#(Scalar));
        Integer tile_size = valueOf(TILE_SIZE);
        Tile base_tile = scalar_to_tile(val);
        UInt#(32) shift_amount = fromInteger(scalar_sz * tile_size) * col_idx;
        Tile shifted = base_tile << shift_amount;
        return shifted;
    endfunction

    // Helper function to combine tiles by ORing them
    function Tile combine_tiles(Tile a, Tile b);
        return a | b;
    endfunction

    let test_tile_1 = create_test_tile(1);
    let test_tile_2 = create_test_tile(2);
    let test_tile_3 = create_test_tile(3);
    let test_tile_4 = create_test_tile(4);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Maybe#(ReconfigurableMetaUnitConfig) initial_config = tagged Valid tagged Tag_AccumRetile AccumRetileConfig {
        rank: 2,
        input_idx: 0,
        output_idx: 0
    };

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= a.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        a.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (a.recv.accept());
        input_message <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq 
            action 
                // Test 1: Send a message before configuration - should not process
                let dummy_message = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid dummy_message;
                $display("Test 1: Sending message before configuration");
            endaction  
            noAction;
            noAction;
            action 
                // Should not have valid output since unit is not configured
                if (isValid(output_message)) begin
                    $display("ERROR: Output message is Valid, even though unit is not configured");
                    $fatal(-1);
                end
                $display("Test 1 PASSED: Unit correctly ignores messages when not configured");
            endaction 
            action 
                // Test 2: Configure the unit with rank=2
                let x <- a.set_new_config(initial_config);
                $display("Test 2: Configured AccumRetile with rank=2");
            endaction
            action 
                // Set state to enable the unit
                a.set_state(tagged Tag_AccumRetile AccumRetileState {acc: 0, col_ptr: 0});
            endaction 
            action 
                // Test 3: Send first tile with st=0, should accumulate but not output yet
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 3: Sending first tile with st=0 (should accumulate, col_ptr=0)");
            endaction
            action 
                // Should accept the input (dequeued should be true)
                if (!a.recv.accept()) begin
                    $display("ERROR: Unit should accept input but accept() returned False");
                    $fatal(-1);
                end
                // Acknowledge to update internal state
                a.send.ack();
                $display("Test 3 PASSED: Unit accepted first tile");
            endaction
            action 
                // Test 4: Send second tile with st=0, should accumulate but not output yet
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 4: Sending second tile with st=0 (should accumulate, col_ptr=1)");
            endaction
            action 
                if (!a.recv.accept()) begin
                    $display("ERROR: Unit should accept input but accept() returned False");
                    $fatal(-1);
                end
                a.send.ack();
                $display("Test 4 PASSED: Unit accepted second tile");
            endaction
            action 
                // Test 5: Send third tile with st=0, should accumulate but not output yet
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_3, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 5: Sending third tile with st=0 (should accumulate, col_ptr=2)");
            endaction
            action 
                if (!a.recv.accept()) begin
                    $display("ERROR: Unit should accept input but accept() returned False");
                    $fatal(-1);
                end
                a.send.ack();
                $display("Test 5 PASSED: Unit accepted third tile");
            endaction
            action 
                // Test 6: Send fourth tile with st=0, should output since col_ptr will be 4 (TILE_SIZE)
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_4, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 6: Sending fourth tile with st=0 (should output accumulated tile, col_ptr=4)");
            endaction
            action 
                // Should not accept (will output instead)
                if (a.recv.accept()) begin
                    $display("ERROR: Unit should output, not accept, when col_ptr reaches TILE_SIZE");
                    $fatal(-1);
                end
                let x = a.send.dataout();
                $display("Test 6: Output message: ", fshow(x));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // Expected: combine all 4 tiles at their respective column positions
                        let expected = combine_tiles(
                            combine_tiles(
                                create_tile_at_column(1, 0),
                                create_tile_at_column(2, 1)
                            ),
                            combine_tiles(
                                create_tile_at_column(3, 2),
                                create_tile_at_column(4, 3)
                            )
                        );
                        if (tile != expected) begin
                            $display("ERROR: Output tile does not match expected accumulated tile");
                            $fatal(-1);
                        end
                    end
                    if (inner_count != 1) begin
                        $display("ERROR: Inner count is not 1, got %0d", inner_count);
                        $fatal(-1);
                    end
                    // When col_ptr reaches TILE_SIZE, we output with out_rank = st - rank
                    // If st < rank, this wraps (e.g., 0 - 2 = 254 for UInt#(8))
                    // For st=0, rank=2: out_rank = 254 (wrapping)
                    if (st != 254) begin
                        $display("ERROR: Stop token should be 254 (st - rank = 0 - 2 wraps to 254), got %0d", st);
                        $fatal(-1);
                    end
                end
                a.send.ack();
                $display("Test 6 PASSED: Correctly output accumulated tile after 4 inputs");
            endaction
            action 
                // Test 7: After output, col_ptr should be reset to 0, send a tile with st=2 (>= rank)
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 2, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 7: Sending tile with st=2 (>= rank=2, should output immediately)");
            endaction
            action 
                // Should output immediately since st >= rank
                if (a.recv.accept()) begin
                    $display("ERROR: Unit should output, not accept, when st >= rank");
                    $fatal(-1);
                end
                let x = a.send.dataout();
                $display("Test 7: Output message: ", fshow(x));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // Should just be the input tile (col_ptr was reset to 0, so no accumulation)
                        let expected = create_tile_at_column(1, 0);
                        if (tile != expected) begin
                            $display("ERROR: Output tile does not match expected (should be just input tile)");
                            $fatal(-1);
                        end
                    end
                    if (st != 0) begin
                        $display("ERROR: Stop token should be 0 (st - rank = 2 - 2 = 0), got %0d", st);
                        $fatal(-1);
                    end
                end
                a.send.ack();
                $display("Test 7 PASSED: Correctly output when st >= rank");
            endaction
            action 
                // Test 8: Send a tile with st=3 (>= rank), should output with out_rank = 1
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 3, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 8: Sending tile with st=3 (>= rank=2, should output with out_rank=1)");
            endaction
            action 
                let x = a.send.dataout();
                $display("Test 8: Output message: ", fshow(x));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (st != 1) begin
                        $display("ERROR: Stop token should be 1 (st - rank = 3 - 2 = 1), got %0d", st);
                        $fatal(-1);
                    end
                end
                a.send.ack();
                $display("Test 8 PASSED: Correctly computed out_rank = st - rank");
            endaction
            action 
                // Test 9: Test accumulation across multiple tiles with st < rank
                // Reset and send 2 tiles, then one with st >= rank
                let reset_config = tagged Valid tagged Tag_AccumRetile AccumRetileConfig {
                    rank: 2,
                    input_idx: 0,
                    output_idx: 0
                };
                let x <- a.set_new_config(reset_config);
            endaction
            action 
                a.set_state(tagged Tag_AccumRetile AccumRetileState {acc: 0, col_ptr: 0});
            endaction
            action 
                // Send tile 1
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 9: Sending first tile for accumulation test");
            endaction
            action 
                if (!a.recv.accept()) begin
                    $display("ERROR: Unit should accept input");
                    $fatal(-1);
                end
                a.send.ack();
            endaction
            action 
                // Send tile 2 with st=1 (< rank)
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 9: Sending second tile with st=1 (should accumulate)");
            endaction
            action 
                if (!a.recv.accept()) begin
                    $display("ERROR: Unit should accept input (st=1 < rank=2)");
                    $fatal(-1);
                end
                a.send.ack();
            endaction
            action 
                // Send tile 3 with st=2 (>= rank), should output
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_3, 2, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                $display("Test 9: Sending third tile with st=2 (should output accumulated tile)");
            endaction
            action 
                let x = a.send.dataout();
                $display("Test 9: Output message: ", fshow(x));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // Expected: combine tiles 1 and 2 at positions 0 and 1
                        let expected = combine_tiles(
                            create_tile_at_column(1, 0),
                            create_tile_at_column(2, 1)
                        );
                        if (tile != expected) begin
                            $display("ERROR: Output tile does not match expected accumulated tile");
                            $fatal(-1);
                        end
                    end
                    if (st != 0) begin
                        $display("ERROR: Stop token should be 0 (st - rank = 2 - 2 = 0), got %0d", st);
                        $fatal(-1);
                    end
                end
                a.send.ack();
                $display("Test 9 PASSED: Correctly accumulated and output tiles");
            endaction
            action 
                if (isValid(input_message)) begin
                    $display("ERROR: Input message is Valid, but it should be invalidated");
                    $fatal(-1);
                end
            endaction 
            action 
                $display("SUCCESS: AccumRetile unit passed all tests");
            endaction 
        endseq 
    );
endmodule

