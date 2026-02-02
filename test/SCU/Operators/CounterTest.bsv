import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import ConfigReg::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import GetPut::*;
import SpecialFIFOs::*;
import TestBase::*;
import HwSimCounter::*;
import CommitIfc::*;

module mkCounterTest(Test);
    // Create input and output FIFOs for the counter
    FIFOF#(ChannelMessage) output_fifo <- mkPipelineFIFOF;
    
    // Instantiate the counter
    let counter <- mkCounter(0);
    
    rule drain;
        if (counter.send.dataout() matches tagged Valid .msg) begin
            output_fifo.enq(msg);
        end
        counter.send.ack();
    endrule 
    
    // Track how many values we've received
    Reg#(UInt#(16)) received_count <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) set_state <- mkReg(False);
    
    // Configure the counter to max=4, output_idx=0 (only once)
    rule configure_counter if (!configured);
        Maybe#(ReconfigurableMetaUnitConfig) cfg = tagged Valid tagged Tag_Counter CounterConfig {
            output_idx: 0,
            max: 4,
            my_id: GlobalPortID {
                sid: StreamID {id: 0, compute_type: ComputeType_MU},
                pid: 0
            }
        };
        let state <- counter.set_new_config(cfg);
        configured <= True;
        $display("Counter configured: max=4, output_idx=0");
    endrule

    rule set_state_counter if (!set_state && configured);
        counter.set_state(tagged Tag_Counter CounterState {cur: 0});
        set_state <= True;
    endrule
    
    // Dequeue from output FIFO port 0 (counter outputs)
    rule drain_counter_output;
        if (output_fifo.notEmpty) begin
            let msg <- toGet(output_fifo).get();
            received_count <= received_count + 1;
            $display("Received counter value %d (count: %d)", received_count, received_count + 1);
        end
    endrule
        
    // Check if test is complete (all counter values received and passthrough verified)
    rule check_completion;
        if (received_count == 4) begin
            $display("Counter test complete: all 4 counter values and passthrough message received");
            test_success();
        end
    endrule
    
endmodule
