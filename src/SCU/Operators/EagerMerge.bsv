import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_EagerMerge
    `define DEBUG_EagerMerge_DISPLAY(args) $display args
`else
    `define DEBUG_EagerMerge_DISPLAY(args) if (False) $display args
`endif

interface EagerMerge_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessageBits)) recv_data_inputs;
    interface Vector#(2, RecvCommit#(ChannelMessageBits)) recv_selector_inputs;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_index;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkEagerMerge#(
    Bit#(4) stage_position
    ) (EagerMerge_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    Reg#(StopToken) rg_rank <- mkReg(0);
    Reg#(Vector#(2, UInt#(8))) rg_input_offsets <- mkReg(replicate(0));
    Reg#(Vector#(2, Bool)) rg_expect_selector <- mkConfigReg(replicate(False));

    Reg#(Maybe#(UInt#(1))) rg_locked_idx <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(1)) rg_rr <- mkConfigReg(0);

    Vector#(2, Reg#(Maybe#(ChannelMessage))) data_in <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Reg#(Maybe#(ChannelMessage))) sel_in  <- replicateM(mkDWire(tagged Invalid));

    Wire#(Maybe#(ChannelMessage)) data_out_message  <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) index_out_message  <- mkDWire(tagged Invalid);

    Wire#(Bool) new_data_dequeued  <- mkDWire(False);
    Wire#(Bool) new_index_dequeued <- mkDWire(False);
    Reg#(Bool) data_dequeued  <- mkConfigReg(False);
    Reg#(Bool) index_dequeued <- mkConfigReg(False);

    Wire#(Bool) accept_wire   <- mkDWire(False);
    Wire#(Maybe#(UInt#(1))) w_cur_idx <- mkDWire(tagged Invalid);

    // Whether the index for the current block has already been emitted
    Wire#(Bool) w_emit_index <- mkDWire(False);
    // Whether the current element is at a block boundary (st >= rank)
    Wire#(Bool) w_at_boundary <- mkDWire(False);
    // Whether we're waiting for a selector on the first element
    Wire#(Bool) w_waiting_for_selector <- mkDWire(False);
    // Whether the current chosen element carries end_token
    Wire#(Bool) w_this_ends <- mkDWire(False);
    // Force-unlock: locked input has end_token but other not done
    Wire#(Bool) w_force_unlock <- mkDWire(False);

    Reg#(Bool) rg_dout_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_sout_end_token_acked[2] <- mkCReg(2, True);

    // Tracks which inputs have been fully consumed (their end_token element was accepted)
    Reg#(Vector#(2, Bool)) rg_input_ended <- mkConfigReg(replicate(False));
    // Whether any real data tile was ever output (for the all-bare-end case)
    Reg#(Bool) rg_any_data_output <- mkConfigReg(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        Maybe#(UInt#(1)) chosen = tagged Invalid;

        // --- Precompute per-input status ---
        Vector#(2, Bool) has_end = replicate(False);
        for (Integer i = 0; i < 2; i = i + 1)
            if (data_in[i] matches tagged Valid .m &&& m.body matches tagged Tag_Inner .t)
                has_end[i] = (tpl_4(t) == 1);

        Vector#(2, Bool) done = replicate(False);
        for (Integer i = 0; i < 2; i = i + 1)
            done[i] = rg_input_ended[i] || has_end[i];

        Vector#(2, Bool) selectable = replicate(False);
        for (Integer i = 0; i < 2; i = i + 1)
            selectable[i] = isValid(data_in[i]) && !rg_input_ended[i]
                            && (!has_end[i] || done[1 - i]);

        // --- Selection (skip inputs whose end_token must be held) ---
        if (rg_locked_idx matches tagged Valid .li) begin
            if (selectable[li])
                chosen = tagged Valid li;
        end else begin
            if (selectable[rg_rr])
                chosen = tagged Valid rg_rr;
            else if (selectable[1 - rg_rr])
                chosen = tagged Valid (1 - rg_rr);
        end

        // Force-unlock when locked to an input that has end_token but can't proceed
        if (rg_locked_idx matches tagged Valid .li
            &&& has_end[li] &&& !done[1 - li])
            w_force_unlock <= True;

        // --- Processing ---
        if (chosen matches tagged Valid .idx &&&
            data_in[idx] matches tagged Valid .msg &&&
            msg.body matches tagged Tag_Inner .inner_tuple) begin

            let {data, st, inner_count, end_token} = inner_tuple;
            Bool this_ends = (end_token == 1);
            Bool all_others_consumed = rg_input_ended[1 - idx];
            EndToken out_end_token = (this_ends && all_others_consumed) ? 1 : 0;

            `DEBUG_EagerMerge_DISPLAY(("[EagerMerge] idx=%0d st=%0d rank=%0d end=%0d out_end=%0d locked=",
                idx, st, rg_rank, end_token, out_end_token, fshow(rg_locked_idx)));

            w_cur_idx <= tagged Valid idx;
            w_this_ends <= this_ends;

            // Data output (every element)
            data_out_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(data, st, inner_count + 1, out_end_token),
                id: msg.id,
                ctr: msg.ctr
            };

            // Index output: emit on the first element of a block only
            Bool first_of_block = !isValid(rg_locked_idx);
            if (first_of_block && !index_dequeued) begin
                Bool sel_ready = !rg_expect_selector[idx] || isValid(sel_in[idx]);
                if (sel_ready) begin
                    w_emit_index <= True;
                    UInt#(128) shift = zeroExtend(rg_input_offsets[idx]);
                    UInt#(128) base = 1 << shift;
                    if (rg_expect_selector[idx]) begin
                        if (sel_in[idx] matches tagged Valid .sel_msg &&&
                            sel_msg.body matches tagged Tag_Inner .sel_inner &&&
                            tpl_1(sel_inner) matches tagged Tag_Tile .sel_tile)
                            base = unpack(truncate(sel_tile));
                    end
                    index_out_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile zeroExtend(pack(base)), 0, inner_count + 1, out_end_token),
                        id: msg.id,
                        ctr: msg.ctr
                    };
                end else begin
                    w_waiting_for_selector <= True;
                end
            end

            // Boundary detection (st >= rank)
            if (st >= rg_rank)
                w_at_boundary <= True;
        end

        // --- All-bare-end-token case ---
        // If both inputs present end_token, neither has been output yet,
        // and no data was ever output: emit a bare end token.
        if (!isValid(chosen) && !rg_any_data_output
            && done[0] && done[1]
            && !rg_input_ended[0] && !rg_input_ended[1]) begin
            // Both inputs have bare end tokens; pick one to emit
            if (data_in[rg_rr] matches tagged Valid .msg &&&
                msg.body matches tagged Tag_Inner .inner_tuple) begin
                let {data, st, inner_count, end_token} = inner_tuple;
                data_out_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(data, st, inner_count + 1, 1),
                    id: msg.id,
                    ctr: msg.ctr
                };
                w_cur_idx <= tagged Valid rg_rr;
                w_this_ends <= True;
                w_at_boundary <= True;
            end
        end
    endrule

    (* no_implicit_conditions *)
    rule accept_rule if (!reconfiguring &&& configured == CONFIGURED);
        Bool d_done = new_data_dequeued || data_dequeued;
        Bool i_done = new_index_dequeued || index_dequeued;

        Bool accepted = False;
        if (w_emit_index) begin
            accepted = d_done && i_done;
        end else if (!w_waiting_for_selector) begin
            accepted = d_done;
        end
        accept_wire <= accepted;

        if (accepted) begin
            data_dequeued  <= False;
            index_dequeued <= False;
            if (w_at_boundary) begin
                rg_locked_idx <= tagged Invalid;
                rg_rr <= rg_rr + 1;
            end else begin
                rg_locked_idx <= w_cur_idx;
            end
            if (w_this_ends &&& w_cur_idx matches tagged Valid .idx) begin
                let v = rg_input_ended;
                v[idx] = True;
                rg_input_ended <= v;
            end
            rg_any_data_output <= True;
        end else begin
            data_dequeued  <= d_done;
            index_dequeued <= i_done;
            if (w_force_unlock)
                rg_locked_idx <= tagged Invalid;
        end
    endrule

    function RecvCommit#(ChannelMessageBits) mkRecvDataInput(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                data_in[i] <= tagged Valid unpack(msg_bits);
            endmethod
            method Bool accept();
                Bool rv = False;
                if (accept_wire &&& w_cur_idx matches tagged Valid .idx &&& idx == fromInteger(i))
                    rv = True;
                return rv;
            endmethod
        endinterface);
    endfunction

    function RecvCommit#(ChannelMessageBits) mkRecvSelectorInput(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                sel_in[i] <= tagged Valid unpack(msg_bits);
            endmethod
            method Bool accept();
                Bool rv = False;
                if (rg_expect_selector[i] &&& w_emit_index &&& accept_wire &&&
                    w_cur_idx matches tagged Valid .idx &&& idx == fromInteger(i))
                    rv = True;
                return rv;
            endmethod
        endinterface);
    endfunction

    interface recv_data_inputs = genWith(mkRecvDataInput);
    interface recv_selector_inputs = genWith(mkRecvSelectorInput);

    interface SendCommit send_data;
        method Action ack();
            if (maybe_channel_inner_stream_end(data_out_message))
                rg_dout_end_token_acked[1] <= True;
            new_data_dequeued <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (!data_dequeued)
                return fmap(pack, data_out_message);
            else
                return tagged Invalid;
        endmethod
    endinterface

    interface SendCommit send_index;
        method Action ack();
            if (maybe_channel_inner_stream_end(index_out_message))
                rg_sout_end_token_acked[1] <= True;
            new_index_dequeued <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (!index_dequeued)
                return fmap(pack, index_out_message);
            else
                return tagged Invalid;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .cfg &&& cfg matches tagged Tag_EagerMerge .x) begin
            rg_rank <= x.merge_rank;
            rg_input_offsets <= x.input_offsets;
            rg_expect_selector <= map(isValid, x.selector_inputs);
            rg_locked_idx <= tagged Invalid;
            data_dequeued  <= False;
            index_dequeued <= False;
            rg_input_ended <= replicate(False);
            rg_any_data_output <= False;
            next_configured = CONFIGURED;
            rg_dout_end_token_acked[0] <= False;
            rg_sout_end_token_acked[0] <= False;
        end else begin
            rg_dout_end_token_acked[0] <= True;
            rg_sout_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_dout_end_token_acked[1] && rg_sout_end_token_acked[1];
    endmethod
endmodule
