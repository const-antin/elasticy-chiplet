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
    function ChannelMessageBits mkMsg(Data d, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(d, st, 0), id: default_id});
    endfunction

    function ChannelMessageBits mkEndMsg();
        return pack(ChannelMessage {body: tagged Tag_EndToken, id: default_id});
    endfunction

    function Tuple2#(Data, StopToken) extractDS(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Bool isEndToken(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        return cm.body matches tagged Tag_EndToken ? True : False;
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
        // three messages below have st=1, so all qualify. The end of stream
        // arrives as a standalone Tag_EndToken (no inline flag on data
        // anymore), mirroring dfsim's out-of-band Message::End.
        //
        // Each lane double-buffers: the flit currently occupying a lane is
        // only emitted when the *next* flit routed to that same lane arrives
        // (or, for the input stream's last flit, on flush). Traced step by
        // step:
        //   msg1 (d=1,st=1) -> routed to lane0 (1st hit); lane0 was empty so
        //                      msg1 is only absorbed, nothing emitted yet.
        //   msg2 (d=2,st=1) -> routed to lane0 (2nd hit, meets
        //                      switch_cycles[0]=2, so lane advances to 1 for
        //                      the *next* message); lane0 already held msg1,
        //                      so msg1 is emitted on send[0], and msg2
        //                      replaces it as lane0's held flit.
        //   msg3 (d=3,st=1) -> routed to lane1 (1st hit, meets
        //                      switch_cycles[1]=1); lane1 was empty so msg3
        //                      is only absorbed.
        //   End token        -> triggers flush of the whole stream: phase A
        //                      drains lane0's held msg2 and lane1's held
        //                      msg3 as plain data; phase B then broadcasts a
        //                      standalone Tag_EndToken to every active lane
        //                      (0 and 1), matching dfsim's unconditional
        //                      per-output Message::End.
        //
        // Expected: send[0] receives (d=1,st=1), (d=2,st=1), then EndToken.
        //           send[1] receives (d=3,st=1), then EndToken.
        action input_fifo.enq(mkMsg(tagged Tag_Tile 1, 1)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 2, 1)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 3, 1)); endaction
        action input_fifo.enq(mkEndMsg()); endaction

        delay(30);

        action
            if (out_fifos[0].notEmpty) begin
                let {d, st} = extractDS(out_fifos[0].first);
                $display("StepParallelize lane0 msg1: d=%s st=%d", fshow(d), st);
                if (d != tagged Tag_Tile 1 || st != 1) begin
                    $display("ERROR: expected lane0 msg1 d=1 st=1");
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
                let {d, st} = extractDS(out_fifos[0].first);
                $display("StepParallelize lane0 msg2 (flushed): d=%s st=%d", fshow(d), st);
                if (d != tagged Tag_Tile 2 || st != 1) begin
                    $display("ERROR: expected lane0 msg2 (flushed) d=2 st=1");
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
                let {d, st} = extractDS(out_fifos[1].first);
                $display("StepParallelize lane1 msg (flushed): d=%s st=%d", fshow(d), st);
                if (d != tagged Tag_Tile 3 || st != 1) begin
                    $display("ERROR: expected lane1 msg (flushed) d=3 st=1");
                    test_failure();
                end
                out_fifos[1].deq();
            end else begin
                $display("ERROR: expected lane 1 to have received the flushed message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[0].notEmpty) begin
                if (!isEndToken(out_fifos[0].first)) begin
                    $display("ERROR: expected lane 0's next message to be a Tag_EndToken");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to receive a terminal Tag_EndToken");
                test_failure();
            end
        endaction
        action
            if (out_fifos[1].notEmpty) begin
                if (!isEndToken(out_fifos[1].first)) begin
                    $display("ERROR: expected lane 1's next message to be a Tag_EndToken");
                    test_failure();
                end
                out_fifos[1].deq();
            end else begin
                $display("ERROR: expected lane 1 to receive a terminal Tag_EndToken");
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

// A lane that never buffers a single flit before the stream ends must still
// receive its terminal Tag_EndToken -- dfsim broadcasts Message::End to
// EVERY configured output unconditionally (see step_parallelize.rs's own
// `step_parallelize_never_switches_below_rank` test, where the never-used
// lane's channel still gets a trailing Message::End). par_factor=2,
// rank=3: both inputs below rank never trigger a lane switch, so lane 1 is
// active but stays completely untouched until the end token arrives.
module mkStepParallelizeEmptyLaneEndTest (Test);
    Bit#(4) stage_position = 0;
    let sp <- mkStepParallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    function ChannelMessageBits mkMsg(Data d, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(d, st, 0), id: default_id});
    endfunction
    function ChannelMessageBits mkEndMsg();
        return pack(ChannelMessage {body: tagged Tag_EndToken, id: default_id});
    endfunction
    function Bool isEndToken(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        return cm.body matches tagged Tag_EndToken ? True : False;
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
            sc[0] = 1; sc[1] = 1;
            let x <- sp.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {
                input_idx: 0,
                output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Invalid, cons(tagged Invalid, nil)))),
                par_factor: 2,
                rank: 3,
                switch_cycles: sc
            });
        endaction

        action input_fifo.enq(mkMsg(tagged Tag_Tile 1, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 2, 0)); endaction
        action input_fifo.enq(mkEndMsg()); endaction

        delay(30);

        action
            if (out_fifos[0].notEmpty) begin
                let cm = unpack(out_fifos[0].first);
                if (cm.body matches tagged Tag_Data .t) begin
                    if (tpl_1(t) != tagged Tag_Tile 1 || tpl_2(t) != 0) begin
                        $display("ERROR: expected lane0 first data d=1 st=0");
                        test_failure();
                    end
                end else begin
                    $display("ERROR: expected lane0's first message to be Tag_Data");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to have its first (held-then-emitted) message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[0].notEmpty) begin
                let cm = unpack(out_fifos[0].first);
                if (cm.body matches tagged Tag_Data .t) begin
                    if (tpl_1(t) != tagged Tag_Tile 2 || tpl_2(t) != 0) begin
                        $display("ERROR: expected lane0 flushed data d=2 st=0");
                        test_failure();
                    end
                end else begin
                    $display("ERROR: expected lane0's flushed message to be Tag_Data");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to have its flushed data message");
                test_failure();
            end
        endaction
        action
            if (out_fifos[0].notEmpty) begin
                if (!isEndToken(out_fifos[0].first)) begin
                    $display("ERROR: expected lane 0's next message to be a Tag_EndToken");
                    test_failure();
                end
                out_fifos[0].deq();
            end else begin
                $display("ERROR: expected lane 0 to receive a terminal Tag_EndToken");
                test_failure();
            end
        endaction
        action
            // Lane 1 never buffered a single flit, yet it is an active
            // (par_factor=2) lane -- it must still get exactly one bare
            // Tag_EndToken, matching dfsim's unconditional per-output
            // Message::End broadcast.
            if (out_fifos[1].notEmpty) begin
                if (!isEndToken(out_fifos[1].first)) begin
                    $display("ERROR: expected lane 1's only message to be a Tag_EndToken");
                    test_failure();
                end
                out_fifos[1].deq();
            end else begin
                $display("ERROR: expected never-used lane 1 to still receive a terminal Tag_EndToken");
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
