import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PROMOTE_OUTER
    `define DEBUG_PROMOTE_OUTER_DISPLAY(args) $display args
`else
    `define DEBUG_PROMOTE_OUTER_DISPLAY(args) if (False) $display args
`endif

typedef 4 PROMOTE_NUM_INPUTS;
typedef 4 PROMOTE_NUM_OUTPUTS;

// The STeP-Version of PromoteOuter looks into the future using a peek_next function. 
// This would be extremely costly for us, which is why I decided to rewrite a STeP-PromoteOuter into this: 
// Broadcast -> |
//              |       PromoteOuter -> | Output.
//           -> |
// If the promote outer just dequeues one of the inputs initially, this allows for PromoteOuter to emulate peek_next behavior.

interface Rotate_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send_1;
    interface SendCommit#(Maybe#(ChannelMessage)) send_2;
endinterface

typedef enum { 
    INPUT_1,
    INPUT_2
} CurrentOutput deriving (Bits, FShow, Eq);

function CurrentOutput flip_current_output(CurrentOutput co);
    case (di) is
        OUTPUT_1: return OUTPUT_2;
        OUTPUT_2: return OUTPUT_1;
    endcase
endfunction

(* synthesize *)
module mkRotate#(
    Bit#(4) stage_position
    ) (Rotate_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
        
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(CurrentOutput) current_output <- mkReg(OUTPUT_1);

    Wire#(ChannelMessage) input <- mkWire;

    Wire#(Maybe#(ChannelMessage)) output_message_1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_message_2 <- mkDWire(tagged Invalid);
    
    PulseWire dequeued <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (input.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (current_output == OUTPUT_1) begin
                output_message_1 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                    id: input.id,
                    ctr: input.ctr
                };
            end else begin 
                output_message_2 <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                    id: input.id,
                    ctr: input.ctr
                };
            end 
        end 
    endrule

    interface SendCommit send_1; 
        method Action ack();
            dequeued.send();
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    interface SendCommit send_2; 
        method Action ack();
            dequeued.send();
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message_2;
        endmethod 
    endinterface 

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input <= msg;
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Rotate .x) begin 
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Rotate RotateState {current_output: current_output};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        // Promote currently has no internal state to restore
        if (state matches tagged Tag_Rotate .rotate_state &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            current_output <= rotate_state.current_output;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // Rotate has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
            current_output <= OUTPUT_1;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
