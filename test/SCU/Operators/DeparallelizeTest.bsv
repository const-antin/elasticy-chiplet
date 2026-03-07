import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/Deparallelize.bsv"

module mkDeparallalizeSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let dp <- mkDeparallelize(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

module mkDeparallelizeTest (Test);
    Bit#(4) stage_position = 0;
    let dp <- mkDeparallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, 0, et), id: default_id, ctr: 0});
    endfunction

    FIFOF#(ChannelMessageBits) input_a_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) input_b_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);

    rule send_a if (input_a_fifo.notEmpty);
        dp.recv_a.datain(input_a_fifo.first);
    endrule
    rule ack_a if (dp.recv_a.accept());
        input_a_fifo.deq();
    endrule

    rule send_b if (input_b_fifo.notEmpty);
        dp.recv_b.datain(input_b_fifo.first);
    endrule
    rule ack_b if (dp.recv_b.accept());
        input_b_fifo.deq();
    endrule

    rule drain_output if (dp.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        dp.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .cnt, .et}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- dp.set_new_config(tagged Valid tagged Tag_Deparallelize DeparallelizeConfig {
                input_idx: cons(0, cons(1, nil)),
                output_idx: 0
            });
        endaction
        action dp.set_default_config(); endaction

        // do_a=True: take from A first, output (a_data, st=0)
        // do_a=False: take from B, output (b_data, b_st)
        // Enqueue both so the operator can round-robin
        action input_a_fifo.enq(mkMsg(tagged Tag_Tile 10, 3, 0)); endaction
        action input_b_fifo.enq(mkMsg(tagged Tag_Tile 20, 7, 1)); endaction
        action input_a_fifo.enq(mkMsg(tagged Tag_Tile 30, 5, 0)); endaction

        delay(20);

        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Deparallelize out 1: data=%s st=%d", fshow(d), st);
            if (d != tagged Tag_Tile 10) begin
                $display("ERROR: expected data=10"); test_failure();
            end
            if (st != 0) begin
                $display("ERROR: for input A, expected st=0, got %d", st); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Deparallelize out 2: data=%s st=%d et=%d", fshow(d), st, et);
            if (d != tagged Tag_Tile 20) begin
                $display("ERROR: expected data=20"); test_failure();
            end
            if (st != 7) begin
                $display("ERROR: for input B, expected st=7, got %d", st); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            if (d != tagged Tag_Tile 30 || st != 0) begin
                $display("ERROR: third output mismatch"); test_failure();
            end
            output_fifo.deq();
        endaction

        test_success();
    endseq);
endmodule
