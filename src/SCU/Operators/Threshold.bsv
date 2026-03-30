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

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkThreshold#(
    Bit#(4) stage_position
    ) (Threshold_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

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
            if (maybe_channel_inner_stream_end(data_out_message)) rg_outputs_end_token_acked[1] <= True;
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

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Threshold .x) begin
            rank_reg <= x.rank;
            threshold_reg <= x.threshold;
            cur_count <= 0;
            last_pred <= False;
            data_dequeued <= False;
            pred_dequeued <= False;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
