import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`define DEBUG_ROWWISEAPPEND 0
`define DEBUG_ROWWISEAPPEND_DISPLAY(args) (`DEBUG_ROWWISEAPPEND != 0 ? $display args : noAction)

// Replace one scalar row of a physical tensor tile with row zero of the
// physical vector tile. Tiles are packed in row-major scalar order.
function Tile replaceTileRow(Tile tensor, Tile vector, UInt#(32) row_idx);
    Integer scalar_bits = valueOf(SizeOf#(Scalar));
    Integer tile_size = valueOf(TILE_SIZE);
    Tile result = tensor;
    for (Integer row = 0; row < tile_size; row = row + 1) begin
        for (Integer col = 0; col < tile_size; col = col + 1) begin
            if (row_idx == fromInteger(row)) begin
                Integer dst = row * tile_size + col;
                Integer src = col;
                Bit#(SizeOf#(Scalar)) scalar =
                    vector[((src + 1) * scalar_bits) - 1 : src * scalar_bits];
                result[((dst + 1) * scalar_bits) - 1 : dst * scalar_bits] = scalar;
            end
        end
    end
    return result;
endfunction

// Append a logical vector as one row of each logical matrix. The index is a
// scalar in the low bits of index's Tag_Tile. Rows before the physical tile
// row containing the index pass through unchanged; the selected packed row is
// replaced across that whole tile-grid row; the matrix tail then passes
// through unchanged. One index is consumed at the start of each matrix.
interface RowWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    interface RecvCommit#(ChannelMessageBits) recv_tensor;
    interface RecvCommit#(ChannelMessageBits) recv_vector;
    interface RecvCommit#(ChannelMessageBits) recv_index;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    RWA_WAIT_INDEX,
    RWA_SEEK_ROW,
    RWA_PATCH_ROW,
    RWA_DRAIN_MATRIX
} RowWiseAppendState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkRowWiseAppend#(Bit#(4) stage_position) (RowWiseAppend_IFC);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(RowWiseAppendState) state <- mkRegU;
    Reg#(StopToken) row_rank <- mkRegU;
    Reg#(UInt#(32)) remaining_row <- mkRegU;

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    PulseWire consume_tensor <- mkPulseWire;
    PulseWire consume_vector <- mkPulseWire;
    PulseWire consume_index <- mkPulseWire;
    Wire#(Bool) end_token_acked <- mkDWire(False);

    Wire#(RowWiseAppendState) next_state <- mkDWire(state);
    Wire#(UInt#(32)) next_remaining_row <- mkDWire(remaining_row);
    Wire#(Bool) patch_consumes_vector <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // The row index is consumed before this matrix's first tensor tile.
    rule load_index if (configured == CONFIGURED &&& !reconfiguring &&&
                        state == RWA_WAIT_INDEX &&&
                        index_message.body matches tagged Tag_Data .i_tuple &&&
                        tpl_1(i_tuple) matches tagged Tag_Tile .i_tile);
        remaining_row <= unpack(truncate(i_tile));
        consume_index.send();
        state <= RWA_SEEK_ROW;
    endrule

    // Turn the absolute row into a physical-tile-local row. Each tensor row
    // boundary skips TILE_SIZE logical rows.
    rule select_target_row if (configured == CONFIGURED &&& !reconfiguring &&&
                               state == RWA_SEEK_ROW &&&
                               remaining_row < fromInteger(valueOf(TILE_SIZE)));
        state <= RWA_PATCH_ROW;
    endrule

    rule forward_before_target if (configured == CONFIGURED &&& !reconfiguring &&&
                                   state == RWA_SEEK_ROW &&&
                                   remaining_row >= fromInteger(valueOf(TILE_SIZE)) &&&
                                   tensor_message.body matches tagged Tag_Data .t_tuple &&&
                                   tpl_1(t_tuple) matches tagged Tag_Tile .*);
        let st = tpl_2(t_tuple);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data t_tuple,
            id: tensor_message.id
        };
        if (st >= row_rank)
            next_remaining_row <= remaining_row - fromInteger(valueOf(TILE_SIZE));
    endrule

    rule patch_target_row if (configured == CONFIGURED &&& !reconfiguring &&&
                              state == RWA_PATCH_ROW &&&
                              tensor_message.body matches tagged Tag_Data .t_tuple &&&
                              tpl_1(t_tuple) matches tagged Tag_Tile .t_tile &&&
                              vector_message.body matches tagged Tag_Data .v_tuple &&&
                              tpl_1(v_tuple) matches tagged Tag_Tile .v_tile);
        let st = tpl_2(t_tuple);
        let patched = replaceTileRow(t_tile, v_tile, remaining_row);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile patched, st, tpl_3(t_tuple)),
            id: tensor_message.id
        };
        patch_consumes_vector <= True;
        if (st >= 2)
            next_state <= RWA_WAIT_INDEX;
        else if (st >= row_rank)
            next_state <= RWA_DRAIN_MATRIX;
    endrule

    rule forward_after_target if (configured == CONFIGURED &&& !reconfiguring &&&
                                  state == RWA_DRAIN_MATRIX &&&
                                  tensor_message.body matches tagged Tag_Data .t_tuple &&&
                                  tpl_1(t_tuple) matches tagged Tag_Tile .*);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data t_tuple,
            id: tensor_message.id
        };
        if (tpl_2(t_tuple) >= 2)
            next_state <= RWA_WAIT_INDEX;
    endrule

    rule handle_end_token if (configured == CONFIGURED &&& !reconfiguring &&&
                              state == RWA_WAIT_INDEX &&&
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
                state <= next_state;
                remaining_row <= next_remaining_row;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RowWiseAppend .x) begin
            row_rank <= x.row_rank;
            remaining_row <= 0;
            state <= RWA_WAIT_INDEX;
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
