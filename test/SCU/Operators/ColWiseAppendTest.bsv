import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/ColWiseAppend.bsv"

module mkColWiseAppendSmokeTest (Test);
    let r <- mkColWiseAppend(0);
    rule fin;
        test_success();
    endrule
endmodule

module mkColWiseAppendHandshakeTest (Test);
    let r <- mkColWiseAppend(0);
    let default_id = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_MU}, pid: 3};

    // Form wide fixture values, then truncate explicitly for the timing datapath.
    function Tile sequentialTile(Integer base);
        Integer scalar_bits = valueOf(SizeOf#(Scalar));
        Integer tile_size = valueOf(TILE_SIZE);
        Tile result = 0;
        for (Integer i = 0; i < tile_size * tile_size; i = i + 1) begin
            Bit#(32) value = fromInteger(base + i);
            Bit#(SizeOf#(Scalar)) lane = truncate(value);
            result[((i + 1) * scalar_bits) - 1 : i * scalar_bits] = lane;
        end
        return result;
    endfunction

    function Tile expectedColumnOne(Integer tensor_base, Integer vector_base);
        Integer scalar_bits = valueOf(SizeOf#(Scalar));
        Integer tile_size = valueOf(TILE_SIZE);
        Tile result = sequentialTile(tensor_base);
        for (Integer row = 0; row < tile_size; row = row + 1) begin
            Bit#(32) value = fromInteger(vector_base + row);
            Bit#(SizeOf#(Scalar)) lane = truncate(value);
            Integer pos = row * tile_size + 1;
            result[((pos + 1) * scalar_bits) - 1 : pos * scalar_bits] = lane;
        end
        return result;
    endfunction

    function ChannelMessageBits mkMsg(Tile tile, StopToken st, TileSt t_st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, t_st), id: default_id});
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage {body: tagged Tag_EndToken, id: default_id});
    endfunction

    function Tile indexTile(UInt#(32) index);
        return zeroExtend(pack(index));
    endfunction

    function Bool matchesTile(ChannelMessageBits bits, Tile expected, StopToken expected_st, TileSt expected_t_st);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .t_st}: begin
                case (d) matches
                    tagged Tag_Tile .tile:
                        return cm.id == default_id && tile == expected &&
                               st == expected_st && t_st == expected_t_st;
                    default: return False;
                endcase
            end
            default: return False;
        endcase
    endfunction

    function Bool isEnd(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_EndToken: return cm.id == default_id;
            default: return False;
        endcase
    endfunction

    function Bool maybeMatchesTile(Maybe#(ChannelMessageBits) maybe_bits, Tile expected,
                                   StopToken expected_st, TileSt expected_t_st);
        case (maybe_bits) matches
            tagged Valid .bits: return matchesTile(bits, expected, expected_st, expected_t_st);
            default: return False;
        endcase
    endfunction

    function Bool maybeIsEnd(Maybe#(ChannelMessageBits) maybe_bits);
        case (maybe_bits) matches
            tagged Valid .bits: return isEnd(bits);
            default: return False;
        endcase
    endfunction

    FIFOF#(ChannelMessageBits) tensor_fifo <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) vector_fifo <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) index_fifo <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(4);
    Reg#(Bool) ack_enabled <- mkReg(False);

    rule send_t if (tensor_fifo.notEmpty); r.recv_tensor.datain(tensor_fifo.first); endrule
    rule ack_t if (r.recv_tensor.accept()); tensor_fifo.deq(); endrule
    rule send_v if (vector_fifo.notEmpty); r.recv_vector.datain(vector_fifo.first); endrule
    rule ack_v if (r.recv_vector.accept()); vector_fifo.deq(); endrule
    rule send_i if (index_fifo.notEmpty); r.recv_index.datain(index_fifo.first); endrule
    rule ack_i if (r.recv_index.accept()); index_fifo.deq(); endrule
    rule drain if (ack_enabled &&& r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    mkAutoFSM(seq
        action
            let unused <- r.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, num_cols: 1
            });
        endaction
        action index_fifo.enq(mkMsg(indexTile(1), 2, 0)); endaction
        action vector_fifo.enq(mkMsg(sequentialTile(300), 2, 0)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(50), 2, 9)); endaction
        delay(8);
        action
            if (!maybeMatchesTile(r.send.dataout(), expectedColumnOne(50, 300), 2, 9) ||
                !tensor_fifo.notEmpty || !vector_fifo.notEmpty || !index_fifo.notEmpty) begin
                $display("ERROR: ColWiseAppend changed or dequeued a stalled patched output");
                test_failure();
            end
        endaction
        delay(4);
        action
            if (!maybeMatchesTile(r.send.dataout(), expectedColumnOne(50, 300), 2, 9)) begin
                $display("ERROR: ColWiseAppend patched output was not stable under backpressure");
                test_failure();
            end
            ack_enabled <= True;
        endaction
        delay(4);
        action ack_enabled <= False; endaction
        action tensor_fifo.enq(mkEnd()); vector_fifo.enq(mkEnd()); index_fifo.enq(mkEnd()); endaction
        delay(4);
        action
            if (!maybeIsEnd(r.send.dataout()) ||
                !tensor_fifo.notEmpty || !vector_fifo.notEmpty || !index_fifo.notEmpty ||
                r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: ColWiseAppend end token advanced without output ack");
                test_failure();
            end
            ack_enabled <= True;
        endaction
        delay(4);
        action
            if (!matchesTile(output_fifo.first, expectedColumnOne(50, 300), 2, 9)) begin
                $display("ERROR: ColWiseAppend lost patched output before end token");
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            if (!isEnd(output_fifo.first)) begin
                $display("ERROR: ColWiseAppend did not emit one end token");
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            if (tensor_fifo.notEmpty || vector_fifo.notEmpty || index_fifo.notEmpty ||
                output_fifo.notEmpty || !r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: ColWiseAppend did not acknowledge all three end tokens");
                test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule

module mkColWiseAppendTest (Test);
    let r <- mkColWiseAppend(0);
    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    // Form wide fixture values, then truncate explicitly for the timing datapath.
    function Tile sequentialTile(Integer base);
        Integer scalar_bits = valueOf(SizeOf#(Scalar));
        Integer tile_size = valueOf(TILE_SIZE);
        Tile result = 0;
        for (Integer i = 0; i < tile_size * tile_size; i = i + 1) begin
            Bit#(32) value = fromInteger(base + i);
            Bit#(SizeOf#(Scalar)) lane = truncate(value);
            result[((i + 1) * scalar_bits) - 1 : i * scalar_bits] = lane;
        end
        return result;
    endfunction

    // Hand-derived fixture for inserting vector row 0 into local column 1.
    function Tile expectedColumnOne(Integer tensor_base, Integer vector_base);
        Integer scalar_bits = valueOf(SizeOf#(Scalar));
        Integer tile_size = valueOf(TILE_SIZE);
        Tile result = sequentialTile(tensor_base);
        for (Integer row = 0; row < tile_size; row = row + 1) begin
            Bit#(32) value = fromInteger(vector_base + row);
            Bit#(SizeOf#(Scalar)) lane = truncate(value);
            Integer pos = row * tile_size + 1;
            result[((pos + 1) * scalar_bits) - 1 : pos * scalar_bits] = lane;
        end
        return result;
    endfunction

    function ChannelMessageBits mkMsg(Tile tile, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0),
            id: default_id
        });
    endfunction

    function Tile indexTile(UInt#(32) index);
        return zeroExtend(pack(index));
    endfunction

    function Tuple2#(Tile, StopToken) extractTile(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: begin
                case (d) matches
                    tagged Tag_Tile .tile: return tuple2(tile, st);
                    default: return ?;
                endcase
            end
            default: return ?;
        endcase
    endfunction

    FIFOF#(ChannelMessageBits) tensor_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) vector_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) index_fifo <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_t if (tensor_fifo.notEmpty); r.recv_tensor.datain(tensor_fifo.first); endrule
    rule ack_t if (r.recv_tensor.accept()); tensor_fifo.deq(); endrule
    rule send_v if (vector_fifo.notEmpty); r.recv_vector.datain(vector_fifo.first); endrule
    rule ack_v if (r.recv_vector.accept()); vector_fifo.deq(); endrule
    rule send_i if (index_fifo.notEmpty); r.recv_index.datain(index_fifo.first); endrule
    rule ack_i if (r.recv_index.accept()); index_fifo.deq(); endrule
    rule drain if (r.send.dataout() matches tagged Valid .msg); output_fifo.enq(msg); r.send.ack(); endrule

    function Action checkOutput(Tile expected_tile, StopToken expected_st, String label);
        action
            match {.tile, .st} = extractTile(output_fifo.first);
            if (tile != expected_tile || st != expected_st) begin
                $display("ERROR: %s: expected st=%0d tile=%h, got st=%0d tile=%h",
                         label, expected_st, expected_tile, st, tile);
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // A 2x3 grid of physical tiles. Logical column TILE_SIZE + 1 is local column 1
    // in physical tile-grid column 1. Each row skips col 0, patches col 1,
    // and forwards the row tail.
    mkAutoFSM(seq
        action
            let unused <- r.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, num_cols: 3
            });
        endaction
        action index_fifo.enq(mkMsg(indexTile(fromInteger(valueOf(TILE_SIZE) + 1)), 2)); endaction
        action vector_fifo.enq(mkMsg(sequentialTile(300), 0)); endaction
        action vector_fifo.enq(mkMsg(sequentialTile(400), 2)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(10), 0)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(30), 0)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(50), 1)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(70), 0)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(90), 0)); endaction
        action tensor_fifo.enq(mkMsg(sequentialTile(110), 2)); endaction
        delay(60);
        checkOutput(sequentialTile(10), 0, "tile-grid row 0 col 0");
        checkOutput(expectedColumnOne(30, 300), 0, "target column row 0");
        checkOutput(sequentialTile(50), 1, "tile-grid row 0 col 2");
        checkOutput(sequentialTile(70), 0, "tile-grid row 1 col 0");
        checkOutput(expectedColumnOne(90, 400), 0, "target column row 1");
        checkOutput(sequentialTile(110), 2, "tile-grid row 1 col 2");
        action
            if (tensor_fifo.notEmpty || vector_fifo.notEmpty || index_fifo.notEmpty || output_fifo.notEmpty) begin
                $display("ERROR: ColWiseAppend did not consume exactly one matrix, vector, and index");
                test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule
