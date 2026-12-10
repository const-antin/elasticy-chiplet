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
    Integer n = valueOf(TILE_SIZE);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) t = unpack(tensor);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) v = unpack(vector);
    Vector#(TILE_SIZE, Bool) selected = newVector;
    for (Integer i = 0; i < n; i = i + 1)
        selected[i] = column_idx == fromInteger(i);

    // Build independent scalar outputs, not a chain of conditional updates
    // to the whole tile. An out-of-range index selects no replacement.
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) result = newVector;
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            result[row * n + col] = selected[col] ? v[row] : t[row * n + col];
    return pack(result);
endfunction

// Append a logical row-form vector as one column of each logical matrix. For
// every physical tensor tile-grid row, skip complete column tiles until the
// selected one, patch its packed scalar column, and forward the row tail. The
// index remains at the input head until the logical matrix boundary, matching
// the reference model's peek-then-dequeue convention.
interface ColWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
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
    // Port 0 configures before port 1 reads/acks; the pulse gates reconfiguration.
    Reg#(ConfiguredState) configured[2] <- mkCReg(2, NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ColWiseAppendState) state[2] <- mkCReg(2, CWA_WAIT_INDEX);
    Reg#(UInt#(32)) column_index[2] <- mkCReg(2, 0);
    Reg#(UInt#(32)) remaining_column[2] <- mkCReg(2, 0);

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    PulseWire consume_tensor <- mkPulseWire;
    PulseWire consume_vector <- mkPulseWire;
    PulseWire consume_index <- mkPulseWire;
    Wire#(Bool) end_token_acked <- mkDWire(False);

    Wire#(ColWiseAppendState) next_state <- mkDWire(state[1]);
    Wire#(UInt#(32)) next_remaining_column <- mkDWire(remaining_column[1]);
    Wire#(Bool) patch_consumes_vector <- mkDWire(False);
    Wire#(Bool) matrix_consumes_index <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    Wire#(UInt#(32)) next_column_index <- mkDWire(column_index[1]);

    // Index selection and row restart are combinational, so even consecutive
    // singleton matrices can patch on every cycle without internal tile state.
    rule compute_data (configured[1] == CONFIGURED &&& !reconfiguring &&&
        tensor_message.body matches tagged Tag_Data .t_tuple &&&
        tpl_1(t_tuple) matches tagged Tag_Tile .t_tile);
            Bool have_index = state[1] != CWA_WAIT_INDEX;
            UInt#(32) original = column_index[1];
            UInt#(32) remaining = remaining_column[1];
            ColWiseAppendState effective = state[1];
            if (state[1] == CWA_WAIT_INDEX) begin
                if (index_message.body matches tagged Tag_Data .i_tuple &&&
                    tpl_1(i_tuple) matches tagged Tag_Tile .i_tile) begin
                    original = unpack(truncate(i_tile));
                    remaining = original;
                    effective = CWA_SEEK_COLUMN;
                    have_index = True;
                end
            end
            if (effective == CWA_SEEK_COLUMN && remaining < fromInteger(valueOf(TILE_SIZE)))
                effective = CWA_PATCH_COLUMN;
            if (have_index) begin
                let st = tpl_2(t_tuple);
                Tile result = t_tile;
                Bool ready = True;
                ColWiseAppendState following = effective;
                if (effective == CWA_PATCH_COLUMN) begin
                    ready = False;
                    if (vector_message.body matches tagged Tag_Data .v_tuple &&&
                        tpl_1(v_tuple) matches tagged Tag_Tile .v_tile) begin
                        result = replaceTileColumn(t_tile, v_tile, remaining);
                        ready = True;
                    end
                    following = CWA_DRAIN_ROW;
                end
                if (effective == CWA_SEEK_COLUMN) begin
                    if (st >= 1) begin
                        $display("ERROR ColWiseAppend index out of range at row boundary");
                        $finish(1);
                    end
                    remaining = remaining - fromInteger(valueOf(TILE_SIZE));
                end else if (st >= 2) following = CWA_WAIT_INDEX;
                else if (st >= 1) begin
                    following = CWA_SEEK_COLUMN;
                    remaining = original;
                end
                if (ready) begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(tagged Tag_Tile result, st, tpl_3(t_tuple)), id: tensor_message.id};
                    next_state <= following;
                    next_remaining_column <= remaining;
                    next_column_index <= original;
                    patch_consumes_vector <= effective == CWA_PATCH_COLUMN;
                    matrix_consumes_index <= following == CWA_WAIT_INDEX;
                end
            end
    endrule

    rule handle_end_token if (configured[1] == CONFIGURED &&& !reconfiguring &&&
                              state[1] == CWA_WAIT_INDEX &&&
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
                state[1] <= next_state;
                remaining_column[1] <= next_remaining_column;
                column_index[1] <= next_column_index;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ColWiseAppend .x) begin
            column_index[0] <= 0;
            remaining_column[0] <= 0;
            state[0] <= CWA_WAIT_INDEX;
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
