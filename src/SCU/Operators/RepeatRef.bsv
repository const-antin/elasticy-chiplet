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
    Reg#(UInt#(8)) rank <- mkReg(0);
    Wire#(Bool) activityWire <- mkDWire(False);
    
    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);
    Wire#(Bool) may_dequeue_ref <- mkDWire(False);
    Wire#(Bool) go_dequeue_ref <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        if (input_data_message.body matches tagged Tag_Inner .data_tuple &&&
            input_ref_message.body matches tagged Tag_Inner .ref_tuple) begin
            let {inner_data, st, inner_count, end_token} = data_tuple;
            let {ref_data, ref_st, ref_inner_count, ref_end_token} = ref_tuple;

            Data to_send = inner_data;

            if (ref_st == rank) begin
                if (inner_data matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                end
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(to_send, 0, inner_count + 1, end_token),
                    id: input_data_message.id
                };
                may_dequeue_ref <= True;
            end else if (ref_st > rank) begin
                if (ref_st != st + 1 + rank) begin
                    $display("FATAL: RepeatRef: mismatch between input stop count %d and reference stop count %d", st + 1, ref_st);
                    $fatal(-1);
                end else begin
                    if (inner_data matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                    end
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(to_send, st + 1, inner_count + 1, end_token),
                        id: input_data_message.id
                    };
                    may_dequeue_data <= True;
                    may_dequeue_ref <= True;
                end
            end else begin 
                $display("Dropping repeatRef message of rank %d", ref_st);
                go_dequeue_ref <= True;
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
            return dequeued && may_dequeue_ref || go_dequeue_ref;
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RepeatRef .x) begin 
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
            rank <= x.rank;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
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
