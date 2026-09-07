import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`define DEBUG_COLWISEAPPEND 0
`define DEBUG_COLWISEAPPEND_DISPLAY(args) (`DEBUG_COLWISEAPPEND != 0 ? $display args : noAction)

// Transpose row zero of the physical vector tile into one scalar column of
// the physical tensor tile. Tiles are packed in row-major scalar order.
function Tile replaceTileColumn(Tile tensor, Tile vector, UInt#(32) column_idx);
    Integer scalar_bits = valueOf(SizeOf#(Scalar));
    Integer tile_size = valueOf(TILE_SIZE);
    Tile result = tensor;
    for (Integer row = 0; row < tile_size; row = row + 1) begin
        for (Integer col = 0; col < tile_size; col = col + 1) begin
            if (column_idx == fromInteger(col)) begin
                Integer dst = row * tile_size + col;
                Integer src = row;
                Bit#(SizeOf#(Scalar)) scalar =
                    vector[((src + 1) * scalar_bits) - 1 : src * scalar_bits];
                result[((dst + 1) * scalar_bits) - 1 : dst * scalar_bits] = scalar;
            end
        end
    end
    return result;
endfunction

// Append a logical row-form vector as one column of each logical matrix. For
// every physical tensor tile-grid row, skip complete column tiles until the
// selected one, patch its packed scalar column, and forward the row tail. The
// index remains at the input head until the logical matrix boundary, matching
// the reference model's peek-then-dequeue convention.
interface ColWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    interface RecvCommit#(ChannelMessageBits) recv_tensor;
    interface RecvCommit#(ChannelMessageBits) recv_vector;
    interface RecvCommit#(ChannelMessageBits) recv_index;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    CWA_WAIT_INDEX,
    CWA_SEEK_COLUMN,
    CWA_PATCH_COLUMN,
    CWA_DRAIN_ROW
} ColWiseAppendState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkColWiseAppend#(Bit#(4) stage_position) (ColWiseAppend_IFC);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ColWiseAppendState) state <- mkRegU;
    Reg#(UInt#(32)) column_index <- mkRegU;
    Reg#(UInt#(32)) remaining_column <- mkRegU;

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    PulseWire consume_tensor <- mkPulseWire;
    PulseWire consume_vector <- mkPulseWire;
    PulseWire consume_index <- mkPulseWire;
    Wire#(Bool) end_token_acked <- mkDWire(False);

    Wire#(ColWiseAppendState) next_state <- mkDWire(state);
    Wire#(UInt#(32)) next_remaining_column <- mkDWire(remaining_column);
    Wire#(Bool) patch_consumes_vector <- mkDWire(False);
    Wire#(Bool) matrix_consumes_index <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // Latch but do not dequeue the index. Its producer continues presenting
    // the same head element until the matrix's st >= 2 tile is acknowledged.
    rule latch_index if (configured == CONFIGURED &&& !reconfiguring &&&
                         state == CWA_WAIT_INDEX &&&
                         index_message.body matches tagged Tag_Data .i_tuple &&&
                         tpl_1(i_tuple) matches tagged Tag_Tile .i_tile);
        let idx = unpack(truncate(i_tile));
        column_index <= idx;
        remaining_column <= idx;
        state <= CWA_SEEK_COLUMN;
    endrule

    rule select_target_column if (configured == CONFIGURED &&& !reconfiguring &&&
                                  state == CWA_SEEK_COLUMN &&&
                                  remaining_column < fromInteger(valueOf(TILE_SIZE)));
        state <= CWA_PATCH_COLUMN;
    endrule

    rule forward_before_target if (configured == CONFIGURED &&& !reconfiguring &&&
                                   state == CWA_SEEK_COLUMN &&&
                                   remaining_column >= fromInteger(valueOf(TILE_SIZE)) &&&
                                   tensor_message.body matches tagged Tag_Data .t_tuple &&&
                                   tpl_1(t_tuple) matches tagged Tag_Tile .*);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data t_tuple,
            id: tensor_message.id
        };
        next_remaining_column <= remaining_column - fromInteger(valueOf(TILE_SIZE));
    endrule

    rule patch_target_column if (configured == CONFIGURED &&& !reconfiguring &&&
                                 state == CWA_PATCH_COLUMN &&&
                                 tensor_message.body matches tagged Tag_Data .t_tuple &&&
                                 tpl_1(t_tuple) matches tagged Tag_Tile .t_tile &&&
                                 vector_message.body matches tagged Tag_Data .v_tuple &&&
                                 tpl_1(v_tuple) matches tagged Tag_Tile .v_tile);
        let st = tpl_2(t_tuple);
        let patched = replaceTileColumn(t_tile, v_tile, remaining_column);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile patched, st, tpl_3(t_tuple)),
            id: tensor_message.id
        };
        patch_consumes_vector <= True;
        if (st >= 2) begin
            next_state <= CWA_WAIT_INDEX;
            matrix_consumes_index <= True;
        end else if (st >= 1) begin
            next_state <= CWA_SEEK_COLUMN;
            next_remaining_column <= column_index;
        end else begin
            next_state <= CWA_DRAIN_ROW;
        end
    endrule

    rule forward_row_tail if (configured == CONFIGURED &&& !reconfiguring &&&
                              state == CWA_DRAIN_ROW &&&
                              tensor_message.body matches tagged Tag_Data .t_tuple &&&
                              tpl_1(t_tuple) matches tagged Tag_Tile .*);
        let st = tpl_2(t_tuple);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data t_tuple,
            id: tensor_message.id
        };
        if (st >= 2) begin
            next_state <= CWA_WAIT_INDEX;
            matrix_consumes_index <= True;
        end else if (st >= 1) begin
            next_state <= CWA_SEEK_COLUMN;
            next_remaining_column <= column_index;
        end
    endrule

    rule handle_end_token if (configured == CONFIGURED &&& !reconfiguring &&&
                              state == CWA_WAIT_INDEX &&&
                              tensor_message.body matches tagged Tag_EndToken &&&
                              vector_message.body matches tagged Tag_EndToken &&&
                              index_message.body matches tagged Tag_EndToken);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: tensor_message.id
        };
    endrule

    interface RecvCommit recv_tensor;
        method Action datain(ChannelMessageBits msg_bits);
            tensor_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_tensor || end_token_acked;
        endmethod
    endinterface

    interface RecvCommit recv_vector;
        method Action datain(ChannelMessageBits msg_bits);
            vector_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_vector || end_token_acked;
        endmethod
    endinterface

    interface RecvCommit recv_index;
        method Action datain(ChannelMessageBits msg_bits);
            index_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_index || end_token_acked;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                end_token_acked <= True;
            end else begin
                consume_tensor.send();
                if (patch_consumes_vector) consume_vector.send();
                if (matrix_consumes_index) consume_index.send();
                state <= next_state;
                remaining_column <= next_remaining_column;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ColWiseAppend .x) begin
            column_index <= 0;
            remaining_column <= 0;
            state <= CWA_WAIT_INDEX;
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
