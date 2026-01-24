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

module mkCounterTest(Test);
    // Create input and output FIFOs for the counter
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF);
    
    // Create registers needed by the counter
    Reg#(SelectedMU) selected_mu <- mkConfigReg(Counter_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkConfigReg(tagged Valid GlobalPortID {
        sid: StreamID {id: 0, compute_type: ComputeType_MU},
        pid: 0
    });
    
    // Instantiate the counter
    Counter_IFC counter <- mkCounter(input_fifos, output_fifos, selected_mu, my_id, 0);
    
    // Track how many values we've received
    Reg#(UInt#(16)) received_count <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) passthrough_sent <- mkReg(False);
    Reg#(Bool) passthrough_received <- mkReg(False);
    
    // Configure the counter to max=4, output_idx=0 (only once)
    rule configure_counter if (!configured);
        Maybe#(ReconfigurableMetaUnitConfig) cfg = tagged Valid tagged Tag_Counter CounterConfig {
            output_idx: 0,
            max: 4
        };
        let state <- counter.set_new_config(cfg);
        configured <= True;
        $display("Counter configured: max=4, output_idx=0");
    endrule
    
    // Send a passthrough message on port 1 (different from output_idx 0)
    // Use a different stream ID so it's not intended for this counter
    rule send_passthrough if (configured && !passthrough_sent && input_fifos[1].notFull);
        ChannelMessage passthrough_msg = ChannelMessage {
            body: tagged Tag_Data tuple2(tagged Tag_Tile 42, 0),  // Test data: tile value 42
            id: GlobalPortID {
                sid: StreamID {id: 1, compute_type: ComputeType_MU},  // Different stream ID
                pid: 0
            },
            ctr: 0
        };
        input_fifos[1].enq(passthrough_msg);
        passthrough_sent <= True;
        $display("Sent passthrough message on port 1 (stream ID 1, tile value 42)");
    endrule
    
    // Dequeue from output FIFO port 0 (counter outputs)
    rule drain_counter_output;
        if (output_fifos[0].notEmpty) begin
            let msg <- toGet(output_fifos[0]).get();
            received_count <= received_count + 1;
            $display("Received counter value %d (count: %d)", received_count, received_count + 1);
        end
    endrule
    
    // Dequeue from output FIFO port 1 (passthrough messages)
    rule drain_passthrough;
        if (output_fifos[1].notEmpty) begin
            let msg <- toGet(output_fifos[1]).get();
            // Verify it's the passthrough message (should be unchanged)
            if (msg.body matches tagged Tag_Data .pair &&& tpl_1(pair) matches tagged Tag_Tile .tile_val) begin
                if (tile_val == 42 && msg.id.sid.id == 1) begin
                    passthrough_received <= True;
                    $display("Passthrough test PASSED: message passed through unchanged (tile value: %d, stream ID: %d)", tile_val, msg.id.sid.id);
                end else begin
                    $display("Passthrough test FAILED: message was modified (tile value: %d, expected 42; stream ID: %d, expected 1)", tile_val, msg.id.sid.id);
                    test_failure_with_code(1);
                end
            end else begin
                $display("Passthrough test FAILED: unexpected message format");
                test_failure_with_code(1);
            end
        end
    endrule
    
    // Check if test is complete (all counter values received and passthrough verified)
    rule check_completion;
        if (received_count == 4 && passthrough_received) begin
            $display("Counter test complete: all 4 counter values and passthrough message received");
            test_success();
        end
    endrule
    
endmodule
