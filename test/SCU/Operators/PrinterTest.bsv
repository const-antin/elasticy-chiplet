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

module mkPrinterTest(Test);
    // Create input and output FIFOs for the printer
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF);
    
    // Create registers needed by the printer
    Reg#(SelectedMU) selected_mu <- mkConfigReg(Printer_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkConfigReg(tagged Valid GlobalPortID {
        sid: StreamID {id: 0, compute_type: ComputeType_MU},
        pid: 0
    });
    
    // Instantiate the printer
    Printer_IFC printer <- mkPrinter(input_fifos, output_fifos, selected_mu, my_id, 0);
    
    // Track how many messages we've sent
    Reg#(UInt#(16)) sent_count <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) passthrough_sent <- mkReg(False);
    Reg#(Bool) passthrough_received <- mkReg(False);
    
    // Configure the printer to input_idx=0 (only once)
    rule configure_printer if (!configured);
        Maybe#(ReconfigurableMetaUnitConfig) cfg = tagged Valid tagged Tag_Printer PrinterConfig {
            input_idx: 0
        };
        let state <- printer.set_new_config(cfg);
        configured <= True;
        $display("Printer configured: input_idx=0");
    endrule
    
    // Send 4 messages to the printer's input port (they will be consumed/printed)
    rule send_to_printer if (configured && sent_count < 4 && input_fifos[0].notFull);
        ChannelMessage msg = ChannelMessage {
            body: tagged Tag_Inner tuple3(tagged Tag_Tile extend(pack(sent_count)), 0, 0),  // Stage position 0 matches printer's stage
            id: GlobalPortID {
                sid: StreamID {id: 0, compute_type: ComputeType_MU},  // Matches printer's stream ID
                pid: 0
            },
            ctr: 0
        };
        input_fifos[0].enq(msg);
        sent_count <= sent_count + 1;
        $display("Sent message %d to printer (tile value: %d)", sent_count, sent_count);
    endrule
    
    // Send a passthrough message on port 1 (different from input_idx 0)
    // Use a different stream ID so it's not intended for this printer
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
    
    // Check if test is complete (all 4 messages sent to printer and passthrough verified)
    // Note: Printer consumes messages, so they won't appear on output port 0
    rule check_completion;
        if (sent_count == 4 && passthrough_received) begin
            $display("Printer test complete: all 4 messages sent to printer (consumed) and passthrough message received");
            test_success();
        end
    endrule
    
endmodule

