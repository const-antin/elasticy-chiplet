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
    Integer n = valueOf(TILE_SIZE);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) t = unpack(tensor);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) v = unpack(vector);
    Vector#(TILE_SIZE, Bool) selected = newVector;
    for (Integer i = 0; i < n; i = i + 1)
        selected[i] = row_idx == fromInteger(i);

    // Build independent scalar outputs, not a chain of conditional updates
    // to the whole tile. An out-of-range index selects no replacement.
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) result = newVector;
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            result[row * n + col] = selected[row] ? v[col] : t[row * n + col];
    return pack(result);
endfunction

// Append a logical vector as one row of each logical matrix. The index is a
// scalar in the low bits of index's Tag_Tile. Rows before the physical tile
// row containing the index pass through unchanged; the selected packed row is
// replaced across that whole tile-grid row; the matrix tail then passes
// through unchanged. One index is consumed with the first tensor transaction
// of each matrix.
interface RowWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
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
    // Port 0 configures before port 1 reads/acks; the pulse gates reconfiguration.
    Reg#(ConfiguredState) configured[2] <- mkCReg(2, NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(RowWiseAppendState) state[2] <- mkCReg(2, RWA_WAIT_INDEX);
    Reg#(StopToken) row_rank[2] <- mkCReg(2, 0);
    Reg#(UInt#(32)) remaining_row[2] <- mkCReg(2, 0);

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    PulseWire consume_tensor <- mkPulseWire;
    PulseWire consume_vector <- mkPulseWire;
    PulseWire consume_index <- mkPulseWire;
    Wire#(Bool) end_token_acked <- mkDWire(False);

    Wire#(RowWiseAppendState) next_state <- mkDWire(state[1]);
    Wire#(UInt#(32)) next_remaining_row <- mkDWire(remaining_row[1]);
    Wire#(Bool) patch_consumes_vector <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    Wire#(Bool) starts_matrix <- mkDWire(False);

    // Resolve index loading and tile selection in the transaction itself.
    // Only narrow state commits on ack; stalled payload remains upstream.
    rule compute_data (configured[1] == CONFIGURED &&& !reconfiguring &&&
        tensor_message.body matches tagged Tag_Data .t_tuple &&&
        tpl_1(t_tuple) matches tagged Tag_Tile .t_tile);
            Bool have_index = state[1] != RWA_WAIT_INDEX;
            UInt#(32) remaining = remaining_row[1];
            RowWiseAppendState effective = state[1];
            if (state[1] == RWA_WAIT_INDEX) begin
                if (index_message.body matches tagged Tag_Data .i_tuple &&&
                    tpl_1(i_tuple) matches tagged Tag_Tile .i_tile) begin
                    remaining = unpack(truncate(i_tile));
                    effective = RWA_SEEK_ROW;
                    have_index = True;
                end
            end
            if (effective == RWA_SEEK_ROW && remaining < fromInteger(valueOf(TILE_SIZE)))
                effective = RWA_PATCH_ROW;
            if (have_index) begin
                let st = tpl_2(t_tuple);
                Tile result = t_tile;
                Bool ready = True;
                RowWiseAppendState following = effective;
                if (effective == RWA_PATCH_ROW) begin
                    ready = False;
                    if (vector_message.body matches tagged Tag_Data .v_tuple &&&
                        tpl_1(v_tuple) matches tagged Tag_Tile .v_tile) begin
                        result = replaceTileRow(t_tile, v_tile, remaining);
                        ready = True;
                    end
                    following = st >= 2 ? RWA_WAIT_INDEX :
                        (st >= row_rank[1] ? RWA_DRAIN_MATRIX : RWA_PATCH_ROW);
                end else if (effective == RWA_SEEK_ROW) begin
                    if (st >= 2) begin
                        $display("ERROR RowWiseAppend index out of range at matrix boundary");
                        $finish(1);
                    end
                    if (st >= row_rank[1]) remaining = remaining - fromInteger(valueOf(TILE_SIZE));
                end else if (st >= 2) following = RWA_WAIT_INDEX;
                if (ready) begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(tagged Tag_Tile result, st, tpl_3(t_tuple)), id: tensor_message.id};
                    next_state <= following;
                    next_remaining_row <= remaining;
                    patch_consumes_vector <= effective == RWA_PATCH_ROW;
                    starts_matrix <= state[1] == RWA_WAIT_INDEX;
                end
            end
    endrule

    rule handle_end_token if (configured[1] == CONFIGURED &&& !reconfiguring &&&
                              state[1] == RWA_WAIT_INDEX &&&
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
                if (starts_matrix) consume_index.send();
                state[1] <= next_state;
                remaining_row[1] <= next_remaining_row;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RowWiseAppend .x) begin
            row_rank[0] <= x.row_rank;
            remaining_row[0] <= 0;
            state[0] <= RWA_WAIT_INDEX;
            configured[0] <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured[0] <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
