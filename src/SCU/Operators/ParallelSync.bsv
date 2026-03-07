import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PARALLELSYNC `define DEBUG_PARALLELSYNC_DISPLAY(args) $display args `else `define DEBUG_PARALLELSYNC_DISPLAY(args) if (False) $display args `endif

interface ParallelSync_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkParallelSync#(
    Bit#(4) stage_position
    ) (ParallelSync_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_a_message <- mkWire;
    Wire#(ChannelMessage) input_b_message <- mkWire;
    Vector#(2, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(2, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&&
                    input_a_message.body matches tagged Tag_Inner .a_tuple &&&
                    input_b_message.body matches tagged Tag_Inner .b_tuple);
        let {a_data, a_st, a_count, a_end} = a_tuple;
        let {b_data, b_st, b_count, b_end} = b_tuple;
        output_messages[0] <= tagged Valid ChannelMessage {
            body: tagged Tag_Inner tuple4(a_data, b_st, a_count + 1, b_end),
            id: input_a_message.id
        };
        output_messages[1] <= tagged Valid ChannelMessage {
            body: tagged Tag_Inner tuple4(b_data, b_st, b_count + 1, b_end),
            id: input_b_message.id
        };
    endrule

    (* no_implicit_conditions *)
    rule accept_rule if (!reconfiguring &&& configured == CONFIGURED);
        Bool all_dequeued = True;
        for (Integer i = 0; i < 2; i = i + 1) begin
            all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
        end
        accept_wire <= all_dequeued;
        if (all_dequeued) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
        end else begin
            for (Integer i = 0; i < 2; i = i + 1) begin
                dequeued[i] <= new_dequeued[i] || dequeued[i];
            end
        end
        if (pack(readVReg(new_dequeued)) != 0) begin
            activityWire <= True;
        end
    endrule

    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();
        function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessageBits) dataout();
                    Maybe#(ChannelMessage) r = tagged Invalid;
                    if (!dequeued[i]) begin
                        r = output_messages[i];
                    end
                    return fmap(pack, r);
                endmethod
            endinterface);
        endfunction

        Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ParallelSync .x) begin
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_ParallelSync ParallelSyncState {};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_ParallelSync .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
