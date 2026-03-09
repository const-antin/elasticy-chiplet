import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_THRESHOLD `define DEBUG_THRESHOLD_DISPLAY(args) $display args `else `define DEBUG_THRESHOLD_DISPLAY(args) if (False) $display args `endif

interface Threshold_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_pred;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkThreshold#(
    Bit#(4) stage_position
    ) (Threshold_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    PulseWire activityWire <- mkPulseWireOR;

    Reg#(StopToken) rank_reg <- mkReg(0);
    Reg#(UInt#(32)) threshold_reg <- mkReg(0);
    Reg#(UInt#(32)) cur_count <- mkConfigReg(0);
    Reg#(Bool) last_pred <- mkConfigReg(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) data_out_message <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) pred_out_message <- mkDWire(tagged Invalid);

    Wire#(Bool) new_data_dequeued <- mkDWire(False);
    Wire#(Bool) new_pred_dequeued <- mkDWire(False);
    Reg#(Bool) data_dequeued <- mkConfigReg(False);
    Reg#(Bool) pred_dequeued <- mkConfigReg(False);
    Wire#(Bool) is_boundary <- mkDWire(False);
    Wire#(Bool) accept_wire <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;

            data_out_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                id: input_message.id
            };

            if (st >= rank_reg) begin
                is_boundary <= True;
                Bool over = (cur_count + 1 >= threshold_reg);
                Tile bitmask = over ? 2 : 1;
                pred_out_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile bitmask, st, inner_count + 1, end_token),
                    id: input_message.id
                };
            end
        end
    endrule

    (* no_implicit_conditions *)
    rule accept_rule if (!reconfiguring &&& configured == CONFIGURED);
        Bool d_done = new_data_dequeued || data_dequeued;
        Bool p_done = new_pred_dequeued || pred_dequeued;

        Bool accepted = False;
        if (is_boundary) begin
            accepted = d_done && p_done;
        end else begin
            accepted = d_done;
        end
        accept_wire <= accepted;

        if (new_data_dequeued || new_pred_dequeued) begin
            activityWire.send();
        end

        if (accepted) begin
            data_dequeued <= False;
            pred_dequeued <= False;
            if (is_boundary) begin
                cur_count <= 0;
            end else begin
                cur_count <= cur_count + 1;
            end
        end else begin
            data_dequeued <= d_done;
            pred_dequeued <= p_done;
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface SendCommit send_data;
        method Action ack();
            new_data_dequeued <= True;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            if (!data_dequeued)
                return fmap(pack, data_out_message);
            else
                return tagged Invalid;
        endmethod
    endinterface

    interface SendCommit send_pred;
        method Action ack();
            new_pred_dequeued <= True;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            if (!pred_dequeued)
                return fmap(pack, pred_out_message);
            else
                return tagged Invalid;
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Threshold .x) begin
            rank_reg <= x.rank;
            threshold_reg <= x.threshold;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Threshold ThresholdState { cur_count: cur_count, last_pred: last_pred };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Threshold .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            cur_count <= x.cur_count;
            last_pred <= x.last_pred;
            data_dequeued <= False;
            pred_dequeued <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            cur_count <= 0;
            last_pred <= False;
            data_dequeued <= False;
            pred_dequeued <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
