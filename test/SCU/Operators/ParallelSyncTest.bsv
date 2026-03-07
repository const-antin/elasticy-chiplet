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

`include "src/SCU/Operators/ParallelSync.bsv"

module mkParallelSyncSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let ps <- mkParallelSync(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

module mkParallelSyncTest (Test);
    Bit#(4) stage_position = 0;
    let ps <- mkParallelSync(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, 0, et), id: default_id, ctr: 0});
    endfunction

    FIFOF#(ChannelMessageBits) input_a_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) input_b_fifo <- mkSizedFIFOF(8);
    Vector#(2, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkSizedFIFOF(8));

    rule send_a if (input_a_fifo.notEmpty);
        ps.recv_a.datain(input_a_fifo.first);
    endrule
    rule ack_a if (ps.recv_a.accept());
        input_a_fifo.deq();
    endrule

    rule send_b if (input_b_fifo.notEmpty);
        ps.recv_b.datain(input_b_fifo.first);
    endrule
    rule ack_b if (ps.recv_b.accept());
        input_b_fifo.deq();
    endrule

    for (Integer i = 0; i < 2; i = i + 1) begin
        rule drain_output if (ps.send()[i].dataout() matches tagged Valid .msg);
            output_fifos[i].enq(msg);
            ps.send()[i].ack();
        endrule
    end

    function Tuple2#(Data, StopToken) extractDS(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .cnt, .et}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- ps.set_new_config(tagged Valid tagged Tag_ParallelSync ParallelSyncConfig {
                input_idx: cons(0, cons(1, nil)),
                output_idx: cons(0, cons(1, nil))
            });
        endaction
        action ps.set_default_config(); endaction

        // a=(data=10, st=0), b=(data=20, st=5)
        // Expected: out[0]=(10, st=5), out[1]=(20, st=5)
        action
            input_a_fifo.enq(mkMsg(tagged Tag_Tile 10, 0, 0));
        endaction
        action
            input_b_fifo.enq(mkMsg(tagged Tag_Tile 20, 5, 0));
        endaction

        delay(20);

        action
            let {d0, st0} = extractDS(output_fifos[0].first);
            $display("ParallelSync out[0]: data=%s st=%d", fshow(d0), st0);
            if (d0 != tagged Tag_Tile 10) begin
                $display("ERROR: out[0] data should be 10");
                test_failure();
            end
            if (st0 != 5) begin
                $display("ERROR: out[0] st should be 5 (b's st), got %d", st0);
                test_failure();
            end
            output_fifos[0].deq();
        endaction
        action
            let {d1, st1} = extractDS(output_fifos[1].first);
            $display("ParallelSync out[1]: data=%s st=%d", fshow(d1), st1);
            if (d1 != tagged Tag_Tile 20) begin
                $display("ERROR: out[1] data should be 20");
                test_failure();
            end
            if (st1 != 5) begin
                $display("ERROR: out[1] st should be 5 (b's st), got %d", st1);
                test_failure();
            end
            output_fifos[1].deq();
        endaction

        test_success();
    endseq);
endmodule
