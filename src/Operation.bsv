package Operation;

import FIFOF::*;
import FIFO::*;
import Vector::*;
import Assert::*;
import Types::*;
import FileReader::*;
import RamulatorArbiter::*;
import StmtFSM::*;
import Parameters::*;
import GetPut::*;

function Action print_debug(UInt#(64) cycle_count, String module_name, UInt#(32) id);
    return action 
        if (valueOf(PRINT_DEBUG_OPERATION) == 1) begin 
            $display("[Cycle %d, id: %d] Module %s active", cycle_count, id, module_name);
        end 
    endaction;
endfunction

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

function Action enq(Put#(ChannelMessage) x, ChannelMessage d, String m, UInt#(32) id, UInt#(64) cc, UInt#(32) port_);
    return action if (valueOf(PRINT_ENQUEUE) == 1) begin
        if (d matches tagged Tag_Data .current) begin 
            $display("[Cycle %d, ID %d] Module %s enqueued to port %d, Tag_Data st: ", cc, id, m, port_, tpl_2(current));
        end else begin
            $display("[Cycle %d, ID %d] Module %s enqueued to port %d, Data: ", cc, id, m, port_, fshow(d));
        end
    end
    x.put(d);
    endaction;
endfunction

module mkAccum#(UInt#(32) id, Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, UInt#(32) rank, Vector#(1, GetS#(ChannelMessage)) input_fifos,  Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_accum if (input_fifo.first matches tagged Tag_Data .current);
        print_debug(cc, "mkAccum", id);

        input_fifo.deq;

        let data = tpl_1(current);
        let st = tpl_2(current);

        Tile out;
        if (acc matches tagged Valid .tile) begin
            let tile2 = data.Tag_Tile;
            out = func(tile, tile2);
        end else begin
            out = data.Tag_Tile;
        end

        if (st >= rank) begin 
            let out_rank = st - rank;
            acc <= tagged Invalid;
            enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, out_rank), "mkAccum", id, cc, 0);
        end else begin
            acc <= tagged Valid out;
        end

    endrule

endmodule

module mkRepeatStatic#(UInt#(32) id, Int#(32) num_repeats,  Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];
    Reg#(Int#(32)) count <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_repeat if (count < num_repeats);
        print_debug(cc, "mkRepeatStatic", id);

        let cur = input_fifo.first;

        if (cur matches tagged Tag_Data .current) begin
            Data to_send = tpl_1(current);
            if (count == num_repeats - 1) begin
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                end
                cur = tagged Tag_Data tuple2(to_send, tpl_2(current) + 1);
            end else begin 
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                end
                cur = tagged Tag_Data tuple2(to_send, 0);
            end
        end

        enq(output_fifo, cur, "mkRepeatStatic", id, cc, 0);

        if (cur matches tagged Tag_Data .current) begin // This if is necessary so deallocates are not repeated
            count <= count + 1;
        end else if (cur matches tagged Tag_EndToken) begin
            count <= 0;
            input_fifo.deq;
        end
    endrule

    rule dequeue if (count == num_repeats);
        input_fifo.deq;
        count <= 0;
    endrule

endmodule

interface Broadcast_IFC#(numeric type degree);
endinterface

module mkBroadcast#(UInt#(32) id, Integer degree, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(degree, Put#(ChannelMessage)) output_fifos) (Broadcast_IFC#(degree));
    GetS#(ChannelMessage) input_fifo = input_fifos[0];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_broadcast;
        print_debug(cc, "mkBroadcast", id);

        for (UInt#(32) i = 0; i < fromInteger(degree); i = i + 1) begin 
            enq(output_fifos[i], input_fifo.first, "mkBroadcast", id, cc, i);
        end 
        input_fifo.deq;
    endrule
endmodule

module mkFlatten#(UInt#(32) id, UInt#(32) rank, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_flatten;
        print_debug(cc, "mkFlatten", id);

        let cur = input_fifo.first;
        input_fifo.deq;
        
        if (cur matches tagged Tag_Data .current) begin
            let data = tpl_1(current);
            let st = tpl_2(current);
            
            StopToken out_st;
            if (st == rank) begin
                out_st = st - 1;
            end else if (st > rank) begin
                out_st = st - 1;
            end else begin
                out_st = st;
            end

            enq(output_fifo, tagged Tag_Data tuple2(data, out_st), "mkFlatten", id, cc, 0);
        end else if (cur matches tagged Tag_EndToken) begin
            enq(output_fifo, cur, "mkFlatten", id, cc, 0);
        end
    endrule

endmodule

module mkUnaryMap#(UInt#(32) id, Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_map;
        print_debug(cc, "mkUnaryMap", id);

        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur matches tagged Tag_Data .current) begin 
            let out = func(tpl_1(current).Tag_Tile);
            enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current)), "mkUnaryMap", id, cc, 0);
        end
    endrule

endmodule

module mkBinaryMap#(UInt#(32) id, Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(2, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);
    let input_fifo1 = input_fifos[0];
    let input_fifo2 = input_fifos[1];
    Reg#(Int#(32)) count <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    (* preempts = "(do_map, pass_end), error" *)
    rule do_map if (input_fifo1.first matches tagged Tag_Data .current_1 &&& input_fifo2.first matches tagged Tag_Data .current_2);
        print_debug(cc, "mkBinaryMap", id);

        input_fifo1.deq;
        input_fifo2.deq;

        let out = func(tpl_1(current_1).Tag_Tile, tpl_1(current_2).Tag_Tile);
        $display("ST1: %d, ST2: %d, count: %d, id: %d", tpl_2(current_1), tpl_2(current_2), count, id);
        if (tpl_2(current_2) != tpl_2(current_1)) begin
            $error("id: %d, Stop tokens are not the same at cycle %d, left: %d, right: %d", id, count, tpl_2(current_1), tpl_2(current_2));
            $finish;
            // $finish;
        end
        // dynamicAssert(tpl_2(current_2) == tpl_2(current_1), "Stop tokens must be the same");
        enq(output_fifo[0], tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current_1)), "mkBinaryMap", id, cc, 0);
        count <= count + 1;
    endrule

    rule pass_end if (input_fifo1.first matches tagged Tag_EndToken &&& input_fifo2.first matches tagged Tag_EndToken);
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap End", id, cc, 0);
    endrule 

    rule error;
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap Error", id, cc, 0);
        $display("Error in Map: Invalid combination of inputs. Left: %s, Right: %s", fshow(input_fifo1.first), fshow(input_fifo2.first));
        $finish(-1);
    endrule

endmodule

module mkPromote#(UInt#(32) id, UInt#(32) rank, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_promote;
        print_debug(cc, "mkPromote", id);

        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur matches tagged Tag_Data .current) begin
            let data = tpl_1(current);
            let st = tpl_2(current);
            let st_out = (st >= rank) ? st + 1 : st;
            enq(output_fifo, tagged Tag_Data tuple2(data, st_out), "mkPromote", id, cc, 0);
        end else begin
            enq(output_fifo, cur, "mkPromote", id, cc, 0);
        end
    endrule

endmodule

interface Partition_IFC#(numeric type num_outputs);
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
module mkPartition#(UInt#(32) id, Int#(32) rank, Integer num_outputs, Vector#(2, GetS#(ChannelMessage)) input_and_sel_fifo, Vector#(num_outputs, Put#(ChannelMessage)) output_fifo) (Partition_IFC#(num_outputs));
    let input_fifo = input_and_sel_fifo[0];
    let sel_fifo = input_and_sel_fifo[1];

    Reg#(Int#(32)) count <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule propagate_end if (input_fifo.first matches tagged Tag_EndToken);
        print_debug(cc, "mkPartition", id);

        input_fifo.deq;
        if (sel_fifo.first matches tagged Tag_EndToken) begin
            sel_fifo.deq;
        end else begin
            $error("Error: Expected end token in select FIFO, got", fshow(sel_fifo.first));
            // $finish(-1);
        end
        for (UInt#(32) i = 0; i < fromInteger(num_outputs); i = i + 1) begin
            enq(output_fifo[i], tagged Tag_EndToken, "mkPartition", id, cc, i);
        end
    endrule

    rule do_partition if (input_fifo.first matches tagged Tag_Data .current &&& sel_fifo.first matches tagged Tag_Data .selected);
        print_debug(cc, "mkPartition", id);

        for (UInt#(32) i = 0; i < fromInteger(num_outputs); i = i + 1) begin    
            if (tpl_1(selected).Tag_Selector[i] == 1) begin
                let st_floored = tpl_2(selected) <= 2 ? 0 : tpl_2(selected) - 2;
                enq(output_fifo[i], tagged Tag_Data tuple2(tpl_1(current), tpl_2(current) - st_floored), "mkPartition", id, cc, i);
            end
        end
        input_fifo.deq;
        sel_fifo.deq;
    endrule

endmodule

typedef enum {
    AccumBigTile_Fill,
    AccumBigTile_Accum,
    AccumBigTile_Drain
} AccumBigTileState deriving (Bits, Eq, FShow);

module mkAccumBigTile#(UInt#(32) id, function Tile func (Tile tile, Tile tile2), UInt#(32) rank, Vector#(2, GetS#(ChannelMessage)) input_fifos, Vector#(2, Put#(ChannelMessage)) output_fifos) (Empty);
    let input_fifo = input_fifos[0];
    let partial_input_fifo = input_fifos[1];
    let partial_output_fifo = output_fifos[0];
    let output_fifo = output_fifos[1];

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule forward_end if (input_fifo.first matches tagged Tag_EndToken);
        print_debug(cc, "mkAccumBigTile", id);

        input_fifo.deq;
        enq(partial_output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 0);
    endrule

    rule forward_end_2 if (partial_input_fifo.first matches tagged Tag_EndToken);
        print_debug(cc, "mkAccumBigTile", id);

        partial_input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 1);
    endrule

    rule fill if (state == AccumBigTile_Fill);
        print_debug(cc, "mkAccumBigTile", id);

        let cur = input_fifo.first;
        input_fifo.deq;
        
        let st = tpl_2(cur.Tag_Data);
        enq(partial_output_fifo, cur, "mkAccumBigTile", id, cc, 0);

        if (st >= rank) begin
            state <= AccumBigTile_Drain;
        end else if (st == 2) begin 
            state <= AccumBigTile_Accum;
        end
    endrule

    rule accumulate if (state == AccumBigTile_Accum);
        print_debug(cc, "mkAccumBigTile", id);

        let add = input_fifo.first;
        let acc = partial_input_fifo.first;
        input_fifo.deq;
        partial_input_fifo.deq;

        let st = tpl_2(add.Tag_Data);
        let out = func(tpl_1(add.Tag_Data).Tag_Tile, tpl_1(acc.Tag_Data).Tag_Tile);

        if (st >= rank) begin 
            state <= AccumBigTile_Drain;
        end 

        enq(partial_output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, st), "mkAccumBigTile", id, cc, 0);
    endrule

    rule drain if (state == AccumBigTile_Drain);
        print_debug(cc, "mkAccumBigTile", id);

        let cur_in = partial_input_fifo.first;
        partial_input_fifo.deq;

        let data = cur_in.Tag_Data;
        let st = tpl_2(data);

        UInt#(32) out_st;
        if (st >= rank) begin
            out_st = st - rank + 2;
        end else begin 
            out_st = st;
        end

        if (st >= rank) begin
            state <= AccumBigTile_Fill;
        end

        enq(output_fifo, tagged Tag_Data tuple2(tpl_1(data), out_st), "mkAccumBigTile", id, cc, 1);
    endrule
    
endmodule

module mkAccumRetile#(UInt#(32) id, UInt#(32) rank, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Tile) acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule concat if (input_fifo.first matches tagged Tag_Data .current);
        print_debug(cc, "mkAccumRetile", id);

        input_fifo.deq;
        let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
        let novel = tpl_1(current).Tag_Tile << (fromInteger(shift) * col_ptr);
        let newtile = acc | novel;

        if (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)) || tpl_2(current) >= rank) begin
            // The tile is full, we def' have to emit it.
            if (tpl_2(current) < rank) begin
                $display("Received new tile to accumulate, but tile already is bigger than hardware tile size!");
                $finish(-1);
            end
            col_ptr <= 0;
            acc <= 0;
            let out_rank = tpl_2(current) - rank;
            enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile newtile, out_rank), "mkAccumRetile", id, cc, 0);
        end else begin
            col_ptr <= col_ptr + 1;
            acc <= newtile;
        end 
    endrule

    rule forward_end if (input_fifo.first matches tagged Tag_EndToken);
        print_debug(cc, "mkAccumRetile", id);

        input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkAccumRetile", id, cc, 0);
    endrule

endmodule

module mkTileReader#(UInt#(32) id, Integer num_entries, String filename, Bit#(8) port_id, RamulatorArbiterIO arbiter) (Empty);
    FileReader_IFC#(TaggedTile) reader <- mkFileReader(num_entries, filename, port_id, arbiter);

endmodule

module mkPrinter#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(0, Put#(ChannelMessage)) output_fifo) (Empty);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule print;
        print_debug(cc, "mkPrinter", id);

        let cur = input_fifo[0].first;
        input_fifo[0].deq;
        
        $display("[cycle %d] %s (ID %d): ", cc, name, id, fshow(cur));

        if (tpl_2(cur.Tag_Data) == 5) begin // Hardcoded for Gina's application.
            $display("Finished at cycle %d", cc);
            $finish;
        end
    endrule

    rule cc_rule;
        cc <= cc + 1;
    endrule

endmodule

// TODO: Implement Scan
module mkScan(Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule 

module mkSelectGen#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule 

// Reshape of Rank 3 with tile-size padding
module mkTiledReshape#(UInt#(32) id, Int#(32) chunk_size, Int#(32) num_cols, Int#(32) num_rows, Maybe#(Scalar) pad_value, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Int#(32)) count_this_rank <- mkReg(0);
    Reg#(Int#(32)) row_this_rank <- mkReg(0);
    Reg#(Int#(32)) col_this_rank <- mkReg(0);
    Reg#(Bool) started_padding <- mkReg(False);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule reshape if (input_fifo.first matches tagged Tag_Data .current);
        $display("Reshape: input: %s", fshow(current));
        $display("Col this rank: %d, Row this rank: %d, count: %d", col_this_rank, row_this_rank, count_this_rank);

        let col = col_this_rank;
        let row = row_this_rank;
        let count = count_this_rank;
        
        print_debug(cc, "mkReshape", id);

        let st = tpl_2(current);

        if (st == 0) begin 
            col_this_rank <= col_this_rank + 1;
            if (col + 1 >= num_cols) begin 
                $display("Col overflow");
                $finish(-1);
            end 
        end else if (st == 1) begin
            col_this_rank <= col_this_rank + 1;
            row_this_rank <= row_this_rank + 1;
            if (col != num_cols) begin 
                $display("Reshape: Error: Tokens until rank 1 did not shape a tile.");
                $finish(-1);
            end
            if ((row + 1) >= num_rows) begin 
                $display("Reshape: Row overflow");
                $finish(-1);
            end 
        end 
        
        if (st < 2) begin 
            input_fifo.deq();
            enq(output_fifo, input_fifo.first, "mkReshape", id, cc, 0);
        end else if (st == 2) begin 
            input_fifo.deq();
            if (col + 1 != num_cols || row + 1 != num_rows) begin 
                $display("invalid st2");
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
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(current), st_), "mkReshape", id, cc, 0);
        end else begin
            let el = input_fifo.first.Tag_Data;
            if (started_padding) begin 
                if (pad_value matches tagged Valid .v) begin 
                    let bv_packed = pack(replicate(pad_value.Valid));
                    el = tuple2(tagged Tag_Tile bv_packed, 0);
                end else begin 
                    $display("Would have to pad, but don't have pad value");
                    $finish(-1);
                end 
            end
            if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                col_this_rank <= 0;
                row_this_rank <= 0;
                if (count + 1 == chunk_size) begin 
                    enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), tpl_2(current) + 1), "mkReshape: Completed Padding", id, cc, 0);
                    count_this_rank <= 0;
                    started_padding <= False;
                    input_fifo.deq;
                end else begin 
                    enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 2), "mkReshape: Padding", id, cc, 0);
                    count_this_rank <= count + 1;
                    started_padding <= True;
                end 
            end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 1), "mkReshape: Pad r1", id, cc, 0);
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                started_padding <= True;
            end else if (col_this_rank + 1 < num_cols) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 0), "mkReshape: Pad r0", id, cc, 0);
                col_this_rank <= col_this_rank + 1;
                started_padding <= True;
            end else begin 
                $display("Reshape: Invalid case");
                $finish(-1);
            end 
        end 
    endrule

    rule pad_from_end if (input_fifo.first matches tagged Tag_EndToken &&& count_this_rank >= 0);
        let count = count_this_rank;
        let bv_packed = pack(replicate(pad_value.Valid));
        let el = tuple2(tagged Tag_Tile bv_packed, 0);

        if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
            col_this_rank <= 0;
            row_this_rank <= 0;
            if (count + 1 == chunk_size) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 3), "mkReshape: Completed Padding", id, cc, 0);
                count_this_rank <= 0;
                input_fifo.deq;
            end else begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 2), "mkReshape: Padding", id, cc, 0);
                count_this_rank <= count + 1;
            end 
        end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 1), "mkReshape: Pad r1", id, cc, 0);
            col_this_rank <= col_this_rank + 1;
            row_this_rank <= row_this_rank + 1;
        end else if (col_this_rank + 1 < num_cols) begin 
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 0), "mkReshape: Pad r0", id, cc, 0);
            col_this_rank <= col_this_rank + 1;
        end else begin 
            $display("Reshape: Invalid case");
            $finish(-1);
        end 
    endrule

    rule pass_end if (input_fifo.first matches tagged Tag_EndToken &&& count_this_rank == 0);
        print_debug(cc, "mkReshape", id);

        input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkReshape", id, cc, 0);
    endrule

endmodule

module mkDynOffChipLoad#(UInt#(32) id, parameter String addr, Bool pred, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule

module mkTiledRetileStreamify#(UInt#(32) id, Bool filter_mask, Bool split_row, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule retile if (input_fifo.first matches tagged Tag_Data .current);

        // col_idx is incremented if st_in == 1
        // col_idx is zeroed if st_in == 2 or if it overflows (should be the same)
        // if st >= 1 increment st by 1

        print_debug(cc, "mkTiledRetileStreamify", id);

        let st_in = tpl_2(current);
        let st = st_in;

        if (st_in >= 2) begin 
            col_idx <= 0;
            st = st; // this does not have to be promoted, since marker already says "this is end of tile"
        end else if (st_in == 1) begin 
            let next_col_idx = (col_idx + 1) % fromInteger(valueOf(TILE_SIZE));
            col_idx <= next_col_idx;
            st = st + 1; // promote a row to a tile
        end

        input_fifo.deq;

        let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
        UInt#(32) bits_hi = (extend(col_idx) + 1) * scalar_sz - 1;
        UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
        Tile in_tile = tpl_1(current).Tag_Tile;
        Tile row = in_tile[bits_hi : bits_lo];
        enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile row, st), "mkTiledRetileStreamify", id, cc, 0);
    endrule

    rule pass_end if (input_fifo.first matches tagged Tag_EndToken);
        print_debug(cc, "mkTiledRetileStreamify", id);

        input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkTiledRetileStreamify", id, cc, 0);
        col_idx <= 0;
    endrule

endmodule


interface Reassemble_IFC# (numeric type num_inputs);
endinterface

// TODO: This is not II=1 yet.
module mkReassemble#(UInt#(32) id, Integer num_inputs, Vector#(TAdd#(num_inputs, 1), GetS#(ChannelMessage)) input_and_sel_fifos, Vector#(1, Put#(ChannelMessage)) output_fifo) (Reassemble_IFC#(num_inputs));
    Vector#(num_inputs, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
    GetS#(ChannelMessage) sel_fifo = input_and_sel_fifos[num_inputs];

    Reg#(Selector) this_selector <- mkReg(0);

    Wire#(UInt#(TLog#(num_inputs))) first_to_dequeue <- mkWire;
    Wire#(Selector) current_selector <- mkWire;

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    function has_data_and_is_selected(x) = (tpl_1(x).notEmpty && tpl_2(x) == 1);
    function id_fn(x) = x;

    for (Integer i = 0; i < num_inputs; i = i + 1)
        rule fifo_fwd;
            print_debug(cc, "mkReassemble fifo_fwd", id);

            input_fifos[i].enq(input_and_sel_fifos[i].first);
            input_and_sel_fifos[i].deq;
        endrule

    rule get_selector if (sel_fifo.first matches tagged Tag_Data .selected &&& this_selector == 0);
        print_debug(cc, "mkReassemble get_selector", id);


        this_selector <= tpl_1(selected).Tag_Selector;
        sel_fifo.deq;
    endrule

    rule find_reassemble if (this_selector != 0);
        let t = resize(pack(this_selector));
        Vector#(num_inputs, Bit#(1)) select_as_vec = unpack(t);
        let is_selected = map(has_data_and_is_selected, zip(input_fifos, select_as_vec));
        let dequeue_idx = findIndex(id_fn, is_selected);
        if (dequeue_idx matches tagged Valid .index) begin
            first_to_dequeue <= index;
        end
    endrule

    rule do_reassemble;
        print_debug(cc, "mkReassemble do_reassemble", id);
        let this_selector_updated = this_selector;
        this_selector_updated[first_to_dequeue] = 0; // Clear the selector for the dequeued input
        this_selector <= this_selector_updated;

        enq(output_fifo[0], input_fifos[first_to_dequeue].first, "mkReassemble", id, cc, 0);
        input_fifos[first_to_dequeue].deq;
    endrule

    rule do_end if (sel_fifo.first matches tagged Tag_EndToken &&& this_selector == 0);
        print_debug(cc, "mkReassemble do_end", id);
        sel_fifo.deq;
        for (Int#(32) i = 0; i < fromInteger(num_inputs); i = i + 1) begin
            input_fifos[i].deq;
        end
        enq(output_fifo[0], tagged Tag_EndToken, "mkReassemble", id, cc, 0);
    endrule

endmodule

module mkBroadcastTest (Empty);
    Vector#(1, FIFO#(ChannelMessage)) input_fifos <- replicateM(mkFIFO);
    Vector#(4, FIFO#(ChannelMessage)) output_fifos <- replicateM(mkFIFO);
    Broadcast_IFC#(4) bc <- mkBroadcast(0, 4, map(fifoToGetS, input_fifos), map(toPut, output_fifos));

    Reg#(Int#(32)) i <- mkReg(0);

    let fsm <- mkAutoFSM(
        par
        action
            input_fifos[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile unpack(0), 0));
            $display("Put tile with ref 0");
        endaction 
        for (i <= 0; i < 4; i <= i + 1) 
            action
                let t = output_fifos[i].first;
                output_fifos[i].deq;
                if (t matches tagged Tag_Data .td &&& tpl_2(td) == 0) begin
                    $display("Received tile with ref 0 from port %d", i);
                end else begin
                    $display("Error: Expected tile with ref 0, got ", fshow(t));
                    $finish(-1);
                end 
            endaction
        endpar
    );
endmodule

module mkAccumRetileTest (Empty);
    FIFO#(ChannelMessage) in <- mkFIFO;
    FIFO#(ChannelMessage) out <- mkFIFO;
    Empty op <- mkAccumRetile(0, 1, cons(fifoToGetS(in), nil), cons(toPut(out), nil));

    let tile_a = tagged Tag_Tile unpack(5);
    let tile_b = tagged Tag_Tile unpack(1);
    let tile_ref = tagged Tag_Tile (tile_a.Tag_Tile | (tile_b.Tag_Tile << (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE))));

    let msg_a = tagged Tag_Data tuple2(tile_a, 0);
    let msg_b = tagged Tag_Data tuple2(tile_b, 1);
    let msg_ref = tagged Tag_Data tuple2(tile_ref, 0);

    mkAutoFSM(
        par
            seq
                action
                    in.enq(msg_a);
                endaction
                action
                    in.enq(msg_b);
                endaction
                action
                    in.enq(msg_a);
                endaction
                action
                    in.enq(msg_b);
                endaction
            endseq
            action
                let t = out.first;
                out.deq;
                if (t != msg_ref) begin
                    $display("Return did not match reference! Got ", fshow(t), ", expected ", fshow(msg_ref));
                    $finish(-1);
                end
            endaction
            action
                let t = out.first;
                out.deq;
                if (t != msg_ref) begin
                    $display("Return did not match reference! Got ", fshow(t), ", expected ", fshow(msg_ref));
                    $finish(-1);
                end
                $display("SUCCESS!");
            endaction
        endpar
    );
endmodule

module mkReassembleTest (Empty);
    Vector#(5, FIFO#(ChannelMessage)) fifos <- replicateM(mkFIFO);
    FIFO#(ChannelMessage) sel_fifo = fifos[4];
    FIFO#(ChannelMessage) out_fifo <- mkFIFO;
    Reassemble_IFC#(4) reassemble <- mkReassemble(0, 4, map(fifoToGetS, fifos), cons(toPut(out_fifo), nil));

    mkAutoFSM (
        par
            seq
                action
                    fifos[1].enq(tagged Tag_Data tuple2(Tag_Tile(unpack(1)), 0));
                    sel_fifo.enq(tagged Tag_Data tuple2(Tag_Selector(unpack(2)), 0));
                    $display("put first round");
                endaction

                action
                    fifos[0].enq(tagged Tag_Data tuple2(Tag_Tile(unpack(1)), 0));
                    fifos[1].enq(tagged Tag_Data tuple2(Tag_Tile(unpack(2)), 0));
                    sel_fifo.enq(tagged Tag_Data tuple2(Tag_Selector(unpack(3)), 0));
                    $display("put second round");
                endaction
            endseq
            seq 
                action
                    let t = fifos[0].first;
                    fifos[0].deq;
                    $display("t (0):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction
                action
                    let t = fifos[0].first;
                    fifos[0].deq;
                    $display("t (0):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction 
                action
                    let t = fifos[0].first;
                    fifos[0].deq;
                    $display("t (1):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction
            endseq 
        endpar 
    );
endmodule

module mkPartitionTest (Empty);
    FIFO#(ChannelMessage) in <- mkFIFO;
    FIFO#(ChannelMessage) sel <- mkFIFO;
    Vector#(4, FIFO#(ChannelMessage)) outputs <- replicateM(mkFIFO);
    Partition_IFC#(4) partition <- mkPartition(0, 2, 4, cons(fifoToGetS(in), cons(fifoToGetS(sel), nil)), map(toPut, outputs));

    mkAutoFSM (
        par
            seq
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(1)), 0));
                    sel.enq(tagged Tag_Data tuple2(Tag_Selector(unpack(2)), 0));
                    $display("put first round");
                endaction

                action
                    in.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(1)), 0));
                    sel.enq(tagged Tag_Data tuple2(Tag_Selector(unpack(3)), 0));
                    $display("put second round");
                endaction
            endseq
            seq
                action
                    let t = outputs[1].first;
                    outputs[1].deq;
                    $display("t (1):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction
                action
                    let t = outputs[0].first;
                    outputs[0].deq;
                    $display("t (0):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction
                action
                    let t = outputs[1].first;
                    outputs[1].deq;
                    $display("t (1):", fshow(tpl_1(t.Tag_Data).Tag_Tile[2:0]));
                endaction
            endseq 
        endpar
    );
endmodule

module mkTiledRetileStreamifyTest (Empty);
    FIFO#(ChannelMessage) in_fifo <- mkFIFO;
    FIFO#(ChannelMessage) out_fifo <- mkFIFO;

    Empty retile <- mkTiledRetileStreamify(0, True, True, cons(fifoToGetS(in_fifo), nil), cons(toPut(out_fifo), nil));

    Reg#(Int#(32)) i <- mkReg(0);
    let data = tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 1);

    mkAutoFSM (
        par
            seq
                repeat (1)
                    seq 
                        repeat (511)
                            action 
                                in_fifo.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 0));
                            endaction 
                        action 
                            in_fifo.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 1));
                        endaction 
                    endseq 
                repeat (1)
                    seq 
                        repeat (511)
                            action 
                                in_fifo.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 0));
                            endaction 
                        action 
                            in_fifo.enq(tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 2));
                        endaction 
                    endseq 
                action
                    in_fifo.enq(tagged Tag_EndToken);
                endaction
            endseq
            seq
                while (True)
                    action
                        out_fifo.deq;
                        let t = out_fifo.first;
                        $display("got tile: ", fshow(t));
                    endaction
            endseq
        endpar
    );
endmodule

interface Drain_IFC#(numeric type num_elements);
endinterface

module mkDrain#(
    Integer num_elements,
    Vector#(num_elements, FIFO#(ChannelMessage)) input_fifos
) (Drain_IFC#(num_elements) ifc);
    // Implement the drain method
    for (Integer i = 0; i < num_elements; i = i + 1) begin
        rule drain;
            input_fifos[i].deq;
        endrule 
    end
endmodule
endpackage
