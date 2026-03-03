import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_REPEATREF
    `define DEBUG_REPEATREF(args) $display args
`else
    `define DEBUG_REPEATREF(args) if (False) $display args
`endif

typedef 4 REPEAT_REF_INPUTS;
typedef 4 REPEAT_REF_OUTPUTS;

// RepeatRef
interface RepeatRef_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface RecvCommit#(ChannelMessageBits) recv_ref;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
(* conflict_free = "set_new_config, send_ack" *)
module mkRepeatRef#(
    Bit#(4) stage_position
    ) (RepeatRef_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(8)) num_repeats <- mkRegU;
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(Maybe#(UInt#(8))) count <- mkReg(tagged Invalid);
    Wire#(Maybe#(UInt#(8))) next_count <- mkDWire(tagged Invalid);
    
    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& count matches tagged Valid .c);
        // Handle input for selected slot
        if (input_data_message.body matches tagged Tag_Inner .data_tuple &&&
            input_ref_message.body matches tagged Tag_Inner .ref_tuple) begin
            let {inner_data, st, inner_count, end_token} = data_tuple;
            let {ref_data, ref_st, ref_inner_count, ref_end_token} = ref_tuple;

            if (ref_st == 0) begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, end_token),
                    id: input_data_message.id
                };
            end else begin
                if (ref_st != st + 1) begin
                    $display("FATAL: RepeatRef: mismatch between input stop count %d and reference stop count %d", st + 1, ref_st);
                    $fatal(-1);
                end else begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, ref_st, inner_count + 1, end_token),
                        id: input_data_message.id
                    };
                    may_dequeue_data <= True;
                end
            end
            
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            dequeued <= True;
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod 
    endinterface 

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            input_data_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued && may_dequeue_data;
        endmethod
    endinterface 

    interface RecvCommit recv_ref;
        method Action datain(ChannelMessageBits msg_bits);
            input_ref_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RepeatRef .x) begin 
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED &&& count matches tagged Valid .c) begin
            state = tagged Valid tagged Tag_RepeatRef RepeatRefState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_RepeatRef .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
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
