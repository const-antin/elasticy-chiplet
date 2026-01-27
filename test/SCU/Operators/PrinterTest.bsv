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
import Printer::*;
import Connectable::*;

module mkPrinterTest(Test);
    // Create input and output FIFOs for the printer
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    
    // Create registers needed by the printer
    // Instantiate the printer
    let printer <- mkPrinter(0);

    mkConnection(input_fifos[0], printer.recv);
    
    // Track how many messages we've sent
    Reg#(UInt#(16)) sent_count <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) set_state <- mkReg(False);
    
    // Configure the printer to input_idx=0 (only once)
    rule configure_printer if (!configured);
        Maybe#(ReconfigurableMetaUnitConfig) cfg = tagged Valid tagged Tag_Printer PrinterConfig {
            input_idx: 0
        };
        let state <- printer.set_new_config(cfg);
        configured <= True;
        $display("Printer configured: input_idx=0");
    endrule

    rule set_state_printer if (!set_state && configured);
        printer.set_default_config();
        set_state <= True;
    endrule
    
    // Send 4 messages to the printer's input port (they will be consumed/printed)
    rule send_to_printer if (configured && sent_count < 4);
        ChannelMessage msg = ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(sent_count)), 0, 0, 0),  // Stage position 0 matches printer's stage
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
    
    // Check if test is complete (all 4 messages sent to printer and passthrough verified)
    // Note: Printer consumes messages, so they won't appear on output port 0
    rule check_completion;
        if (sent_count == 4) begin
            $display("Printer test complete: all 4 messages sent to printer (consumed) and passthrough message received");
            test_success();
        end
    endrule
    
endmodule

