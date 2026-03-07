import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_DEPARALLELIZE `define DEBUG_DEPARALLELIZE_DISPLAY(args) $display args `else `define DEBUG_DEPARALLELIZE_DISPLAY(args) if (False) $display args `endif

interface Deparallelize_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkDeparallelize#(
    Bit#(4) stage_position
    ) (Deparallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) do_a <- mkConfigReg(True);
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_a_message <- mkWire;
    Wire#(ChannelMessage) input_b_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued_wire <- mkDWire(False);
    Wire#(Bool) a_used <- mkDWire(False);
    Wire#(Bool) b_used <- mkDWire(False);

    rule compute_a if (!reconfiguring &&& configured == CONFIGURED &&& do_a);
        if (input_a_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, 0),
                id: input_a_message.id
            };
        end
    endrule

    rule compute_b if (!reconfiguring &&& configured == CONFIGURED &&& !do_a);
        if (input_b_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                id: input_b_message.id
            };
        end
    endrule

    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return a_used;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return b_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            dequeued_wire <= True;
            activityWire <= True;
            if (do_a) begin
                a_used <= True;
            end else begin
                b_used <= True;
            end
            do_a <= !do_a;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Deparallelize .x) begin
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Deparallelize DeparallelizeState { do_a: do_a };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Deparallelize .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            do_a <= x.do_a;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            do_a <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
