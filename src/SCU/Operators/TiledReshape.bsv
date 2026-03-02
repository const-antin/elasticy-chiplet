import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_TILEDRESHAPE
`define DEBUG_TILEDRESHAPE_DISPLAY(args) $display args
`else
`define DEBUG_TILEDRESHAPE_DISPLAY(args) if (False) $display args
`endif

typedef 4 ACCUM_TILED_RETILE_NUM_INPUTS;
typedef 4 ACCUM_TILED_RETILE_NUM_OUTPUTS;

// TiledReshape
interface TileReshape_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
// Reshape of Rank 3 with tile-size padding
module mkTiledReshape#(
    Bit#(4) stage_position
    ) (TileReshape_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(8)) chunk_size <- mkRegU;
    Reg#(UInt#(8)) num_cols <- mkRegU;
    Reg#(UInt#(8)) num_rows <- mkRegU;
    Reg#(Maybe#(Scalar)) pad_value <- mkRegU;

    Reg#(UInt#(8)) count_this_rank <- mkRegU;
    Reg#(UInt#(8)) row_this_rank <- mkRegU;
    Reg#(UInt#(8)) col_this_rank <- mkRegU;
    Reg#(Bool) started_padding <- mkRegU;

    RWire#(UInt#(8)) next_count_this_rank <- mkRWire();
    RWire#(UInt#(8)) next_row_this_rank <- mkRWire();
    RWire#(UInt#(8)) next_col_this_rank <- mkRWire();
    RWire#(Bool) next_dequeue_input <- mkRWire();
    RWire#(Bool) next_started_padding <- mkRWire();
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED &&& !reconfiguring &&& input_message.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .et});
        if (st == 0 || st == 1) begin 
            next_dequeue_input.wset(True);
            output_message <= tagged Valid ChannelMessage {body: input_message.body, id: input_message.id};
            next_col_this_rank.wset(col_this_rank + 1 == num_cols ? 0 : col_this_rank + 1);
            next_row_this_rank.wset(st == 1 ? row_this_rank + 1 : row_this_rank);
        
        end else if (st == 2 &&& et == 0) begin 
            next_dequeue_input.wset(True);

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
            output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, st_, inner_count + 1, et), id: input_message.id};
        end else if (st > 2 || et > 0) begin 
            if (!started_padding) begin 
                if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size) begin 
                    next_dequeue_input.wset(True);
                    next_col_this_rank.wset(0);
                    next_row_this_rank.wset(0);
                    next_count_this_rank.wset(0);
                    output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, et), id: input_message.id};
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
                    output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, 2, inner_count + 1, 0), id: input_message.id};
                end 
            end else begin 
                if (started_padding &&& pad_value matches tagged Valid .v) begin 
                    let bv_packed = pack(replicate(pad_value.Valid));
                    let pad = tagged Tag_Tile bv_packed;
                    if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows && count_this_rank + 1 == chunk_size) begin 
                        next_dequeue_input.wset(True);
                        next_started_padding.wset(False);
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(pad, st + 1, inner_count + 1, et), id: input_message.id};
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(0);
                        next_count_this_rank.wset(0);
                    end else if (col_this_rank + 1 < num_cols) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(pad, 0, inner_count + 1, 0), id: input_message.id};
                        next_col_this_rank.wset(col_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(pad, 1, inner_count + 1, 0), id: input_message.id};
                        next_col_this_rank.wset(0);
                        next_row_this_rank.wset(row_this_rank + 1);
                    end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                        output_message <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(pad, 2, inner_count + 1, 0), id: input_message.id};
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

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .x) begin 
            chunk_size <= x.chunk_size; num_cols <= x.num_cols; num_rows <= x.num_rows; pad_value <= x.pad_value;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 


        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_TiledReshape TiledReshapeState {
                col_this_rank: col_this_rank,
                count_this_rank: count_this_rank,
                row_this_rank: row_this_rank,
                started_padding: started_padding
            };
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        if (state matches tagged Tag_TiledReshape .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            col_this_rank <= s.col_this_rank;
            count_this_rank <= s.count_this_rank;
            row_this_rank <= s.row_this_rank;
            started_padding <= s.started_padding;
            configured <= CONFIGURED;
        end
        reconfiguring.send();
    endmethod

    method Action set_default_config();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            col_this_rank <= 0;
            count_this_rank <= 0;
            row_this_rank <= 0;
            started_padding <= False;
            configured <= CONFIGURED;
        end
        reconfiguring.send();
    endmethod

    method Bool active();
        return activityWire;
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
            activityWire <= True;

            if (next_dequeue_input.wget() matches tagged Valid .v) begin
                input_used <= v;
            end
            if (next_count_this_rank.wget() matches tagged Valid .v) begin
                $display("Setting count_this_rank to %d", v);
                count_this_rank <= v;
            end
            if (next_row_this_rank.wget() matches tagged Valid .v) begin
                $display("Setting row_this_rank to %d", v);
                row_this_rank <= v;
            end
            if (next_col_this_rank.wget() matches tagged Valid .v) begin
                $display("Setting col_this_rank to %d", v);
                col_this_rank <= v;
            end
            if (next_started_padding.wget() matches tagged Valid .v) begin
                $display("Setting started_padding to %d", v);
                started_padding <= v;
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface
endmodule