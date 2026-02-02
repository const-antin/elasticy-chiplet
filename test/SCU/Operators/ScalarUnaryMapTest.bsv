import ReconfigurableScalarUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;
import TestBase::*;
import ALU::*;

`include "src/SCU/Operators/UnaryMap.bsv"

module mkUnaryMapSmokeTest (Test);
    let u <- mkUnaryMap(test_compute_unary, 0);

    rule fin;
        test_success();
    endrule 
endmodule

module mkUnaryMapTest (Test); 
    let u <- mkUnaryMap(test_compute_unary, 0);

    // Create a test tile with value 1.0 in all positions
    function Tile create_test_tile(Scalar val);
        return scalar_to_tile(val);
    endfunction

    let test_tile_1 = create_test_tile(1);
    let test_tile_2 = create_test_tile(2);

    let dummy_message = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Maybe#(ReconfigurableComputeUnitConfig) initial_config = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
        input_idx: 0,
        output_idx: 0,
        opc: ID
    };

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= u.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        u.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (u.recv.accept());
        input_message <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq 
            action 
                input_message <= tagged Valid dummy_message;
            endaction  
            noAction;
            noAction;
            action 
                if (isValid(output_message)) begin
                    `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output message is Valid, even though unit is not configured"));
                    test_failure();
                end
            endaction 
            action 
                let x <- u.set_new_config(initial_config);
                `DEBUG_UNARYMAP_DISPLAY(("Configured UnaryMap with ID opcode"));
            endaction
            action 
                // Set state to enable the unit (even if x is Invalid, we need to set configured to True)
                u.set_state(tagged Tag_UnaryMap UnaryMapState {});
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With ID opcode, output should equal input
                        if (tile != test_tile_1) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile does not match input tile for ID opcode"));
                            test_failure();
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        test_failure();
                    end
                    if (st != 0) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 0, got %0d", st));
                        test_failure();
                    end
                end
                u.send.ack();
            endaction 
            action 
                let cmsg_negate = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_negate;
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With ID opcode, output should still equal input (not negated)
                        if (tile != test_tile_2) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile does not match input tile for ID opcode"));
                            test_failure();
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        test_failure();
                    end
                    if (st != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 1, got %0d", st));
                        test_failure();
                    end
                end
                u.send.ack();
            endaction
            action 
                // Reconfigure with NEGATE_BF16 opcode
                Maybe#(ReconfigurableComputeUnitConfig) negate_config = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
                    opc: NEGATE_BF16,
                    input_idx: 0,
                    output_idx: 0
                };
                let x <- u.set_new_config(negate_config);
                `DEBUG_UNARYMAP_DISPLAY(("Reconfigured UnaryMap with NEGATE_BF16 opcode"));
            endaction
            action 
                // Restore state if we had one, otherwise create new state
                // Note: set_new_config returns Invalid on first config, Valid on subsequent configs
                u.set_state(tagged Tag_UnaryMap UnaryMapState {});
            endaction
            action 
                let cmsg_negate_test = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 2, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_negate_test;
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With NEGATE_BF16 opcode, output should be negated
                        let expected = negate_tile(test_tile_1);
                        if (tile != expected) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile is not negated correctly"));
                            test_failure();
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        test_failure();
                    end
                    if (st != 2) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 2, got %0d", st));
                        test_failure();
                    end
                    if (end_token != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: End token is not 1, got %0d", end_token));
                        test_failure();
                    end
                end
                u.send.ack();
            endaction 
            action 
                if (isValid(input_message)) begin
                    `DEBUG_UNARYMAP_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    test_failure();
                end
            endaction 
            action 
                `DEBUG_UNARYMAP_DISPLAY(("SUCCESS: UnaryMap unit passed all tests"));
            endaction 
        endseq 
    );
endmodule