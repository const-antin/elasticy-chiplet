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

`include "src/SCU/Operators/StepDeparallelize.bsv"

module mkStepDeparallelizeSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let sd <- mkStepDeparallelize(stage_position);
    rule fin;
        test_success();
    endrule
endmodule

// Exercises both hand-off paths in one run:
//   - count-based round-robin switch (switch_cycles[current] qualifying
//     hits reached, while the current lane has NOT ended) — this is the
//     path that must actually move rg_current to a different lane.
//   - end-token-forced hand-off (a lane's own et=1 forces immediate
//     switch-away, even below switch_cycles).
// par_factor=2, rank=1, switch_cycles=[1,1,0,0] (plain round robin: switch
// after every qualifying message).
//
// Lane 0 submits: A(10, st=2, et=0), B(11, st=3, et=1 -- ends lane 0)
// Lane 1 submits: C(20, st=5, et=1 -- ends lane 1)
//
// Expected merge order given round-robin-by-count semantics:
//   1. current=0: A qualifies (st=2>=rank=1) and hits switch_cycles[0]=1,
//      so after forwarding A (st clipped to min(2,1)=1, et=0) the operator
//      must hand off to lane 1 (NOT stay on lane 0).
//   2. current=1: C carries et=1, ending lane 1 immediately regardless of
//      switch_cycles. Forwarded as (20, st=min(5,1)=1, et=0) since lane 0
//      has not ended yet -- only lane 1 has. Hands back to lane 0 (the
//      only remaining open lane).
//   3. current=0: B carries et=1, ending lane 0. Now every lane has ended,
//      so the merged output's et becomes 1: (11, st=min(3,1)=1, et=1).
module mkStepDeparallelizeTest (Test);
    Bit#(4) stage_position = 0;
    let sd <- mkStepDeparallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) in_fifos <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);

    for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
        rule send_in if (in_fifos[k].notEmpty);
            sd.recv[k].datain(in_fifos[k].first);
        endrule
        rule ack_in if (sd.recv[k].accept());
            in_fifos[k].deq();
        endrule
    end

    rule drain_output if (sd.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        sd.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOut(Data expect_d, StopToken expect_st, EndToken expect_et, String label);
        action
            if (!output_fifo.notEmpty) begin
                $display("ERROR: %s: expected an output message but none arrived", label);
                test_failure();
            end else begin
                let {d, st, et} = extractDSE(output_fifo.first);
                $display("StepDeparallelize out (%s): data=%s st=%0d et=%0d", label, fshow(d), st, et);
                if (d != expect_d) begin
                    $display("ERROR: %s: expected data=%s, got %s", label, fshow(expect_d), fshow(d));
                    test_failure();
                end
                if (st != expect_st) begin
                    $display("ERROR: %s: expected st=%0d, got %0d", label, expect_st, st);
                    test_failure();
                end
                if (et != expect_et) begin
                    $display("ERROR: %s: expected et=%0d, got %0d", label, expect_et, et);
                    test_failure();
                end
                output_fifo.deq();
            end
        endaction
    endfunction

    mkAutoFSM(seq
        action
            Vector#(NUM_PORTS, UInt#(8)) sc_init = replicate(0);
            sc_init[0] = 1; sc_init[1] = 1;
            let x <- sd.set_new_config(tagged Valid tagged Tag_StepDeparallelize StepDeparallelizeConfig {
                input_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Invalid, cons(tagged Invalid, nil)))),
                output_idx: 0,
                par_factor: 2,
                rank: 1,
                switch_cycles: sc_init
            });
        endaction
        action in_fifos[0].enq(mkMsg(tagged Tag_Tile 10, 2, 0)); endaction
        action in_fifos[0].enq(mkMsg(tagged Tag_Tile 11, 3, 1)); endaction
        action in_fifos[1].enq(mkMsg(tagged Tag_Tile 20, 5, 1)); endaction

        delay(10);
        checkOut(tagged Tag_Tile 10, 1, 0, "1: lane0 A, count-switch away");
        delay(5);
        checkOut(tagged Tag_Tile 20, 1, 0, "2: lane1 C, its own et forces handoff back to lane0");
        delay(5);
        checkOut(tagged Tag_Tile 11, 1, 1, "3: lane0 B, last lane to end -> merged et=1");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output message");
                test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule
