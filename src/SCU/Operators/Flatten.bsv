import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/DebugFlags.bsv"
`ifdef DEBUG_FLATTEN `define DEBUG_FLATTEN_DISPLAY(args) $display args `else `define DEBUG_FLATTEN_DISPLAY(args) if (False) $display args `endif

typedef 4 FLATTEN_NUM_INPUTS;
typedef 4 FLATTEN_NUM_OUTPUTS;

// Flatten
interface Flatten_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
module mkFlatten#(
    Bit#(4) stage_position
    ) (Flatten_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(StopToken) rank <- mkReg(0);
        
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            
            StopToken out_st;
            if (st == rank) begin
                out_st = st - 1;
            end else if (st > rank) begin
                out_st = st - 1;
            end else begin
                out_st = st;
            end

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, out_st, inner_count + 1, end_token),
                id: inmsg.id
            };
            activityWire <= True;
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            dequeued <= True;
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod 
    endinterface 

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
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Flatten .x) begin 
            rank <= x.rank;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Flatten FlattenState{};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Flatten .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
