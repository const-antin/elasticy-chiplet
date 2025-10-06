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


interface Accum_IFC;
    method Action allocate(UInt#(32) id, UInt#(32) rank, Opcode opc, Int#(32) in, Int#(32) out);
endinterface

module mkAccum#(
    // Interface to ALU
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 

    // General IO
    Vector#(ACCUM_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos,  
    Vector#(ACCUM_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (Accum_IFC);

    Reg#(UInt#(32)) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(Bool) allocated <- mkReg(False);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_accum if (input_fifos[input_idx].first matches tagged Tag_Data .current &&& allocated);

        GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
        Put#(ChannelMessage) output_fifo = output_fifos[output_idx];

        print_debug(cc, "mkAccum", id);

        input_fifo.deq;

        let data = tpl_1(current);
        let st = tpl_2(current);

        Tile out;
        if (acc matches tagged Valid .tile) begin
            let tile2 = data.Tag_Tile;
            inputs_to_alu[0] <= tile;
            inputs_to_alu[1] <= tile2;
            opcode_to_alu <= opc;
            out = from_alu;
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

    method Action allocate(UInt#(32) id_, UInt#(32) rank_, Opcode opc_in, Int#(32) in, Int#(32) out);
        id <= id_;
        rank <= rank_;
        allocated <= True;
        output_idx <= in;
        input_idx <= out;
        opc <= opc;
    endmethod 
endmodule






interface UnaryMap_IFC;
    method Action allocate(UInt#(32) id, Opcode opc, Int#(32) in, Int#(32) out);
endinterface

module mkUnaryMap#(
    // ALU Interface
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 
    // General IO
    Vector#(UNARYMAP_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(UNARYMAP_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (UnaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(UInt#(32)) id <- mkReg(0);

    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_map if (allocated);
        print_debug(cc, "mkUnaryMap", id);

        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur matches tagged Tag_Data .current) begin 
            inputs_to_alu[0] <= tpl_1(current).Tag_Tile;
            opcode_to_alu <= opc;
            let out = from_alu;
            enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current)), "mkUnaryMap", id, cc, 0);
        end
    endrule

    method Action allocate(UInt#(32) id_, Opcode opc_, Int#(32) in, Int#(32) out);
        id <= id_;
        allocated <= True;
        opc <= opc_;
        input_idx <= in;
        output_idx <= out;
    endmethod

endmodule


interface BinaryMap_IFC;
    method Action allocate(UInt#(32) id, Opcode opc, Vector#(2, Int#(32)) in, Int#(32) out);
endinterface

module mkBinaryMap#(
    // Interface to ALU
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 
    // General IO
    Vector#(2, GetS#(ChannelMessage)) input_fifos, 
    Vector#(1, Put#(ChannelMessage)) output_fifo
    ) (BinaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, (Int#(32)))) input_idx <- mkReg(replicate(0));
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(UInt#(32)) id <- mkReg(0);

    let input_fifo1 = input_fifos[0];
    let input_fifo2 = input_fifos[1];
    Reg#(Int#(32)) count <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    (* preempts = "(do_map, pass_end), error" *)
    rule do_map if (input_fifo1.first matches tagged Tag_Data .current_1 &&& input_fifo2.first matches tagged Tag_Data .current_2 &&&allocated);
        print_debug(cc, "mkBinaryMap", id);

        input_fifo1.deq;
        input_fifo2.deq;

        inputs_to_alu[0] <= tpl_1(current_1).Tag_Tile;
        inputs_to_alu[2] <= tpl_1(current_2).Tag_Tile;
        opcode_to_alu <= opc;
        let out = from_alu;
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

    rule pass_end if (input_fifo1.first matches tagged Tag_EndToken &&& input_fifo2.first matches tagged Tag_EndToken &&& allocated);
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap End", id, cc, 0);
    endrule 

    rule error  if (allocated);
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap Error", id, cc, 0);
        $display("Error in Map: Invalid combination of inputs. Left: %s, Right: %s", fshow(input_fifo1.first), fshow(input_fifo2.first));
        $finish(-1);
    endrule

    method Action allocate(UInt#(32) id_, Opcode opc_, Vector#(2, Int#(32)) in, Int#(32) out);
        id <= id_;
        allocated <= True;
        opc <= opc_;
        input_idx <= in;
        output_idx <= out;
        count <= 0;
    endmethod

endmodule


typedef enum {
    AccumBigTile_Fill,
    AccumBigTile_Accum,
    AccumBigTile_Drain
} AccumBigTileState deriving (Bits, Eq, FShow);

interface AccumBigTile_IFC;
    method Action allocate(UInt#(32) id, UInt#(32) rank, Opcode opc, Vector#(2, Int#(32)) in, Vector#(2, Int#(32)) out);
endinterface

module mkAccumBigTile#(
    // To ALU
    Wire#(Vector#(2, Tile)) to_alu,
    Wire#(Tile) from_alu,
    // General IO
    Vector#(ACCUM_BIG_TILE_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_BIG_TILE_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (AccumBigTile_IFC);

    Reg#(UInt#(32)) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, Int#(32))) input_idx <- mkReg(replicate(0));
    Reg#(Vector#(2, Int#(32))) output_idx <- mkReg(replicate(0));
    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    let input_fifo = input_fifos[0];
    let partial_input_fifo = input_fifos[1];
    let partial_output_fifo = output_fifos[0];
    let output_fifo = output_fifos[1];

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule forward_end if (input_fifo.first matches tagged Tag_EndToken &&& allocated);
        print_debug(cc, "mkAccumBigTile", id);

        input_fifo.deq;
        enq(partial_output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 0);
    endrule

    rule forward_end_2 if (partial_input_fifo.first matches tagged Tag_EndToken &&& allocated);
        print_debug(cc, "mkAccumBigTile", id);

        partial_input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 1);
    endrule

    rule fill if (state == AccumBigTile_Fill  && allocated);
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

    rule accumulate if (state == AccumBigTile_Accum  && allocated);
        print_debug(cc, "mkAccumBigTile", id);

        let add = input_fifo.first;
        let acc = partial_input_fifo.first;
        input_fifo.deq;
        partial_input_fifo.deq;

        let st = tpl_2(add.Tag_Data);
        to_alu <= cons(tpl_1(add.Tag_Data).Tag_Tile, cons(tpl_1(acc.Tag_Data).Tag_Tile, nil));
        let out = from_alu;

        if (st >= rank) begin 
            state <= AccumBigTile_Drain;
        end 

        enq(partial_output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, st), "mkAccumBigTile", id, cc, 0);
    endrule

    rule drain if (state == AccumBigTile_Drain && allocated);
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
    
    method Action allocate(UInt#(32) id_, UInt#(32) rank_, Opcode opc_, Vector#(2, Int#(32)) in, Vector#(2, Int#(32)) out);
        id <= id_;
        rank <= rank_;
        allocated <= True;
        opc <= opc_;
        input_idx <= in;
        output_idx <= out;
    endmethod
endmodule



module mkTileReader#(UInt#(32) id, Integer num_entries, String filename, Bit#(8) port_id, RamulatorArbiterIO arbiter) (Empty);
    FileReader_IFC#(TaggedTile) reader <- mkFileReader(num_entries, filename, port_id, arbiter);
endmodule

module mkPrinter#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(0, Put#(ChannelMessage)) output_fifo) (Empty);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule print if (allocated);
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

interface Scan_IFC;
    method Action allocate(Opcode opc, Int#(32) in, Int#(32) out);
endinterface

// TODO: Implement Scan
module mkScan#(Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Scan_IFC);

endmodule 

module mkSelectGen#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule 



module mkDynOffChipLoad#(UInt#(32) id, parameter String addr, Bool pred, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule

endpackage