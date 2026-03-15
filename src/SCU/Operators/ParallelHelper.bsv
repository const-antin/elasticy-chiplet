import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PARALLELHELPER `define DEBUG_PARALLELHELPER_DISPLAY(args) $display args `else `define DEBUG_PARALLELHELPER_DISPLAY(args) if (False) $display args `endif

interface ParallelHelper_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkParallelHelper#(
    Bit#(4) stage_position
    ) (ParallelHelper_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) flip <- mkConfigReg(True);
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(2, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            let out_msg = tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                id: input_message.id
            };
            if (flip) begin
                output_messages[0] <= out_msg;
            end else begin
                output_messages[1] <= out_msg;
            end
        end
    endrule

    (* no_implicit_conditions *)
    rule handle_ack if (!reconfiguring &&& configured == CONFIGURED);
        if (new_dequeued[0] || new_dequeued[1]) begin
            activityWire <= True;
            flip <= !flip;
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return new_dequeued[0] || new_dequeued[1];
        endmethod
    endinterface

    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();
        function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessageBits) dataout();
                    return fmap(pack, output_messages[i]);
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
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ParallelHelper .x) begin
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_ParallelHelper ParallelHelperState { flip: flip };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_ParallelHelper .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            flip <= x.flip;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            flip <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
