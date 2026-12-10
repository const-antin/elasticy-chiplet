import Vector::*;
import Types::*;
import TestBase::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import FShow::*;
import UnifiedMeta::*;

module mkChunkPaddingTest#(Integer chunks)(Empty);
    let reshape <- mkUnifiedMeta(0);
    FIFOF#(ChannelMessageBits) input_fifo <- mkFIFOF;
    mkConnection(input_fifo, reshape.recv[0]);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    Reg#(UInt#(8)) sent <- mkReg(0);
    function ChannelMessageBits tile(Bit#(128) value, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(value), st, 0), id: gid});
    endfunction
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 2000) begin $display("FAIL: padding watchdog"); test_failure(); end
    endrule
    // Deliberately withhold acknowledgement: padding must not advance early.
    rule consume (cycles % 7 == 0 &&& reshape.send[0].dataout matches tagged Valid .bits);
        ChannelMessage msg = unpack(bits);
        reshape.send[0].ack;
        case (msg.body) matches
            tagged Tag_Data {.data, .st, .tst}: begin
                // Lengths 1, C-1, C+1 yield C, C, 2C, respectively.
                UInt#(32) c = fromInteger(chunks);
                UInt#(32) pos = count < c ? count : count < 2*c ? count - c : count - 2*c;
                UInt#(32) len = count < c ? 1 : count < 2*c ? c-1 : c+1;
                Bit#(128) value = pos < len ? zeroExtend(pack(pos + 1)) : 0;
                StopToken stop = count == c-1 || count == 2*c-1 || count == 4*c-1 ? 4 : count == 3*c-1 ? 3 : 2;
                if (data != tagged Tag_Tile zeroExtend(value) || st != stop || tst != 0 || count >= 4*c || ended) begin
                    $display("FAIL: padding output %0d expected value=%0d st=%0d got ", count, value, stop, fshow(msg));
                    test_failure();
                end
                count <= count + 1;
            end
            tagged Tag_EndToken: begin
                if (count != fromInteger(4*chunks) || ended) begin $display("FAIL: padding End"); test_failure(); end
                ended <= True;
            end
        endcase
    endrule
    mkAutoFSM(seq
        action
            reshape.set_new_config(tagged Valid tagged Tag_TiledReshape TiledReshapeConfig {
                chunk_size: fromInteger(chunks), num_cols: 1, num_rows: 1, pad_value: tagged Valid 0,
                input_idx: 0, output_idx: 0 }, gid.sid);
        endaction
        action input_fifo.enq(tile(1, 3)); endaction
        while (sent < fromInteger(chunks-1)) action
            input_fifo.enq(tile(zeroExtend(pack(sent + 1)), sent == fromInteger(chunks-2) ? 3 : 2));
            sent <= sent + 1;
        endaction
        action sent <= 0; endaction
        while (sent < fromInteger(chunks+1)) action
            input_fifo.enq(tile(zeroExtend(pack(sent + 1)), sent == fromInteger(chunks) ? 3 : 2));
            sent <= sent + 1;
        endaction
        action input_fifo.enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid})); endaction
        await(ended);
        delay(32);
        action
            if (!reshape.all_outputs_end_token_dequeued) begin $display("FAIL: padding completion"); test_failure(); end
            $display("PASS: UnifiedMeta pads ragged groups at origin under backpressure, C=%0d", chunks);
        endaction
    endseq);
endmodule

(* synthesize *)
module mkTiledReshapePaddingTest(Empty);
    let test <- mkChunkPaddingTest(4);
endmodule
(* synthesize *)
module mkTiledReshapePaddingC2Test(Empty);
    let test <- mkChunkPaddingTest(2);
endmodule
(* synthesize *)
module mkTiledReshapePaddingC16Test(Empty);
    let test <- mkChunkPaddingTest(16);
endmodule
