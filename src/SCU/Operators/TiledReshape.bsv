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

    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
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
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED && !reconfiguring);
        if (input_message.body matches tagged Tag_Data .current) begin
            `DEBUG_TILEDRESHAPE_DISPLAY(("Reshape: input: %s", fshow(current)));
            `DEBUG_TILEDRESHAPE_DISPLAY(("Col this rank: %d, Row this rank: %d, count: %d", col_this_rank, row_this_rank, count_this_rank));

            let col = col_this_rank;
            let row = row_this_rank;
            let count = count_this_rank;
            
            let st = tpl_2(current);

            if (st == 0) begin 
                col_this_rank <= col_this_rank + 1;
                if (col + 1 >= num_cols) begin 
                    `DEBUG_TILEDRESHAPE_DISPLAY(("Col overflow"));
                    $finish(-1);
                end 
            end else if (st == 1) begin
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                if (col != num_cols) begin 
                    `DEBUG_TILEDRESHAPE_DISPLAY(("Reshape: Error: Tokens until rank 1 did not shape a tile."));
                    $finish(-1);
                end
                if ((row + 1) >= num_rows) begin 
                    `DEBUG_TILEDRESHAPE_DISPLAY(("Reshape: Row overflow"));
                    $finish(-1);
                end 
            end 
            
            if (st < 2) begin 
                compute_output <= tagged Valid ChannelMessage {body: input_fifo.first.body, id: input_fifo.first.id};
                input_used <= True;
                activityWire <= True;
            end else if (st == 2) begin 
                if (col + 1 != num_cols || row + 1 != num_rows) begin 
                    `DEBUG_TILEDRESHAPE_DISPLAY(("invalid st2"));
                    $finish(-1);
                end
                row_this_rank <= 0;
                col_this_rank <= 0;

                let st_ = tpl_2(current);
                if (count_this_rank + 1 == chunk_size) begin
                    st_ = st_ + 1;
                    count_this_rank <= 0;
                end else begin 
                    count_this_rank <= count_this_rank + 1;
                end 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(current), st_), id: input_fifo.first.id};
                input_used <= True;
                activityWire <= True;
            end else begin
                let el = input_fifo.first.body.Tag_Data;
                if (started_padding) begin 
                    if (pad_value matches tagged Valid .v) begin 
                        let bv_packed = pack(replicate(pad_value.Valid));
                        el = tuple2(tagged Tag_Tile bv_packed, 0);
                    end else begin 
                        `DEBUG_TILEDRESHAPE_DISPLAY(("Would have to pad, but don't have pad value"));
                        $finish(-1);
                    end 
                end
                if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                    col_this_rank <= 0;
                    row_this_rank <= 0;
                    if (count + 1 == chunk_size) begin 
                        compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), tpl_2(current) + 1), id: input_fifo.first.id};
                        count_this_rank <= 0;
                        started_padding <= False;
                        input_used <= True;
                        activityWire <= True;
                    end else begin 
                        compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id};
                        count_this_rank <= count + 1;
                        started_padding <= True;
                        input_used <= True;
                        activityWire <= True;
                    end 
                end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1), id: input_fifo.first.id};
                    col_this_rank <= col_this_rank + 1;
                    row_this_rank <= row_this_rank + 1;
                    started_padding <= True;
                    input_used <= True;
                    activityWire <= True;
                end else if (col_this_rank + 1 < num_cols) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id};
                    col_this_rank <= col_this_rank + 1;
                    started_padding <= True;
                    input_used <= True;
                    activityWire <= True;
                end else begin 
                    `DEBUG_TILEDRESHAPE_DISPLAY(("Reshape: Invalid case"));
                    $finish(-1);
                end 
            end 
        end
        else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank >= 0) begin 
            let count = count_this_rank;
            let bv_packed = pack(replicate(pad_value.Valid));
            let el = tuple2(tagged Tag_Tile bv_packed, 0);

            if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                col_this_rank <= 0;
                row_this_rank <= 0;
                if (count + 1 == chunk_size) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 3), id: input_fifo.first.id};
                    count_this_rank <= 0;
                    input_used <= True;
                    activityWire <= True;
                end else begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id};
                    count_this_rank <= count + 1;
                    input_used <= True;
                    activityWire <= True;
                end 
            end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1), id: input_fifo.first.id};
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                input_used <= True;
                activityWire <= True;
            end else if (col_this_rank + 1 < num_cols) begin 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id};
                col_this_rank <= col_this_rank + 1;
                input_used <= True;
                activityWire <= True;
            end else begin 
                `DEBUG_TILEDRESHAPE_DISPLAY(("Reshape: Invalid case"));
                $finish(-1);
            end 
        end 
        else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank == 0) begin 
            compute_output <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id};
            input_used <= True;
            activityWire <= True;
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        let prev_configured = configured;
        configured <= NOT_SELECTED;
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .x) begin 
            chunk_size <= x.chunk_size; num_cols <= x.num_cols; num_rows <= x.num_rows; pad_value <= x.pad_value;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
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
    
    method Action set_state(ReconfigurableComputeUnitState state);
        if (state matches tagged Tag_TiledReshape .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            col_this_rank <= s.col_this_rank;
            count_this_rank <= s.count_this_rank;
            row_this_rank <= s.row_this_rank;
            started_padding <= s.started_padding;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            col_this_rank <= 0;
            count_this_rank <= 0;
            row_this_rank <= 0;
            started_padding <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod

        method Bool accept();
            return input_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            
            activityWire <= True;
        endmethod

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod
    endinterface
endmodule

module mkTiledReshapeTest (Empty);
    let in_fifos <- replicateM(mkFIFOF);
    let out_fifos <- replicateM(mkFIFOF);
    Reg#(SelectedMU) selected_mu <- mkReg(TiledReshape_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkRegU;
    Bit#(4) stage_position = 0;
    let tiledreshape <- mkTiledReshape(in_fifos, out_fifos, selected_mu, my_id, stage_position);
endmodule
