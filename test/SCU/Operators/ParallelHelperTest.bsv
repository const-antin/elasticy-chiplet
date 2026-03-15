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

`include "src/SCU/Operators/ParallelHelper.bsv"

module mkParallelHelperSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let ph <- mkParallelHelper(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

module mkParallelHelperTest (Test);
    Bit#(4) stage_position = 0;
    let ph <- mkParallelHelper(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, 0, 0), id: default_id, ctr: 0});
    endfunction

    FIFOF#(ChannelMessageBits) input_fifo <- mkSizedFIFOF(8);
    Vector#(2, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkSizedFIFOF(8));

    rule send_input if (input_fifo.notEmpty);
        ph.recv.datain(input_fifo.first);
    endrule

    rule ack_input if (ph.recv.accept());
        input_fifo.deq();
    endrule

    for (Integer i = 0; i < 2; i = i + 1) begin
        rule drain_output if (ph.send()[i].dataout() matches tagged Valid .msg);
            output_fifos[i].enq(msg);
            ph.send()[i].ack();
        endrule
    end

    function Data extractData(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .cnt, .et}: return d;
            default: return ?;
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- ph.set_new_config(tagged Valid tagged Tag_ParallelHelper ParallelHelperConfig {
                input_idx: 0,
                output_idx: cons(0, cons(1, nil))
            });
        endaction
        action ph.set_default_config(); endaction

        // flip=True initially: first goes to output 0, second to output 1, etc.
        action input_fifo.enq(mkMsg(tagged Tag_Tile 10, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 20, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 30, 1)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 40, 1)); endaction

        delay(20);

        action
            let d0 = extractData(output_fifos[0].first);
            $display("Output 0 first: %s", fshow(d0));
            if (d0 != tagged Tag_Tile 10) begin
                $display("ERROR: expected tile 10 on output 0, got %s", fshow(d0));
                test_failure();
            end
            output_fifos[0].deq();
        endaction
        action
            let d1 = extractData(output_fifos[1].first);
            $display("Output 1 first: %s", fshow(d1));
            if (d1 != tagged Tag_Tile 20) begin
                $display("ERROR: expected tile 20 on output 1, got %s", fshow(d1));
                test_failure();
            end
            output_fifos[1].deq();
        endaction
        action
            let d0 = extractData(output_fifos[0].first);
            $display("Output 0 second: %s", fshow(d0));
            if (d0 != tagged Tag_Tile 30) begin
                $display("ERROR: expected tile 30 on output 0, got %s", fshow(d0));
                test_failure();
            end
            output_fifos[0].deq();
        endaction
        action
            let d1 = extractData(output_fifos[1].first);
            $display("Output 1 second: %s", fshow(d1));
            if (d1 != tagged Tag_Tile 40) begin
                $display("ERROR: expected tile 40 on output 1, got %s", fshow(d1));
                test_failure();
            end
            output_fifos[1].deq();
        endaction

        test_success();
    endseq);
endmodule
