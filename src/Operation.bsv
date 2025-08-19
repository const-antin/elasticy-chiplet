package Operation;

import FIFOF::*;
import FIFO::*;
import Vector::*;
import Assert::*;
import Types::*;
import FileReader::*;
import RamulatorArbiter::*;
import StmtFSM::*;

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

interface Operation_IFC;
    method Bool put_available(Int#(32) input_port);
    method Bool get_available(Int#(32) output_port);
    method Action put(Int#(32) input_port, ChannelMessage msg);
    method ActionValue#(ChannelMessage) get(Int#(32) output_port);
endinterface

module mkAccum#(function Tile func (Tile tile, Tile tile2), Int#(32) rank, Vector#(1, FIFO#(ChannelMessage)) input_fifos,  Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);

    rule do_accum if (input_fifo.first matches tagged Tag_Data .current);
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
            output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile out, out_rank));
        end else begin
            acc <= tagged Valid out;
        end

    endrule

endmodule

module mkRepeatStatic#(Int#(32) num_repeats,  Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Int#(32)) count <- mkReg(0);

    rule do_repeat if (count < num_repeats);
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

        output_fifo.enq(cur);

        if (cur matches tagged Tag_Data .current) begin // This if is necessary so deallocates are not repeated
            count <= count + 1;
        end
    endrule

    rule dequeue if (count == num_repeats);
        input_fifo.deq;
        count <= 0;
    endrule

endmodule

interface Broadcast_IFC#(numeric type degree);
endinterface

module mkBroadcast#(Integer degree, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(degree, FIFO#(ChannelMessage)) output_fifos) (Broadcast_IFC#(degree));

endmodule

module mkFlatten#(Int#(32) rank, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    rule do_flatten;
        let cur = input_fifo.first;
        input_fifo.deq;
        
        if (cur matches tagged Tag_Data .current) begin
            let data = tpl_1(current);
            let st = tpl_2(current);
            
            StopToken out_st;
            if (st == rank) begin
                out_st = 0;
            end else if (st > rank) begin
                out_st = st - 1;
            end else begin
                out_st = st;
            end
            
            output_fifo.enq(tagged Tag_Data tuple2(data, out_st));
        end else if (cur matches tagged Tag_EndToken) begin
            output_fifo.enq(cur);
        end
    endrule

endmodule

module mkUnaryMap#(Integer id, function Tile func (Tile tile), Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    rule do_map;
        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur matches tagged Tag_Data .current) begin 
            let out = func(tpl_1(current).Tag_Tile);
            output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current)));
        end
    endrule

endmodule

module mkBinaryMap#(Int#(32) id, function Tile func (Tile tile, Tile tile2), Vector#(2, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifo) (Empty);
    let input_fifo1 = input_fifos[0];
    let input_fifo2 = input_fifos[1];
    Reg#(Int#(32)) count <- mkReg(0);

    rule do_map;
        let cur_1 = input_fifo1.first;
        let cur_2 = input_fifo2.first;

        input_fifo1.deq;
        input_fifo2.deq;

        if (cur_1 matches tagged Tag_Data .current_1 &&& cur_2 matches tagged Tag_Data .current_2) begin
            let out = func(tpl_1(current_1).Tag_Tile, tpl_1(current_2).Tag_Tile);
            $display("ST1: %d, ST2: %d, count: %d, id: %d", tpl_2(current_1), tpl_2(current_2), count, id);
            if (tpl_2(current_2) != tpl_2(current_1)) begin
                $error("id: %d, Stop tokens are not the same at cycle %d, left: %d, right: %d", id, count, tpl_2(current_1), tpl_2(current_2));
                $finish;
                // $finish;
            end
            // dynamicAssert(tpl_2(current_2) == tpl_2(current_1), "Stop tokens must be the same");
            output_fifo[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current_1)));
            count <= count + 1;
        end
    endrule

endmodule

module mkPromote#(Int#(32) rank, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    rule do_promote;
        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur matches tagged Tag_Data .current) begin
            let data = tpl_1(current);
            let st = tpl_2(current);
            let st_out = (st >= rank) ? st + 1 : st;
            output_fifo.enq(tagged Tag_Data tuple2(data, st_out));
        end else begin 
            output_fifo.enq(cur);
        end
    endrule

endmodule

interface Partition_IFC#(numeric type num_outputs);
endinterface

module mkPartition#(Int#(32) rank, Integer num_outputs, Vector#(2, FIFO#(ChannelMessage)) input_and_sel_fifo, Vector#(num_outputs, FIFO#(ChannelMessage)) output_fifo) (Partition_IFC#(num_outputs));
    let input_fifo = input_and_sel_fifo[0];
    let sel_fifo = input_and_sel_fifo[1];

    Reg#(Int#(32)) count <- mkReg(0);

    rule propagate_end if (input_fifo.first matches tagged Tag_EndToken);
        input_fifo.deq;
        if (sel_fifo.first matches tagged Tag_EndToken) begin
            sel_fifo.deq;
        end else begin
            $error("Error: Expected end token in select FIFO, got", fshow(sel_fifo.first));
            // $finish(-1);
        end
        for (Int#(32) i = 0; i < fromInteger(num_outputs); i = i + 1) begin
            output_fifo[i].enq(tagged Tag_EndToken);
        end
    endrule

    rule do_partition if (input_fifo.first matches tagged Tag_Data .current &&& sel_fifo.first matches tagged Tag_Data .selected);
        for (Int#(32) i = 0; i < fromInteger(num_outputs); i = i + 1) begin    
            if (tpl_1(selected).Tag_Selector[i] == 1) begin
                output_fifo[i].enq(tagged Tag_Data tuple2(tpl_1(current), tpl_2(current)));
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

module mkAccumBigTile#(function Tile func (Tile tile, Tile tile2), Int#(32) rank, Vector#(2, FIFO#(ChannelMessage)) input_fifos, Vector#(2, FIFO#(ChannelMessage)) output_fifos) (Empty);
    let input_fifo = input_fifos[0];
    let partial_input_fifo = input_fifos[1];
    let partial_output_fifo = output_fifos[0];
    let output_fifo = output_fifos[1];

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);

    rule forward_end if (input_fifo.first matches tagged Tag_EndToken);
        input_fifo.deq;
        partial_output_fifo.enq(tagged Tag_EndToken);
    endrule

    rule forward_end_2 if (partial_input_fifo.first matches tagged Tag_EndToken);
        partial_input_fifo.deq;
        output_fifo.enq(tagged Tag_EndToken);
    endrule

    rule fill if (state == AccumBigTile_Fill);
        let cur = input_fifo.first;
        input_fifo.deq;
        
        let st = tpl_2(cur.Tag_Data);
        partial_output_fifo.enq(cur);

        if (st >= rank) begin
            state <= AccumBigTile_Drain;
        end else if (st == 2) begin 
            state <= AccumBigTile_Accum;
        end
    endrule

    rule accumulate if (state == AccumBigTile_Accum);
        let add = input_fifo.first;
        let acc = partial_input_fifo.first;
        input_fifo.deq;
        partial_input_fifo.deq;

        let st = tpl_2(add.Tag_Data);
        let out = func(tpl_1(add.Tag_Data).Tag_Tile, tpl_1(acc.Tag_Data).Tag_Tile);

        if (st >= rank) begin 
            state <= AccumBigTile_Drain;
        end 

        partial_output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile out, st));
    endrule

    rule drain if (state == AccumBigTile_Drain);
        let cur_in = partial_input_fifo.first;
        partial_input_fifo.deq;

        let data = cur_in.Tag_Data;
        let st = tpl_2(data);

        Int#(32) out_st;
        if (st >= rank) begin
            out_st = st - rank + 2;
        end else begin 
            out_st = st;
        end

        if (st >= rank) begin
            state <= AccumBigTile_Fill;
        end

        output_fifo.enq(tagged Tag_Data tuple2(tpl_1(data), out_st));
    endrule
    
endmodule

module mkAccumRetile#(Int#(32) rank, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Tile) acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);

    rule concat if (input_fifo.first matches tagged Tag_Data .current);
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
            output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile newtile, out_rank));
        end else begin
            col_ptr <= col_ptr + 1;
            acc <= newtile;
        end 
    endrule

    rule forward_end if (input_fifo.first matches tagged Tag_EndToken);
        input_fifo.deq;
        output_fifo.enq(tagged Tag_EndToken);
    endrule

endmodule

module mkTileReader#(Integer num_entries, String filename, Bit#(8) port_id, RamulatorArbiterIO arbiter) (Empty);
    FileReader_IFC#(TaggedTile) reader <- mkFileReader(num_entries, filename, port_id, arbiter);

endmodule

module mkPrinter#(parameter String name, Vector#(1, FIFO#(ChannelMessage)) input_fifo, Vector#(0, FIFO#(ChannelMessage)) output_fifo) (Empty);
    Reg#(Int#(64)) cc <- mkReg(0);

    rule print;
        let cur = input_fifo[0].first;
        input_fifo[0].deq;
        
        $display("[cycle %d] %s: ", cc, name, fshow(cur));

        if (tpl_2(cur.Tag_Data) == 5) begin // Hardcoded for Gina's application.
            $display("Finished at cycle %d", cc);
            $finish;
        end
    endrule

    rule cc_rule;
        cc <= cc + 1;
    endrule

endmodule

module mkSelectGen#(parameter String name, Vector#(1, FIFO#(ChannelMessage)) input_fifo, Vector#(1, FIFO#(ChannelMessage)) output_fifo) (Empty);

endmodule 


module mkReshape#(StopToken rank, Int#(32) chunk_size, Maybe#(Scalar) pad_value, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Int#(32)) count_this_rank <- mkReg(0);

    rule reshape if (input_fifo.first matches tagged Tag_Data .current);
        let st = tpl_2(current);
        
        if (st < rank) begin
            input_fifo.deq();
            output_fifo.enq(input_fifo.first);
        end else if (st == rank) begin
            input_fifo.deq();
            let new_count = count_this_rank + 1;
            if (new_count == chunk_size) begin
                st = st + 1;
                count_this_rank <= 0;
                output_fifo.enq(tagged Tag_Data tuple2(tpl_1(current), st));
            end else begin
                count_this_rank <= new_count;
                output_fifo.enq(input_fifo.first);
            end 
        end else if (st > rank) begin
            let new_count = count_this_rank + 1;
            if (new_count == chunk_size) begin
                input_fifo.deq();
                output_fifo.enq(tagged Tag_Data tuple2(tpl_1(current), st + 1));
                count_this_rank <= 0;
            end else begin
                if (pad_value matches tagged Valid .pad) begin
                    $display("Padding because index is ", new_count, " < ", chunk_size);
                    output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile scalar_to_tile(pad), 0));
                    count_this_rank <= new_count;
                end else begin
                    $display("Error: Reshape would have to pad values, but no pad value is specified.");
                    $finish(-1);
                end 
            end 
        end 
    endrule

    rule pass_end if (input_fifo.first matches tagged Tag_EndToken);
        input_fifo.deq;
        output_fifo.enq(tagged Tag_EndToken);
    endrule

endmodule

module mkDynOffChipLoad#(parameter String addr, Bool pred, Vector#(1, FIFO#(ChannelMessage)) input_fifo, Vector#(1, FIFO#(ChannelMessage)) output_fifo) (Empty);

endmodule

module mkTiledRetileStreamify#(UInt#(32) repeats, Bool filter_mask, Bool split_row, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx <- mkReg(0);
    Reg#(UInt#(32)) repeat_idx <- mkReg(0);

    rule retile if (input_fifo.first matches tagged Tag_Data .current);
        input_fifo.deq;

        StopToken st = 0;
        if (repeat_idx + 1 == repeats) begin
            if (col_idx + 1 == fromInteger(valueOf(TILE_SIZE))) begin
                st = tpl_2(current) + 1; // End of big retilestreamify block
            end else begin
                st = 1; // End of row of big retilestreamify block
            end 
        end

        let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
        UInt#(32) bits_hi = (extend(col_idx) + 1) * scalar_sz - 1;
        UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
        Tile in_tile = tpl_1(current).Tag_Tile;
        Tile row = in_tile[bits_hi : bits_lo];
        output_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile row, st));

        let next_repeat_idx = (repeat_idx + 1) % repeats;
        let next_col_idx = (next_repeat_idx == 0) ? ((col_idx + 1) % fromInteger(valueOf(TILE_SIZE))) : col_idx;
        repeat_idx <= next_repeat_idx;
        col_idx <= next_col_idx;
    endrule

    rule pass_end if (input_fifo.first matches tagged Tag_EndToken);
        input_fifo.deq;
        output_fifo.enq(tagged Tag_EndToken);
        col_idx <= 0;
        repeat_idx <= 0;
    endrule

endmodule


interface Reassemble_IFC# (numeric type num_inputs);
endinterface

// TODO: This is not II=1 yet.
module mkReassemble#(Integer num_inputs, Vector#(TAdd#(num_inputs, 1), FIFO#(ChannelMessage)) input_and_sel_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifo) (Reassemble_IFC#(num_inputs));
    Vector#(num_inputs, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
    FIFO#(ChannelMessage) sel_fifo = input_and_sel_fifos[num_inputs];

    Reg#(Selector) this_selector <- mkReg(0);

    Wire#(UInt#(TLog#(num_inputs))) first_to_dequeue <- mkWire;
    Wire#(Selector) current_selector <- mkWire;

    function has_data_and_is_selected(x) = (tpl_1(x).notEmpty && tpl_2(x) == 1);
    function id(x) = x;

    for (Integer i = 0; i < num_inputs; i = i + 1)
        rule fifo_fwd;
            input_and_sel_fifos[i].enq(input_and_sel_fifos[i].first);
            input_and_sel_fifos[i].deq;
        endrule

    rule get_selector if (sel_fifo.first matches tagged Tag_Data .selected &&& this_selector == 0);
        this_selector <= tpl_1(selected).Tag_Selector;
        sel_fifo.deq;
    endrule

    rule find_reassemble if (this_selector != 0);
        let t = resize(pack(this_selector));
        Vector#(num_inputs, Bit#(1)) select_as_vec = unpack(t);
        let is_selected = map(has_data_and_is_selected, zip(input_fifos, select_as_vec));
        let dequeue_idx = findIndex(id, is_selected);
        if (dequeue_idx matches tagged Valid .index) begin
            first_to_dequeue <= index;
        end
    endrule

    rule do_reassemble;
        let this_selector_updated = this_selector;
        this_selector_updated[first_to_dequeue] = 0; // Clear the selector for the dequeued input
        this_selector <= this_selector_updated;

        output_fifo[0].enq(input_fifos[first_to_dequeue].first);
        input_fifos[first_to_dequeue].deq;
    endrule

    rule do_end if (sel_fifo.first matches tagged Tag_EndToken &&& this_selector == 0);
        sel_fifo.deq;
        for (Int#(32) i = 0; i < fromInteger(num_inputs); i = i + 1) begin
            input_fifos[i].deq;
        end
        output_fifo[0].enq(tagged Tag_EndToken);
    endrule

endmodule

module mkBroadcastTest (Empty);
    Vector#(1, FIFO#(ChannelMessage)) input_fifos <- replicateM(mkFIFO);
    Vector#(4, FIFO#(ChannelMessage)) output_fifos <- replicateM(mkFIFO);
    Broadcast_IFC#(4) bc <- mkBroadcast(4, input_fifos, output_fifos);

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
    Empty op <- mkAccumRetile(1, cons(in, nil), cons(out, nil));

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
    Reassemble_IFC#(4) reassemble <- mkReassemble(4, fifos, cons(out_fifo, nil));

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
    Partition_IFC#(4) partition <- mkPartition(2, 4, cons(in, cons(sel, nil)), outputs);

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

    Empty retile <- mkTiledRetileStreamify(2, True, True, cons(in_fifo, nil), cons(out_fifo, nil));

    Reg#(Int#(32)) i <- mkReg(0);
    let data = tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 8);

    mkAutoFSM (
        par
            seq
                action
                    in_fifo.enq(data);
                endaction
                action
                    in_fifo.enq(tagged Tag_EndToken);
                endaction
            endseq
            seq
                for (i <= 0; i < fromInteger(valueOf(TILE_SIZE)); i <= i + 1) 
                    action
                        out_fifo.deq;
                        let t = out_fifo.first;
                        $display("tile: ", fshow(t));
                    endaction
                action
                    out_fifo.deq;
                    let t = out_fifo.first;
                    if (t != tagged Tag_EndToken) begin
                        $display("Expected end token, got", fshow(t));
                        $finish(-1);
                    end else begin
                        $display("Received end token as expected");
                    end
                endaction
            endseq
        endpar
    );
endmodule

endpackage