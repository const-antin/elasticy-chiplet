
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
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
endinterface 

(* synthesize *)
module mkPrinter#(
    Bit#(4) stage_position
    ) (Printer_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    PulseWire dequeued <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Inner .inner_tuple) begin
            let t <- get_time();
            $display("[CC: %d] Printer received message: ", t, fshow(inmsg));
            activityWire <= True;
            dequeued.send();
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

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Printer .x) begin 
            input_idx <= x.input_idx;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Printer PrinterState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        // Printer currently has no internal state to restore
        if (state matches tagged Tag_Printer .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // Printer has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule