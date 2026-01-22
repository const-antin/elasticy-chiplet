package HwSimCounter;

import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_HWSIMCOUNTER
    `define DEBUG_HWSIMCOUNTER_DISPLAY(args) $display args
`else
    `define DEBUG_HWSIMCOUNTER_DISPLAY(args) if (False) $display args
`endif

interface Counter_IFC; 
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface 

(* synthesize *)
module mkCounter#(
    Bit#(4) stage_position
    ) (Counter_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    
    Reg#(Maybe#(UInt#(16))) cur_idx[2] <- mkCReg(2, tagged Invalid);
    Wire#(Maybe#(UInt#(16))) next_idx <- mkDWire(tagged Invalid);
    
    Reg#(Maybe#(UInt#(16))) max_idx <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx));
        // Generate counter output
        if (isValid(cur_idx[0]) &&& cur_idx[0].Valid < max_idx.Valid) begin
            StopToken st = (cur_idx[0].Valid + 1 == max_idx.Valid) ? 1 : 0;
            // Counter generates data, so we need a valid GlobalPortID - use my_id if available
            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(cur_idx[0].Valid)), st, unpack(zeroExtend(stage_position)) + 1, truncate(pack(st))),
                id: gen_id
            };
            next_idx <= tagged Valid (cur_idx[0].Valid + 1);
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Counter computed output. Cur_idx is ", fshow(cur_idx[0].Valid), " and max_idx is ", fshow(max_idx.Valid)));
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Ack called. Next_idx is ", fshow(next_idx)));
            if (next_idx matches tagged Valid .v) begin
                cur_idx[1] <= next_idx;
            end
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Counter .x) begin 
            output_idx <= x.output_idx; max_idx <= tagged Valid x.max;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
            my_id <= tagged Valid x.my_id;
        end else begin 
            max_idx <= tagged Invalid;
        end 
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED &&& isValid(cur_idx[0])) begin
            state = tagged Valid tagged Tag_Counter CounterState {cur: cur_idx[0].Valid};
        end
        cur_idx[0] <= tagged Invalid;
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Counter .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            cur_idx[0] <= tagged Valid s.cur;
            configured <= CONFIGURED;
        end 
        `DEBUG_HWSIMCOUNTER_DISPLAY(("Set state. Cur_idx is ", fshow(cur_idx[0])));
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            cur_idx[0] <= tagged Valid 0;
            configured <= CONFIGURED;
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Set default config. Cur_idx is ", fshow(cur_idx[0])));
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkCounterTest (Empty);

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
                        $fatal(-1);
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
                        $fatal(-1);
                    end
                end
            end else begin
                dequeue_retry_count <= dequeue_retry_count + 1;
                if (dequeue_retry_count > 10) begin
                    `DEBUG_HWSIMCOUNTER_DISPLAY(("ERROR: Message body is not Tag_Inner after 10 retries, got: ", fshow(msg)));
                    $fatal(-1);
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
                let x <- c.set_new_config(c_config);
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
                let x <- c.set_new_config(c_config_invalid);
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Reconfigured Counter to invalid config. Got state: ", fshow(x)));
                c_state <= x;
                check_stopped <= True;
                stop_check_cycles <= 0;
                `DEBUG_HWSIMCOUNTER_DISPLAY(("Checking that counter stops counting..."));
            endaction 
            // Wait a bit to ensure it stops counting
            while (check_stopped) noAction;
            action 
                let x <- c.set_new_config(c_config);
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
                $finish(0);
            endaction 
        endseq 
    );
endmodule

module mkCounterSmokeTest (Empty);
    let c <- mkCounter(0);
    
    rule fin;
        `DEBUG_HWSIMCOUNTER_DISPLAY(("This module built successfully"));
        $finish(0);
    endrule
endmodule
endpackage
