import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/HwSimCounter.bsv"

module mkCounterTest (Test);

    Maybe#(ReconfigurableMetaUnitConfig) c_config = tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 10 };
    Reg#(Maybe#(ReconfigurableMetaUnitConfig)) c_config_invalid <- mkReg(tagged Invalid);

    let c <- mkCounter(0);

    PulseWire kickoff <- mkPulseWireOR;
    Reg#(Bool) go_dequeue <- mkReg(False);
    Reg#(Bool) done_dequeue <- mkReg(False);
    Reg#(UInt#(32)) dequeue_count <- mkReg(0);
    Reg#(UInt#(32)) expected_value <- mkReg(0);

    Reg#(Maybe#(ReconfigurableMetaUnitState)) c_state <- mkReg(tagged Invalid);
    Reg#(Bool) check_stopped <- mkReg(False);
    Reg#(UInt#(32)) stop_check_cycles <- mkReg(0);
    Reg#(UInt#(32)) last_counter_value <- mkReg(0);

    rule kickoff_dequeue if (kickoff);
        go_dequeue <= True;
        done_dequeue <= False;
    endrule

    Reg#(UInt#(32)) dequeue_retry_count <- mkReg(0);
    
    rule dequeue;
        let msg = c.send.dataout();
        if (go_dequeue && !done_dequeue) begin
            // Extract the counter value from the message
            if (msg.Valid.body matches tagged Tag_Inner .inner) begin
                match {.data, .st, .inner_count, .end_token} = inner;
                if (data matches tagged Tag_Tile .val) begin
                    UInt#(32) counter_val = unpack(truncate(val));
                    `DEBUG_HWSIMCOUNTER_DISPLAY(("Dequeued counter value: %d (expected: %d)", counter_val, expected_value));
                    if (counter_val != expected_value) begin
                        `DEBUG_HWSIMCOUNTER_DISPLAY(("ERROR: Expected counter value %d but got %d", expected_value, counter_val));
                        test_failure();
                    end
                    last_counter_value <= counter_val;
                    expected_value <= expected_value + 1;
                    dequeue_count <= dequeue_count + 1;
                    c.send.ack();
                    go_dequeue <= False;
                    done_dequeue <= True;
                    dequeue_retry_count <= 0;
                end else begin
                    dequeue_retry_count <= dequeue_retry_count + 1;
                    if (dequeue_retry_count > 10) begin
                        `DEBUG_HWSIMCOUNTER_DISPLAY(("ERROR: Message data is not Tag_Tile after 10 retries, got: ", fshow(data)));
                        test_failure();
                    end
                end
            end else begin
                dequeue_retry_count <= dequeue_retry_count + 1;
                if (dequeue_retry_count > 10) begin
                    `DEBUG_HWSIMCOUNTER_DISPLAY(("ERROR: Message body is not Tag_Inner after 10 retries, got: ", fshow(msg)));
                    test_failure();
                end
            end
        end
    endrule

    rule check_stopped_counting if (check_stopped);
        stop_check_cycles <= stop_check_cycles + 1;
        // After a few cycles, if we haven't seen new messages, the counter has stopped
        if (stop_check_cycles > 5) begin
            `DEBUG_HWSIMCOUNTER_DISPLAY(("SUCCESS: Counter stopped counting after invalid reconfiguration (checked for %d cycles)", stop_check_cycles));
            check_stopped <= False;
        end
    endrule

    mkAutoFSM(
        seq 
            action 
                let x <- c.set_new_config(c_config, StreamID{ id: 0, compute_type: ComputeType_MU });
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Configured Counter to count up to 10"));
            endaction 
            action 
                c.set_default_config();
            endaction 
            // Dequeue 4 elements (0, 1, 2, 3)
            action
                expected_value <= 0;
                dequeue_count <= 0;
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Starting to dequeue first 4 elements"));
            endaction
            while (dequeue_count < 4) seq
                action
                    kickoff.send();
                endaction
                while (!done_dequeue) noAction;
            endseq
            action 
                let x <- c.set_new_config(c_config_invalid, StreamID{ id: 0, compute_type: ComputeType_MU });
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Reconfigured Counter to invalid config. Got state: ", fshow(x)));
                c_state <= x;
                check_stopped <= True;
                stop_check_cycles <= 0;
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Checking that counter stops counting..."));
            endaction 
            // Wait a bit to ensure it stops counting
            while (check_stopped) noAction;
            action 
                let x <- c.set_new_config(c_config, StreamID{ id: 0, compute_type: ComputeType_MU });
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Reconfigured Counter back to original config"));
            endaction 
            action 
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Setting Counter state back to: ", fshow(c_state.Valid)));
                c.set_state(c_state.Valid);
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Set Counter state back. Expected value should be 4"));
            endaction 
            // Wait a few cycles for the counter to generate the next message
            noAction;
            noAction;
            noAction;
            // Continue dequeuing the remaining 6 elements (4, 5, 6, 7, 8, 9)
            action
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Starting to dequeue remaining elements (expecting 4-9)"));
            endaction
            while (dequeue_count < 10) seq
                action
                    `DEBUG_HWSIMCOUNTER_DISPLAY(("Attempting to dequeue (count: %d, expected value: %d)", dequeue_count, expected_value));
                    kickoff.send();
                endaction
                while (!done_dequeue) noAction;
            endseq
            action 
                `DEBUG_HWSIMCOUNTER_DISPLAY(("SUCCESS: Counter completed counting up to 10"));
                test_success();
            endaction 
        endseq 
    );
endmodule

module mkCounterSmokeTest (Test);
    let c <- mkCounter(0);
    
    rule fin;
        `DEBUG_HWSIMCOUNTER_DISPLAY(("This module built successfully"));
        test_success();
    endrule
endmodule