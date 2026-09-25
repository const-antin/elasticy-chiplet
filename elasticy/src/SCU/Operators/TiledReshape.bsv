import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_TILEDRESHAPE 0
`define DEBUG_TILEDRESHAPE_DISPLAY(args) (`DEBUG_TILEDRESHAPE != 0 ? $display args : noAction)

typedef 4 ACCUM_TILED_RETILE_NUM_INPUTS;
typedef 4 ACCUM_TILED_RETILE_NUM_OUTPUTS;

// TiledReshape
interface TileReshape_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
// Reshape of Rank 3 with tile-size padding
module mkTiledReshape#(
    Bit#(4) stage_position
    ) (TileReshape_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(16)) chunk_size <- mkRegU;
    Reg#(UInt#(8)) num_cols <- mkRegU;
    Reg#(UInt#(8)) num_rows <- mkRegU;
    Reg#(Maybe#(Scalar)) pad_value <- mkRegU;

    Reg#(UInt#(16)) count_this_rank <- mkRegU;
    Reg#(UInt#(8)) row_this_rank <- mkRegU;
    Reg#(UInt#(8)) col_this_rank <- mkRegU;
    Reg#(Bool) started_padding <- mkRegU;
    // dfsim tiled_reshape.rs `last_input_st`: st of the most recently consumed
    // real tile, latched so an end-triggered padding walk (which has no live
    // input tile to read st from, unlike the ordinary st>2 case) still bumps
    // the terminal pad tile's st the same way dfsim's `padding_st` does.
    Reg#(StopToken) last_input_st <- mkRegU;
    // dfsim `pending_end`: the input stream ended while the grid wasn't at a
    // row/col/chunk boundary, so a closing pad walk must finish before the
    // terminal Tag_EndToken can be emitted.
    Reg#(Bool) pending_end <- mkRegU;
    Reg#(GlobalPortID) end_id <- mkRegU;
    Reg#(StopToken) end_padding_st <- mkRegU;

    RWire#(UInt#(16)) next_count_this_rank <- mkRWire();
    RWire#(UInt#(8)) next_row_this_rank <- mkRWire();
    RWire#(UInt#(8)) next_col_this_rank <- mkRWire();
    RWire#(Bool) next_dequeue_input <- mkRWire();
    RWire#(Bool) next_started_padding <- mkRWire();
    RWire#(StopToken) next_last_input_st <- mkRWire();
    RWire#(Bool) next_pending_end <- mkRWire();
    RWire#(GlobalPortID) next_end_id <- mkRWire();
    RWire#(StopToken) next_end_padding_st <- mkRWire();
    
    Wire#(Bool) input_used <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED &&& !reconfiguring &&& input_message.body matches tagged Tag_Data {.inner_data, .st, .t_st});
        if (st == 0 || st == 1) begin
            next_dequeue_input.wset(True);
            next_last_input_st.wset(st);
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(inner_data, st, 0), id: input_message.id};
            next_col_this_rank.wset(col_this_rank + 1 == num_cols ? 0 : col_this_rank + 1);
            next_row_this_rank.wset(st == 1 ? row_this_rank + 1 : row_this_rank);

        end else if (st == 2) begin
            next_dequeue_input.wset(True);
            next_last_input_st.wset(st);

            next_row_this_rank.wset(0);
            next_col_this_rank.wset(0);
            
            let st_;
            if (count_this_rank + 1 == chunk_size) begin
                st_ = st + 1;
                next_count_this_rank.wset(0);
            end else begin 
                st_ = st;
                next_count_this_rank.wset(count_this_rank + 1);
            end
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(inner_data, st_, 0), id: input_message.id};
        end else if (st > 2) begin 
            if (!started_padding) begin 
                // A real tile occupies this position, including the origin.
                // Only the final position completes the chunk without padding.
                if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size) begin 
                    next_dequeue_input.wset(True);
                    next_last_input_st.wset(st);
                    next_col_this_rank.wset(0);
                    next_row_this_rank.wset(0);
                    next_count_this_rank.wset(0);
                    output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(inner_data, st + 1, 0), id: input_message.id};
                end else begin
                    next_started_padding.wset(True);
                    if (col_this_rank + 1 < num_cols) begin 
                        next_col_this_rank.wset(col_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(row_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(0);
                        next_count_this_rank.wset(count_this_rank + 1);
                    end
                    output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(inner_data, 2, 0), id: input_message.id};
                end 
            end else begin 
                if (started_padding &&& pad_value matches tagged Valid .v) begin 
                    let bv_packed = pack(replicate(pad_value.Valid));
                    let pad = tagged Tag_Tile bv_packed;
                    if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size) begin
                        next_dequeue_input.wset(True);
                        next_last_input_st.wset(st);
                        next_started_padding.wset(False);
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, st + 1, 0), id: input_message.id};
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(0);
                        next_count_this_rank.wset(0);
                    end else if (col_this_rank + 1 < num_cols) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 0, 0), id: input_message.id};
                        next_col_this_rank.wset(col_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 1, 0), id: input_message.id};
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(row_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 2, 0), id: input_message.id};
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(0);
                        next_count_this_rank.wset(count_this_rank + 1);
                    end else begin 
                        $display("FATAL: Reshape: Invalid case");
                        $display("col_this_rank: %d, row_this_rank: %d, count_this_rank: %d", col_this_rank, row_this_rank, count_this_rank);
                        $finish(-1);
                    end 
                end 
            end 
        end else begin
            `DEBUG_TILEDRESHAPE_DISPLAY(("FATAL: Reshape: Invalid case"));
            $finish(-1);
        end
    endrule

    // dfsim `on_input_end`: the input stream ended. If the grid is exactly at
    // a row/col/chunk boundary, forward the end immediately; otherwise latch
    // the closing padding walk (drain_end_padding, below) and defer the
    // terminal Tag_EndToken until that walk completes.
    rule handle_end_token if (configured == CONFIGURED &&& !reconfiguring &&& !started_padding &&& !pending_end
                             &&& input_message.body matches tagged Tag_EndToken);
        Bool at_boundary = (col_this_rank == 0 && row_this_rank == 0 && count_this_rank == 0) ||
                            (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size);
        next_dequeue_input.wset(True);
        if (at_boundary) begin
            output_message <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: input_message.id };
        end else begin
            next_started_padding.wset(True);
            next_pending_end.wset(True);
            next_end_id.wset(input_message.id);
            next_end_padding_st.wset(last_input_st);
        end
    endrule

    // Continues an end-triggered padding walk. Unlike the ordinary st>2 case
    // (where the still-unconsumed triggering tile keeps `input_message`
    // Tag_Data-shaped for the whole walk), the input stream has already ended
    // here, so this is a separate rule not gated on Tag_Data, using the
    // latched `end_id`/`end_padding_st` instead of reading the input wire.
    rule drain_end_padding if (configured == CONFIGURED &&& !reconfiguring &&& started_padding &&& pending_end
                              &&& pad_value matches tagged Valid .v);
        let bv_packed = pack(replicate(pad_value.Valid));
        let pad = tagged Tag_Tile bv_packed;
        if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size) begin
            next_started_padding.wset(False);
            next_col_this_rank.wset(0);
            next_row_this_rank.wset(0);
            next_count_this_rank.wset(0);
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, end_padding_st + 1, 0), id: end_id};
        end else if (col_this_rank + 1 < num_cols) begin
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 0, 0), id: end_id};
            next_col_this_rank.wset(col_this_rank + 1);
        end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 1, 0), id: end_id};
            next_col_this_rank.wset(0);
            next_row_this_rank.wset(row_this_rank + 1);
        end else begin
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(pad, 2, 0), id: end_id};
            next_col_this_rank.wset(0);
            next_row_this_rank.wset(0);
            next_count_this_rank.wset(count_this_rank + 1);
        end
    endrule

    // Fires exactly once the closing padding walk (if any) has fully
    // drained; recomputes/re-offers the same Tag_EndToken every cycle from
    // the persistent `pending_end`/`end_id` registers until SendCommit.ack()
    // actually consumes it, so it can't be silently dropped under
    // backpressure the way a one-shot DWire write would be.
    rule emit_pending_end_token if (configured == CONFIGURED &&& !reconfiguring &&& !started_padding &&& pending_end);
        next_pending_end.wset(False);
        output_message <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: end_id };
    endrule

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .x) begin 
            chunk_size <= x.chunk_size; num_cols <= x.num_cols; num_rows <= x.num_rows; pad_value <= x.pad_value;
            rg_outputs_end_token_acked[0] <= False;
            col_this_rank <= 0;
            count_this_rank <= 0;
            row_this_rank <= 0;
            started_padding <= False;
            last_input_st <= 0;
            pending_end <= False;
            end_padding_st <= 0;
            configured <= CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod
    

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();

            if (next_dequeue_input.wget() matches tagged Valid .v) begin
                input_used <= v;
            end
            if (next_count_this_rank.wget() matches tagged Valid .v) begin
                // $display("Setting count_this_rank to %d", v);
                count_this_rank <= v;
            end
            if (next_row_this_rank.wget() matches tagged Valid .v) begin
                // $display("Setting row_this_rank to %d", v);
                row_this_rank <= v;
            end
            if (next_col_this_rank.wget() matches tagged Valid .v) begin
                // $display("Setting col_this_rank to %d", v);
                col_this_rank <= v;
            end
            if (next_started_padding.wget() matches tagged Valid .v) begin
                // $display("Setting started_padding to %d", v);
                started_padding <= v;
            end
            if (next_last_input_st.wget() matches tagged Valid .v) begin
                last_input_st <= v;
            end
            if (next_pending_end.wget() matches tagged Valid .v) begin
                pending_end <= v;
            end
            if (next_end_id.wget() matches tagged Valid .v) begin
                end_id <= v;
            end
            if (next_end_padding_st.wget() matches tagged Valid .v) begin
                end_padding_st <= v;
            end

            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
