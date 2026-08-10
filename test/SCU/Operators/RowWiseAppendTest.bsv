import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/RowWiseAppend.bsv"

module mkRowWiseAppendSmokeTest (Test);
    let r <- mkRowWiseAppend(0);
    rule fin;
        test_success();
    endrule
endmodule

module mkRowWiseAppendTest (Test);
    let r <- mkRowWiseAppend(0);
    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) tensor_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) vector_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) index_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);

    rule send_t if (tensor_fifo.notEmpty); r.recv_tensor.datain(tensor_fifo.first); endrule
    rule ack_t if (r.recv_tensor.accept()); tensor_fifo.deq(); endrule
    rule send_v if (vector_fifo.notEmpty); r.recv_vector.datain(vector_fifo.first); endrule
    rule ack_v if (r.recv_vector.accept()); vector_fifo.deq(); endrule
    rule send_i if (index_fifo.notEmpty); r.recv_index.datain(index_fifo.first); endrule
    rule ack_i if (r.recv_index.accept()); index_fifo.deq(); endrule
    rule drain if (r.send.dataout() matches tagged Valid .msg); output_fifo.enq(msg); r.send.ack(); endrule

    function Data extractData(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .*, .*, .*}: return d;
            default: return ?;
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- r.set_new_config(tagged Valid tagged Tag_RowWiseAppend RowWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, row_rank: 1
            });
        endaction
        action index_fifo.enq(mkMsg(tagged Tag_Tile 1, 0, 0)); endaction
        action vector_fifo.enq(mkMsg(tagged Tag_Tile 99, 1, 0)); endaction
        action tensor_fifo.enq(mkMsg(tagged Tag_Tile 10, 1, 0)); endaction
        action tensor_fifo.enq(mkMsg(tagged Tag_Tile 20, 1, 0)); endaction
        action tensor_fifo.enq(mkMsg(tagged Tag_Tile 30, 1, 1)); endaction
        delay(30);
        action
            if (extractData(output_fifo.first) != tagged Tag_Tile 10) begin
                $display("ERROR: row 0 should pass through unchanged"); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            if (extractData(output_fifo.first) != tagged Tag_Tile 99) begin
                $display("ERROR: row 1 should be replaced by vector's value"); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            if (extractData(output_fifo.first) != tagged Tag_Tile 30) begin
                $display("ERROR: row 2 should pass through unchanged"); test_failure();
            end
            output_fifo.deq();
        endaction
        test_success();
    endseq);
endmodule
