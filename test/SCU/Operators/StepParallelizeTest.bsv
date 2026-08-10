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
import Connectable::*;

`include "src/SCU/Operators/StepParallelize.bsv"

module mkStepParallelizeSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let sp <- mkStepParallelize(stage_position);
    rule fin;
        test_success();
    endrule
endmodule

module mkStepParallelizeTest (Test);
    Bit#(4) stage_position = 0;
    let sp <- mkStepParallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    let input_fifo <- mkSizedFIFOF(8);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkSizedFIFOF(8));

    rule send_in if (input_fifo.notEmpty);
        sp.recv.datain(input_fifo.first);
    endrule
    rule ack_in if (sp.recv.accept());
        input_fifo.deq();
    endrule

    for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
        rule drain if (sp.send[k].dataout() matches tagged Valid .msg);
            out_fifos[k].enq(msg);
            sp.send[k].ack();
        endrule
    end

    mkAutoFSM(seq
        action
            Vector#(NUM_PORTS, UInt#(8)) sc = replicate(0);
            sc[0] = 2; sc[1] = 1;
            let x <- sp.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {
                input_idx: 0,
                output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Invalid, cons(tagged Invalid, nil)))),
                par_factor: 2,
                rank: 1,
                switch_cycles: sc
            });
        endaction

        // par_factor=2, rank=1, switch_cycles=[2,1,0,0]: lane 0 holds for 2
        // qualifying (st>=rank) messages before round-robin switching to lane
        // 1, which holds for only 1 before switching back to lane 0. All
        // three messages below have st=1, so all qualify.
        //
        // Each lane double-buffers: the flit currently occupying a lane is
        // only emitted when the *next* flit routed to that same lane arrives
        // (or, for the input stream's last flit, on flush). Traced step by
        // step:
        //   msg1 (d=1,st=1,et=0) -> routed to lane0 (1st hit); lane0 was
        //                           empty so msg1 is only absorbed, nothing
        //                           emitted yet.
        //   msg2 (d=2,st=1,et=0) -> routed to lane0 (2nd hit, meets
        //                           switch_cycles[0]=2, so lane advances to
        //                           1 for the *next* message); lane0 already
        //                           held msg1, so msg1 is emitted on send[0]
        //                           with its original et=0, and msg2 replaces
        //                           it as lane0's held flit.
        //   msg3 (d=3,st=1,et=1) -> routed to lane1 (1st hit, meets
        //                           switch_cycles[1]=1); lane1 was empty so
        //                           msg3 is only absorbed. Its et=1 triggers
        //                           flush of the whole stream.
        //   flush               -> lane0's held msg2 is emitted on send[0]
        //                           with et forced to 1; lane1's held msg3
        //                           is emitted on send[1] with et forced to
        //                           1 - both lanes flush simultaneously.
        //
        // Expected: send[0] receives (d=1,st=1,et=0) then (d=2,st=1,et=1).
        //           send[1] receives (d=3,st=1,et=1).
        action input_fifo.enq(mkMsg(tagged Tag_Tile 1, 1, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 2, 1, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 3, 1, 1)); endaction

        delay(30);

        action
            if (out_fifos[0].notEmpty) begin
                let {d, st, et} = extractDSE(out_fifos[0].first);
                $display("StepParallelize lane0 msg1: d=%s st=%d et=%d", fshow(d), st, et);
                if (d != tagged Tag_Tile 1 || st != 1 || et != 0) begin
                    $display("ERROR: expected lane0 msg1 d=1 st=1 et=0");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to have a first (held-then-emitted) message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[0].notEmpty) begin
                let {d, st, et} = extractDSE(out_fifos[0].first);
                $display("StepParallelize lane0 msg2 (flushed): d=%s st=%d et=%d", fshow(d), st, et);
                if (d != tagged Tag_Tile 2 || st != 1 || et != 1) begin
                    $display("ERROR: expected lane0 msg2 (flushed) d=2 st=1 et=1");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to have a second (flushed) message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[1].notEmpty) begin
                let {d, st, et} = extractDSE(out_fifos[1].first);
                $display("StepParallelize lane1 msg (flushed): d=%s st=%d et=%d", fshow(d), st, et);
                if (d != tagged Tag_Tile 3 || st != 1 || et != 1) begin
                    $display("ERROR: expected lane1 msg (flushed) d=3 st=1 et=1");
                    test_failure();
                end
                out_fifos[1].deq();
            end else begin
                $display("ERROR: expected lane 1 to have received the flushed message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[0].notEmpty || out_fifos[1].notEmpty ||
                out_fifos[2].notEmpty || out_fifos[3].notEmpty) begin
                $display("ERROR: expected no further output after flush completed");
                test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule
