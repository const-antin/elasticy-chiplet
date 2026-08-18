
// Debugging only!
import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PRINTER
    `define DEBUG_PRINTER_DISPLAY(args) $display args
`else
    `define DEBUG_PRINTER_DISPLAY(args) if (False) $display args
`endif

// Debugging only!
interface Printer_IFC; 
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    method Bool all_outputs_end_token_dequeued();
endinterface 

(* synthesize *)
module mkPrinter#(
    Bit#(4) stage_position
    ) (Printer_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    

    Wire#(ChannelMessage) input_message <- mkWire;
    PulseWire dequeued <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Bool) rg_input_end_token_recv <- mkReg(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Data .*) begin
            let t <- get_time();
            $display("[CC: %d] Printer received message: ", t, fshow(inmsg));
            dequeued.send();
        end else if (input_message.body matches tagged Tag_EndToken) begin
            let t <- get_time();
            $display("[CC: %d] Printer received end token", t);
            dequeued.send();
            rg_input_end_token_recv <= True;
            rg_outputs_end_token_acked[1] <= True;
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Printer .x) begin 
            input_idx <= x.input_idx;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
