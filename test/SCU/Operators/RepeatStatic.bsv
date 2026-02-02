import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/RepeatStatic.bsv"


module mkRepeatStaticSmokeTest (Test);
    let r <- mkRepeatStatic(0);

    rule fin;
        test_success();
    endrule 
endmodule

module mkRepeatStaticTest (Test);
    Maybe#(ReconfigurableMetaUnitConfig) r_config = tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
        input_idx: 0,
        output_idx: 0,
        num_repeats: 10
    };
    Reg#(Maybe#(ReconfigurableMetaUnitConfig)) r_config_invalid <- mkReg(tagged Invalid);

    let r <- mkRepeatStatic(0);

    Reg#(Maybe#(ReconfigurableMetaUnitState)) r_state <- mkReg(tagged Invalid);
    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);
    Reg#(UInt#(8)) dequeue_count <- mkReg(0);
    Reg#(UInt#(8)) expected_repeat_count <- mkReg(0);
    Reg#(UInt#(8)) expected_stop_token <- mkReg(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule stage_output;
        output_message <= r.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        r.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (r.recv.accept());
        input_message <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq 
            // Test 1: Verify that repeat doesn't pass through data before configuration
            action 
                `DEBUG_REPEATSTATIC_DISPLAY(("Test 1: Checking that RepeatStatic doesn't pass through data before configuration"));
                input_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 100, 2, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
            endaction
            // Wait a few cycles and check output
            noAction;
            noAction;
            noAction;
            action 
                // Check that no valid output was produced
                if (isValid(output_message)) begin
                    `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Output message is Valid with Tag_Inner, even though unit is not configured"));
                    `DEBUG_REPEATSTATIC_DISPLAY(("Message: ", fshow(output_message.Valid)));
                    test_failure();
                end
                `DEBUG_REPEATSTATIC_DISPLAY(("SUCCESS: RepeatStatic correctly blocks data before configuration"));
            endaction
            
            // Test 2: Configure and test normal operation
            action 
                let x <- r.set_new_config(r_config);
                `DEBUG_REPEATSTATIC_DISPLAY(("Configured RepeatStatic with 10 repeats"));
            endaction
            action
                r.set_default_config();
            endaction
            noAction;
            noAction;
            
            // Dequeue 4 elements (repeats 0-3)
            action
                expected_repeat_count <= 0;
                expected_stop_token <= 0;
                dequeue_count <= 0;
                `DEBUG_REPEATSTATIC_DISPLAY(("Starting to dequeue first 4 repeats"));
            endaction
            while (dequeue_count < 4) seq
                noAction; // Wait a cycle for output to be ready
                action
                    let expected_stop = (expected_repeat_count == 9 ? 3 : 0);
                    let msg = r.send.dataout();
                    if (msg.Valid.body matches tagged Tag_Inner .inner) begin
                        match {.data, .st, .inner_count, .end_token} = inner;
                        `DEBUG_REPEATSTATIC_DISPLAY(("Dequeued repeat %d, stop_token: %d (expected: %d)", 
                                 expected_repeat_count, st, expected_stop));
                        
                        if (st != expected_stop) begin
                            `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Expected stop token %d but got %d", expected_stop, st));
                            test_failure();
                        end
                        
                        // On the last repeat (9), stop token should be 3 (2 + 1)
                        // On others, stop token should be 0
                        if (expected_repeat_count == 9) begin
                            if (st != 3) begin
                                `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Last repeat should have stop token 3, got %d", st));
                                test_failure();
                            end
                        end else begin
                            if (st != 0) begin
                                `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Non-last repeat should have stop token 0, got %d", st));
                                test_failure();
                            end
                        end
                        
                        dequeue_count <= dequeue_count + 1;
                        expected_repeat_count <= expected_repeat_count + 1;
                        if (expected_repeat_count < 9) begin
                            expected_stop_token <= 0;
                        end else begin
                            expected_stop_token <= 3;
                        end
                        r.send.ack();
                    end else begin
                        `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Expected Tag_Inner, got: ", fshow(msg)));
                        test_failure();
                    end
                endaction
            endseq
            
            // Preempt to invalid config
            action 
                let x <- r.set_new_config(r_config_invalid);
                `DEBUG_REPEATSTATIC_DISPLAY(("Preempted RepeatStatic to invalid config. Got state: ", fshow(x)));
                r_state <= x;
            endaction
            noAction;
            noAction;
            noAction;
            
            // Re-load the repeat (restore state and config)
            action 
                let x <- r.set_new_config(r_config);
                `DEBUG_REPEATSTATIC_DISPLAY(("Reconfigured RepeatStatic back to original config"));
            endaction
            action 
                `DEBUG_REPEATSTATIC_DISPLAY(("Setting RepeatStatic state back to: ", fshow(r_state.Valid)));
                r.set_state(r_state.Valid);
                `DEBUG_REPEATSTATIC_DISPLAY(("Set RepeatStatic state back. Should continue from repeat 4"));
            endaction
            noAction;
            noAction;
            noAction;
            
            // Drain the rest (repeats 4-9, total 6 more)
            action
                `DEBUG_REPEATSTATIC_DISPLAY(("Starting to dequeue remaining 6 repeats (4-9)"));
                expected_repeat_count <= 4;
                expected_stop_token <= 0;
            endaction
            while (dequeue_count < 10) seq
                noAction; // Wait a cycle for output to be ready
                action
                    let expected_stop = (expected_repeat_count == 9 ? 3 : 0);
                    let msg = r.send.dataout();
                    if (msg.Valid.body matches tagged Tag_Inner .inner) begin
                        match {.data, .st, .inner_count, .end_token} = inner;
                        `DEBUG_REPEATSTATIC_DISPLAY(("Dequeued repeat %d, stop_token: %d (expected: %d)", 
                                 expected_repeat_count, st, expected_stop));
                        
                        if (st != expected_stop) begin
                            `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Expected stop token %d but got %d", expected_stop, st));
                            test_failure();
                        end
                        
                        if (expected_repeat_count == 9) begin
                            if (st != 3) begin
                                `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Last repeat should have stop token 3, got %d", st));
                                test_failure();
                            end
                        end else begin
                            if (st != 0) begin
                                `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Non-last repeat should have stop token 0, got %d", st));
                                test_failure();
                            end
                        end
                        
                        dequeue_count <= dequeue_count + 1;
                        expected_repeat_count <= expected_repeat_count + 1;
                        if (expected_repeat_count < 9) begin
                            expected_stop_token <= 0;
                        end else begin
                            expected_stop_token <= 3;
                        end
                        r.send.ack();
                    end else begin
                        `DEBUG_REPEATSTATIC_DISPLAY(("ERROR: Expected Tag_Inner, got: ", fshow(msg)));
                        test_failure();
                    end
                endaction
            endseq
            
            action 
                `DEBUG_REPEATSTATIC_DISPLAY(("SUCCESS: RepeatStatic completed all tests"));
                test_success();
            endaction 
        endseq 
    );
endmodule

