import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_EXPANDREF 0
`define DEBUG_EXPANDREF_DISPLAY(args) (`DEBUG_EXPANDREF != 0 ? $display args : noAction)

typedef 4 EXPAND_REF_INPUTS;
typedef 4 EXPAND_REF_OUTPUTS;

// ExpandRef
//
// Holds the current data element and repeats it for every element in the
// reference stream.  The output value comes from the data stream; the output
// stop structure comes from the reference stream.  The data element is consumed
// (advanced) only when the reference stream emits a stop token at or above
// expand_rank.

interface ExpandRef_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface RecvCommit#(ChannelMessageBits) recv_ref;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkExpandRef#(
    Bit#(4) stage_position
    ) (ExpandRef_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;

    function Bool isEndToken(ChannelMessage m) =
        case (m.body) matches
            tagged Tag_EndToken : True;
            default             : False;
        endcase;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(8)) expand_rank <- mkRegU;

    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // dfsim expand_ref.rs: data and ref do NOT necessarily end on the same
    // cycle (ref's cardinality generally exceeds data's, so data's own End
    // typically arrives before ref's). Once EITHER side signals End, dfsim
    // stops forwarding any further real data and just drains both channels
    // independently until each has delivered its own End, then emits exactly
    // one terminal Message::End. Track each side's End independently and
    // AND them, rather than requiring simultaneous arrival.
    Reg#(Bool) rg_data_ended <- mkConfigReg(False);
    Reg#(Bool) rg_ref_ended  <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    // Clear-on-ack path for the terminal Tag_EndToken below: `emit_final_end`
    // proposes clearing both `rg_data_ended`/`rg_ref_ended` every cycle it
    // fires, but only `send.ack()` (the actual consumer) commits that,
    // so backpressure re-offers the same token while genuine consumption
    // stops it instead of resending forever.
    RWire#(Bool) next_final_ended <- mkRWire();
    Wire#(Bool) w_accept_data <- mkDWire(False);
    Wire#(Bool) w_accept_ref  <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !(rg_data_ended && rg_ref_ended));
        if (!rg_data_ended &&& !rg_ref_ended &&&
            input_data_message.body matches tagged Tag_Data .data_tuple &&&
            input_ref_message.body matches tagged Tag_Data .ref_tuple) begin
            let data = tpl_1(data_tuple);
            let st_data = tpl_2(data_tuple);
            let t_st_data = tpl_3(data_tuple);
            let ref_data = tpl_1(ref_tuple);
            let st_ref = tpl_2(ref_tuple);
            let t_st_ref = tpl_3(ref_tuple);

            StopToken expand_rank_st = unpack(resize(pack(expand_rank)));
            Bool consume_data = (st_ref >= expand_rank_st);

            Data out_data = data;
            if (data matches tagged Tag_Ref .r) begin
                out_data = tagged Tag_Ref tuple2(tpl_1(r), consume_data);
            end

            // t_st comes from the data input (dfsim expand_ref.rs: td.t_st / r.t_st).
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(out_data, st_ref, t_st_data),
                id: input_data_message.id
            };

            if (consume_data) begin
                may_dequeue_data <= True;
            end
        end

        // Latch each side's End independently (only reachable once, since
        // the rule guard excludes the both-ended case). Single write site
        // for rg_final_id (if/else-if) since both branches can fire in the
        // same cycle when data and ref happen to end simultaneously.
        Bool data_ends_now = !rg_data_ended && isEndToken(input_data_message);
        Bool ref_ends_now  = !rg_ref_ended  && isEndToken(input_ref_message);
        if (data_ends_now) begin
            rg_data_ended <= True;
            w_accept_data <= True;
        end
        if (ref_ends_now) begin
            rg_ref_ended <= True;
            w_accept_ref <= True;
        end
        if (data_ends_now) begin
            rg_final_id <= input_data_message.id;
        end else if (ref_ends_now) begin
            rg_final_id <= input_ref_message.id;
        end

        // Once one side has already ended, silently drain (discard, no
        // output) any further real data still arriving on the other side --
        // dfsim forwards nothing once either stream signals End.
        if (rg_data_ended &&& !rg_ref_ended &&& input_ref_message.body matches tagged Tag_Data .*) begin
            w_accept_ref <= True;
        end
        if (rg_ref_ended &&& !rg_data_ended &&& input_data_message.body matches tagged Tag_Data .*) begin
            w_accept_data <= True;
        end
    endrule

    // Holds the single terminal Tag_EndToken stable on the output wire every
    // cycle until SendCommit.ack() actually consumes it (a one-shot write
    // here would let a DWire silently drop it under backpressure).
    rule emit_final_end if (!reconfiguring &&& configured == CONFIGURED &&& rg_data_ended &&& rg_ref_ended);
        next_final_ended.wset(False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_final_id
        };
    endrule

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued <= True;
            if (next_final_ended.wget() matches tagged Valid .v) begin
                rg_data_ended <= v;
                rg_ref_ended <= v;
            end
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
            return w_accept_data || (dequeued && may_dequeue_data);
        endmethod
    endinterface

    interface RecvCommit recv_ref;
        method Action datain(ChannelMessageBits msg_bits);
            input_ref_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return w_accept_ref || dequeued;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ExpandRef .x) begin
            expand_rank <= unpack(extend(pack(x.rank)));
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_data_ended <= False;
            rg_ref_ended <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
            rg_data_ended <= False;
            rg_ref_ended <= False;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
