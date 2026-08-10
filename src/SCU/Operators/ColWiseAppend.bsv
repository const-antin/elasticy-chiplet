import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_COLWISEAPPEND
`define DEBUG_COLWISEAPPEND_DISPLAY(args) $display args
`else
`define DEBUG_COLWISEAPPEND_DISPLAY(args) if (False) $display args
`endif

// ColWiseAppend: splices vector's D elements into tensor's column `index`
// (0-based; a "column" recurs every num_cols elements of the row-major
// tensor stream). Otherwise identical contract to RowWiseAppend -- see that
// file's header comment.
interface ColWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_tensor;
    interface RecvCommit#(ChannelMessageBits) recv_vector;
    interface RecvCommit#(ChannelMessageBits) recv_index;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkColWiseAppend#(
    Bit#(4) stage_position
    ) (ColWiseAppend_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(UInt#(16)) rg_num_cols <- mkRegU;
    Reg#(Bool) have_index <- mkRegU;
    Reg#(UInt#(32)) index_val <- mkRegU;
    Reg#(UInt#(16)) col_counter <- mkRegU;

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    RWire#(Bool) next_have_index <- mkRWire();
    RWire#(UInt#(32)) next_index_val <- mkRWire();
    RWire#(UInt#(16)) next_col_counter <- mkRWire();
    Wire#(Bool) consume_tensor <- mkDWire(False);
    Wire#(Bool) consume_vector <- mkDWire(False);
    Wire#(Bool) consume_index <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    rule compute if (configured == CONFIGURED &&& !reconfiguring &&&
                     tensor_message.body matches tagged Tag_Inner .t_tuple);
        let {t_data, t_st, t_et, t_tst} = t_tuple;

        Bool idx_ready = have_index;
        UInt#(32) idx_val = index_val;
        Bool consume_index_now = False;
        if (!have_index &&& index_message.body matches tagged Tag_Inner .i_tuple &&&
            tpl_1(i_tuple) matches tagged Tag_Tile .it) begin
            idx_ready = True;
            idx_val = unpack(truncate(it));
            consume_index_now = True;
        end

        if (idx_ready) begin
            Bool in_target_col = (extend(col_counter) == idx_val);
            UInt#(16) next_col = (col_counter + 1 == rg_num_cols) ? 0 : col_counter + 1;
            // See RowWiseAppend.bsv's header comment on `did_output`: this
            // must be a plain local Bool, not a read-back of the
            // just-written `output_message` DWire (which would always
            // observe the pre-rule value, i.e. always False here).
            Bool did_output = False;

            if (in_target_col &&& vector_message.body matches tagged Tag_Inner .v_tuple) begin
                let {v_data, v_st, v_et, v_tst} = v_tuple;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(v_data, t_st, t_et, t_tst),
                    id: tensor_message.id
                };
                consume_vector <= True;
                consume_tensor <= True;
                did_output = True;
            end else if (!in_target_col) begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner t_tuple,
                    id: tensor_message.id
                };
                consume_tensor <= True;
                did_output = True;
            end

            if (did_output) begin
                consume_index <= consume_index_now;
                next_have_index.wset(True);
                next_index_val.wset(idx_val);
                next_col_counter.wset(next_col);
            end
        end
    endrule

    interface RecvCommit recv_tensor;
        method Action datain(ChannelMessageBits msg_bits);
            tensor_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_tensor;
        endmethod
    endinterface

    interface RecvCommit recv_vector;
        method Action datain(ChannelMessageBits msg_bits);
            vector_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_vector;
        endmethod
    endinterface

    interface RecvCommit recv_index;
        method Action datain(ChannelMessageBits msg_bits);
            index_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_index;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
            if (next_have_index.wget() matches tagged Valid .v) have_index <= v;
            if (next_index_val.wget() matches tagged Valid .v) index_val <= v;
            if (next_col_counter.wget() matches tagged Valid .v) col_counter <= v;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ColWiseAppend .x) begin
            rg_num_cols <= x.num_cols;
            have_index <= False;
            index_val <= 0;
            col_counter <= 0;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
