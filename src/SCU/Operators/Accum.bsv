
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_ACCUM
`define DEBUG_ACCUM_DISPLAY(args) $display args
`else
`define DEBUG_ACCUM_DISPLAY(args) if (False) $display args
`endif

interface Accum_IFC;
    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkAccum#(
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (Accum_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    Wire#(Maybe#(Tile)) next_acc <- mkWire;

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire activity <- mkPulseWireOR;

    PulseWire input_used <- mkPulseWireOR;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule run_accum if (!reconfiguring &&& configured == CONFIGURED);
        // Only operate on our selected input port)
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            // If accumulator is invalid, start new accumulation
            let in_tile = tpl_1(inner_tuple).Tag_Tile;
            Tile new_acc = ?;
            if (isValid(acc)) begin
                new_acc = compute_binary(acc.Valid, in_tile, opc);
            end else begin
                new_acc = in_tile;
            end

            // If the stage counter >= rank, produce output and clear accumulator
            if (tpl_2(inner_tuple) >= rank) begin
                let out_rank = tpl_2(inner_tuple) - rank;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile new_acc, out_rank, tpl_3(inner_tuple) + 1, tpl_4(inner_tuple)),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
            end else begin
                next_acc <= tagged Valid new_acc;
                input_used.send();
                activity.send();
            end
        end
    endrule 
    
    rule update_acc if (input_used);
        acc <= next_acc;
    endrule

    rule update_activity; 
        activityWire <= activity;
    endrule 

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin 
            rank <= x.rank; opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_Accum AccumulateState { acc: acc };
        end
        return state;
    endmethod 

    method Action set_state(ReconfigurableComputeUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Accum .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            acc <= s.acc;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            acc <= tagged Invalid;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface SendCommit send;
        method Action ack();
            input_used.send();
            activity.send();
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
            return input_used;
        endmethod
    endinterface
endmodule

function Tile addBF16(Tile x, Tile y, Opcode opc);
    return add_tile(x, y);
endfunction

module mkAccumSmokeTest (Empty);
    let a <- mkAccum(addBF16, 0);

    rule fin;
        `DEBUG_ACCUM_DISPLAY(("SUCCESS"));
        $finish(0);
    endrule 
endmodule

module mkAccumTest (Empty);
    let a <- mkAccum(addBF16, 0);

    // Create test tiles
    function Tile create_test_tile(Scalar val);
        return scalar_to_tile(val);
    endfunction

    let test_tile_1 = create_test_tile(1);
    let test_tile_2 = create_test_tile(2);
    let test_tile_3 = create_test_tile(3);

    // Configuration with rank = 2
    StopToken accum_rank = 2;
    Maybe#(ReconfigurableComputeUnitConfig) initial_config = tagged Valid tagged Tag_Accum AccumulateConfig {
        opc: ADD_BF16,
        rank: accum_rank,
        init: 0,
        input_idx: 0,
        output_idx: 0
    };

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Maybe#(ReconfigurableComputeUnitState)) saved_state <- mkReg(tagged Invalid);
    Reg#(Maybe#(ReconfigurableComputeUnitConfig)) saved_config <- mkReg(tagged Invalid);

    Reg#(Maybe#(ChannelMessage)) captured_output <- mkReg(tagged Invalid);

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
            // Step 1: Attach first input
            action
                let first_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid first_msg;
                `DEBUG_ACCUM_DISPLAY(("Step 1: Attached first input"));
            endaction
            noAction;
            noAction;
            // Step 2: Check that it does not pass through before being reconfigured
            action
                if (isValid(output_message)) begin
                    `DEBUG_ACCUM_DISPLAY(("ERROR: Output message is Valid, even though unit is not configured"));
                    $fatal(-1);
                end
                `DEBUG_ACCUM_DISPLAY(("Step 2: Verified no output before reconfiguration"));
            endaction
            // Step 3: Reconfigure it
            action
                let state <- a.set_new_config(initial_config);
                saved_config <= initial_config;
                `DEBUG_ACCUM_DISPLAY(("Step 3: Reconfigured Accum with rank=%0d, opc=ADD_BF16", accum_rank));
            endaction
            action
                // Set state to enable the unit
                a.set_state(tagged Tag_Accum AccumulateState { acc: tagged Invalid });
                `DEBUG_ACCUM_DISPLAY(("Step 3: Set state to enable unit"));
            endaction
            // Step 4: Attach some data to fill the accumulator a little bit
            // Send tiles with stop_token < rank so they accumulate but don't output
            action
                let fill_msg_1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid fill_msg_1;
                `DEBUG_ACCUM_DISPLAY(("Step 4: Sending first tile to fill accumulator (stop_token=0)"));
            endaction
            // Wait for the input to be accepted (cleared by ack_input rule)
            while (isValid(input_message)) noAction;
            action
                let fill_msg_2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid fill_msg_2;
                `DEBUG_ACCUM_DISPLAY(("Step 4: Sending second tile to fill accumulator (stop_token=1)"));
            endaction
            // Wait for the input to be accepted (cleared by ack_input rule)
            while (isValid(input_message)) noAction;
            // Step 5: Reconfigure it again (to Invalid), keeping accumulator state
            action
                let state <- a.set_new_config(tagged Invalid);
                saved_state <= state;
                `DEBUG_ACCUM_DISPLAY(("Step 5: Reconfigured to Invalid, saved state: ", fshow(state)));
            endaction
            // Step 6: Attach inputs, check nothing goes through
            action
                let test_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_3, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid test_msg;
                `DEBUG_ACCUM_DISPLAY(("Step 6: Sending input while unit is invalid"));
            endaction
            noAction;
            noAction;
            action
                if (isValid(output_message)) begin
                    `DEBUG_ACCUM_DISPLAY(("ERROR: Output message is Valid, even though unit is reconfigured to Invalid"));
                    $fatal(-1);
                end
                `DEBUG_ACCUM_DISPLAY(("Step 6: Verified no output when unit is Invalid"));
            endaction
            // Step 7: Reconfigure it back to saved config
            action
                let state <- a.set_new_config(saved_config);
                `DEBUG_ACCUM_DISPLAY(("Step 7: Reconfigured back to saved config"));
            endaction
            action
                // Restore the saved state
                if (saved_state matches tagged Valid .s) begin
                    a.set_state(s);
                    `DEBUG_ACCUM_DISPLAY(("Step 7: Restored saved state"));
                end else begin
                    a.set_state(tagged Tag_Accum AccumulateState { acc: tagged Invalid });
                    `DEBUG_ACCUM_DISPLAY(("Step 7: Set default state (no saved state)"));
                end
            endaction
            // Step 8: Now it should continue accumulating
            // Send more tiles with stop_token < rank
            action
                let continue_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_3, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid continue_msg;
                `DEBUG_ACCUM_DISPLAY(("Step 8: Sending tile to continue accumulation (stop_token=1)"));
            endaction
            // Wait for the input to be accepted (cleared by ack_input rule)
            while (isValid(input_message)) noAction;
            // Step 9: End with a tile that produces output with stop_token = accum_rank + 1
            // To get output stop_token = rank + 1, we need input stop_token = 2*rank + 1
            // (since output = input - rank, so input = output + rank = (rank+1) + rank = 2*rank+1)
            action
                let final_input_stop_token = 2 * accum_rank + 1;
                let final_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, final_input_stop_token, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid final_msg;
                `DEBUG_ACCUM_DISPLAY(("Step 9: Sending final tile with stop_token=%0d (2*rank+1) and endtoken=1 to produce output with stop_token=rank+1", final_input_stop_token));
            endaction
            // Wait for output to appear (when stop_token >= rank, output is produced but input is not accepted)
            // Need to wait for run_accum rule to fire and produce output
            // Use a Reg and rule to check when output is ready (doesn't block a_run_accum)
            
            action 
                captured_output <= a.send.dataout();
            endaction 
            // Step 10: Check the result has the right stop token (accum_rank + 1) and has its end token set
            action
                // Use the captured output from the rule
                let out_msg = captured_output;
                `DEBUG_ACCUM_DISPLAY(("Step 10: Received output message: ", fshow(out_msg)));
                // Verify the message is valid
                if (out_msg.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    // Check stop token: user expects rank+1
                    `DEBUG_ACCUM_DISPLAY(("Output stop_token: %0d, expected: %0d (rank+1)", st, accum_rank + 1));
                    if (st != (accum_rank + 1)) begin
                        `DEBUG_ACCUM_DISPLAY(("ERROR: Stop token is %0d, expected %0d (rank+1)", st, accum_rank + 1));
                        $fatal(-1);
                    end
                    `DEBUG_ACCUM_DISPLAY(("Verified stop_token = rank+1"));
                    // Check end token
                    if (end_token != 1) begin
                        `DEBUG_ACCUM_DISPLAY(("ERROR: End token is %0d, expected 1", end_token));
                        $fatal(-1);
                    end
                    `DEBUG_ACCUM_DISPLAY(("Verified end_token = 1"));
                    // Check inner_count
                    if (inner_count != 1) begin
                        `DEBUG_ACCUM_DISPLAY(("ERROR: Inner count is %0d, expected 1", inner_count));
                        $fatal(-1);
                    end
                    // Verify the accumulated result
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // We accumulated: test_tile_1 (stop_token=0) + test_tile_2 (stop_token=1) + test_tile_3 (stop_token=1) + test_tile_1 (final)
                        // Expected: 1 + 2 + 3 + 1 = 7
                        let expected_tile = add_tile(add_tile(add_tile(test_tile_1, test_tile_2), test_tile_3), test_tile_1);
                        if (tile != expected_tile) begin
                            `DEBUG_ACCUM_DISPLAY(("ERROR: Accumulated tile does not match expected"));
                            $fatal(-1);
                        end
                        `DEBUG_ACCUM_DISPLAY(("Verified accumulated tile is correct"));
                    end
                end else begin
                    `DEBUG_ACCUM_DISPLAY(("ERROR: Output message body is not Tag_Inner"));
                    $fatal(-1);
                end
                // Acknowledge the output (this clears the accumulator state)
                a.send.ack();
                // Manually clear input message since it wasn't accepted (when outputting, input_used is not sent)
                input_message <= tagged Invalid;
            endaction
            action 
                if (isValid(output_message)) begin
                    `DEBUG_ACCUM_DISPLAY(("ERROR: Output message is Valid, but it should be Invalid"));
                    `DEBUG_ACCUM_DISPLAY(("Output message: ", fshow(output_message)));
                    $fatal(-1);
                end
            endaction 
            action
                `DEBUG_ACCUM_DISPLAY(("SUCCESS: Accum test passed all checks"));
                $finish(0);
            endaction
        endseq
    );
endmodule