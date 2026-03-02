import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_REPEATSTATIC
    `define DEBUG_REPEATSTATIC_DISPLAY(args) $display args
`else
    `define DEBUG_REPEATSTATIC_DISPLAY(args) if (False) $display args
`endif

typedef 4 REPEAT_STATIC_INPUTS;
typedef 4 REPEAT_STATIC_OUTPUTS;

// RepeatStatic
interface RepeatStatic_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
(* conflict_free = "set_new_config, send_ack" *)
module mkRepeatStatic#(
    Bit#(4) stage_position
    ) (RepeatStatic_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(8)) num_repeats <- mkRegU;
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(Maybe#(UInt#(8))) count <- mkReg(tagged Invalid);
    Wire#(Maybe#(UInt#(8))) next_count <- mkDWire(tagged Invalid);
    
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& count matches tagged Valid .c);
        // Handle input for selected slot
        if (c < unpack(pack(num_repeats))) begin
            if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                Data to_send = inner_data;
                StopToken out_st = st + 1;
                EndToken out_end_token = end_token;
                
                if (c == unpack(pack(num_repeats)) - 1) begin
                    if (to_send matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                    end
                    out_st = st + 1;
                    out_end_token = end_token;
                end else begin 
                    if (to_send matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                    end
                    out_st = 0;
                    out_end_token = 0;
                end

                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(to_send, out_st, inner_count + 1, out_end_token),
                    id: input_message.id
                };
                next_count <= tagged Valid (c + 1);
                activityWire <= True;
            end
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            if (isValid(next_count) &&& next_count == tagged Valid num_repeats) begin
                count <= tagged Valid 0;
                dequeued <= True;
            end else if (isValid(next_count)) begin
                dequeued <= False;
                count <= next_count;
            end else begin
                dequeued <= False;
            end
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
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .x) begin 
            num_repeats <= x.num_repeats;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED &&& count matches tagged Valid .c) begin
            state = tagged Valid tagged Tag_RepeatStatic RepeatStaticState {count: c};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_RepeatStatic .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            count <= tagged Valid s.count;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            count <= tagged Valid 0;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
