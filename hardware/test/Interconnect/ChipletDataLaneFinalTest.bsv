package ChipletDataLaneFinalTest;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import ChipletBandwidth::*;
import ChipletSystem::*;
import TestBase::*;

// This test deliberately instantiates the production mkChipletDataLane and
// mkChipletBandwidth modules.  The FIFO-backed endpoints are only traffic
// sources/sinks; there is no test reimplementation of the lane.
function SendCommit#(VCDataFlit) fifoSource(FIFOF#(VCDataFlit) fifo);
    return interface SendCommit;
        method VCDataFlit dataout() if (fifo.notEmpty);
            return fifo.first;
        endmethod
        method Action ack();
            fifo.deq;
        endmethod
    endinterface;
endfunction

function VCDataFlit numberedFlit(ChannelMessageBits payload);
    return VCFlit {
        vc: 0,
        source_port: 0,
        eject_port: 0,
        src_x: 0,
        src_y: 0,
        x: 1,
        y: 0,
        data: payload
    };
endfunction

// A deliberately parameterized expectation gives us a negative-control top
// without changing production source.  The negative top expects the first
// lane-0 payload to be off by one and must therefore fail in the order check.
module mkChipletDataLaneScenario#(Bool negativeControl)(Empty);
    Integer messagesPerLane = 12;

    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule

    FIFOF#(VCDataFlit) fwdSource0 <- mkSizedFIFOF(8);
    FIFOF#(VCDataFlit) fwdSource1 <- mkSizedFIFOF(8);
    FIFOF#(VCDataFlit) fwdSource2 <- mkSizedFIFOF(8);
    FIFOF#(VCDataFlit) revSource  <- mkSizedFIFOF(8);

    FIFOF#(VCDataFlit) fwdSink0 <- mkSizedFIFOF(2);
    FIFOF#(VCDataFlit) fwdSink1 <- mkSizedFIFOF(4);
    FIFOF#(VCDataFlit) fwdSink2 <- mkSizedFIFOF(4);
    FIFOF#(VCDataFlit) revSink  <- mkSizedFIFOF(4);

    Reg#(UInt#(16)) fwdSent0 <- mkReg(0);
    Reg#(UInt#(16)) fwdSent1 <- mkReg(0);
    Reg#(UInt#(16)) fwdSent2 <- mkReg(0);
    Reg#(UInt#(16)) revSent  <- mkReg(0);

    Reg#(UInt#(16)) fwdAccepted0 <- mkReg(0);
    Reg#(UInt#(16)) fwdAccepted1 <- mkReg(0);
    Reg#(UInt#(16)) fwdAccepted2 <- mkReg(0);
    Reg#(UInt#(16)) revAccepted  <- mkReg(0);

    Reg#(UInt#(16)) fwdDrained0 <- mkReg(0);
    Reg#(UInt#(16)) fwdDrained1 <- mkReg(0);
    Reg#(UInt#(16)) fwdDrained2 <- mkReg(0);
    Reg#(UInt#(16)) revDrained  <- mkReg(0);

    // Forward direction: egress can issue two grants/cycle, while ingress
    // admits only one grant every two cycles.  Three lanes share both.
    ChipletBandwidth#(3) fwdEgress <- mkChipletBandwidth(2, 1, False);
    ChipletBandwidth#(3) fwdIngress <- mkChipletBandwidth(1, 2, False);

    // Reverse direction is independent and asymmetric in the other sense:
    // its egress is the bottleneck, while ingress is deliberately faster.
    ChipletBandwidth#(1) revEgress <- mkChipletBandwidth(1, 3, False);
    ChipletBandwidth#(1) revIngress <- mkChipletBandwidth(2, 1, False);

    function ActionValue#(Bool) putFwd0(VCDataFlit flit);
        actionvalue
            fwdSink0.enq(flit);
            fwdAccepted0 <= fwdAccepted0 + 1;
            return True;
        endactionvalue
    endfunction
    function ActionValue#(Bool) putFwd1(VCDataFlit flit);
        actionvalue
            fwdSink1.enq(flit);
            fwdAccepted1 <= fwdAccepted1 + 1;
            return True;
        endactionvalue
    endfunction
    function ActionValue#(Bool) putFwd2(VCDataFlit flit);
        actionvalue
            fwdSink2.enq(flit);
            fwdAccepted2 <= fwdAccepted2 + 1;
            return True;
        endactionvalue
    endfunction
    function ActionValue#(Bool) putRev(VCDataFlit flit);
        actionvalue
            revSink.enq(flit);
            revAccepted <= revAccepted + 1;
            return True;
        endactionvalue
    endfunction

    // These are the production lanes under test.
    Empty fwdLane0 <- mkChipletDataLane(fifoSource(fwdSource0), putFwd0,
        fwdEgress.ports[0], fwdIngress.ports[0]);
    Empty fwdLane1 <- mkChipletDataLane(fifoSource(fwdSource1), putFwd1,
        fwdEgress.ports[1], fwdIngress.ports[1]);
    Empty fwdLane2 <- mkChipletDataLane(fifoSource(fwdSource2), putFwd2,
        fwdEgress.ports[2], fwdIngress.ports[2]);
    Empty revLane <- mkChipletDataLane(fifoSource(revSource), putRev,
        revEgress.ports[0], revIngress.ports[0]);

    // Dense demand on two forward lanes and on the reverse lane.
    rule feedFwd0 (fwdSent0 < fromInteger(messagesPerLane));
        ChannelMessageBits payload = zeroExtend(pack(fwdSent0)) + 100;
        fwdSource0.enq(numberedFlit(payload));
        fwdSent0 <= fwdSent0 + 1;
    endrule
    rule feedFwd1 (fwdSent1 < fromInteger(messagesPerLane));
        ChannelMessageBits payload = zeroExtend(pack(fwdSent1)) + 200;
        fwdSource1.enq(numberedFlit(payload));
        fwdSent1 <= fwdSent1 + 1;
    endrule
    rule feedRev (revSent < fromInteger(messagesPerLane));
        ChannelMessageBits payload = zeroExtend(pack(revSent)) + 900;
        revSource.enq(numberedFlit(payload));
        revSent <= revSent + 1;
    endrule

    // Port 2 is sparse rather than continuously demanding.  A stale or
    // demand-independent arbiter grant will be exposed by its exact payload
    // count/order and by the never-requested port check below.
    rule feedSparseFwd2 (fwdSent2 < fromInteger(messagesPerLane) && cycle % 4 == 0);
        ChannelMessageBits payload = zeroExtend(pack(fwdSent2)) + 300;
        fwdSource2.enq(numberedFlit(payload));
        fwdSent2 <= fwdSent2 + 1;
    endrule

    // Hold lane 0's two-entry destination full through cycle 35.  The lane's
    // put readiness must stop transfers without losing or duplicating its
    // staged flit.  Other forward lanes and the reverse direction keep moving.
    rule drainFwd0 (cycle >= 36);
        VCDataFlit flit = fwdSink0.first;
        fwdSink0.deq;
        ChannelMessageBits expected = zeroExtend(pack(fwdDrained0)) + 100;
        if (negativeControl && fwdDrained0 == 0) expected = expected + 1;
        if (flit.data != expected) begin
            $display("FAIL: forward lane 0 order expected=%0d actual=%0d",
                expected, flit.data);
            test_failure();
        end
        fwdDrained0 <= fwdDrained0 + 1;
    endrule
    rule drainFwd1;
        VCDataFlit flit = fwdSink1.first;
        fwdSink1.deq;
        ChannelMessageBits expected = zeroExtend(pack(fwdDrained1)) + 200;
        if (flit.data != expected) begin
            $display("FAIL: forward lane 1 order expected=%0d actual=%0d",
                expected, flit.data);
            test_failure();
        end
        fwdDrained1 <= fwdDrained1 + 1;
    endrule
    rule drainFwd2;
        VCDataFlit flit = fwdSink2.first;
        fwdSink2.deq;
        ChannelMessageBits expected = zeroExtend(pack(fwdDrained2)) + 300;
        if (flit.data != expected) begin
            $display("FAIL: forward lane 2 order expected=%0d actual=%0d",
                expected, flit.data);
            test_failure();
        end
        fwdDrained2 <= fwdDrained2 + 1;
    endrule
    rule drainRev;
        VCDataFlit flit = revSink.first;
        revSink.deq;
        ChannelMessageBits expected = zeroExtend(pack(revDrained)) + 900;
        if (flit.data != expected) begin
            $display("FAIL: reverse lane order expected=%0d actual=%0d",
                expected, flit.data);
            test_failure();
        end
        revDrained <= revDrained + 1;
    endrule

    // Focused direct checks cover the same production arbiter with exactly
    // three ports: zero grants, grants exceeding demand, and sparse demand.
    ChipletBandwidth#(3) zeroBudget <- mkChipletBandwidth(0, 1, False);
    ChipletBandwidth#(3) excessBudget <- mkChipletBandwidth(5, 1, False);
    ChipletBandwidth#(3) sparseBudget <- mkChipletBandwidth(1, 2, False);
    Reg#(UInt#(16)) sparseCount0 <- mkReg(0);
    Reg#(UInt#(16)) sparseCount2 <- mkReg(0);

    for (Integer i = 0; i < 3; i = i + 1) begin
        rule requestZero;
            zeroBudget.ports[i].request;
        endrule
        rule requestExcess;
            excessBudget.ports[i].request;
        endrule
        rule consumeExcess (excessBudget.ports[i].available);
            excessBudget.ports[i].take;
        endrule
    end

    rule rejectZeroGrant (zeroBudget.ports[0].available ||
                          zeroBudget.ports[1].available ||
                          zeroBudget.ports[2].available);
        $display("FAIL: zero-credit budget produced a grant");
        test_failure();
    endrule

    rule requireAllExcessGrants (cycle > 2);
        if (!(excessBudget.ports[0].available &&
              excessBudget.ports[1].available &&
              excessBudget.ports[2].available)) begin
            $display("FAIL: excess-credit budget did not grant all three demanded ports");
            test_failure();
        end
    endrule

    rule requestSparse0 (cycle >= 4 && cycle < 14);
        sparseBudget.ports[0].request;
    endrule
    rule consumeSparse0 (sparseBudget.ports[0].available);
        sparseBudget.ports[0].take;
        sparseCount0 <= sparseCount0 + 1;
    endrule
    rule requestSparse2 (cycle >= 24 && cycle < 34);
        sparseBudget.ports[2].request;
    endrule
    rule consumeSparse2 (sparseBudget.ports[2].available);
        sparseBudget.ports[2].take;
        sparseCount2 <= sparseCount2 + 1;
    endrule
    rule rejectUndemandedSparseGrant (sparseBudget.ports[1].available);
        $display("FAIL: sparse arbiter granted never-requested port 1");
        test_failure();
    endrule

    // The forward upper bound catches dropping/ignoring the slower ingress
    // budget.  The reverse upper bound independently catches dropping/ignoring
    // its slower egress budget.
    rule checkAsymmetricRates (cycle == 18);
        UInt#(16) totalForward = fwdAccepted0 + fwdAccepted1 + fwdAccepted2;
        if (totalForward == 0 || totalForward > 10) begin
            $display("FAIL: asymmetric forward budget count=%0d", totalForward);
            test_failure();
        end
        if (revAccepted == 0 || revAccepted > 7) begin
            $display("FAIL: asymmetric reverse budget count=%0d", revAccepted);
            test_failure();
        end
    endrule

    Reg#(UInt#(16)) stalledAccepted0 <- mkReg(0);
    Reg#(UInt#(16)) reverseAtStall <- mkReg(0);
    rule snapshotBackpressure (cycle == 20);
        if (fwdSink0.notFull) begin
            $display("FAIL: lane 0 sink did not become full for backpressure test");
            test_failure();
        end
        stalledAccepted0 <= fwdAccepted0;
        reverseAtStall <= revAccepted;
    endrule

    rule verifyBackpressureAndReverseProgress (cycle == 30);
        if (fwdSink0.notFull || fwdAccepted0 != stalledAccepted0) begin
            $display("FAIL: destination backpressure was not preserved accepted=%0d snapshot=%0d",
                fwdAccepted0, stalledAccepted0);
            test_failure();
        end
        if (revAccepted <= reverseAtStall) begin
            $display("FAIL: reverse direction did not progress independently count=%0d snapshot=%0d",
                revAccepted, reverseAtStall);
            test_failure();
        end
    endrule

    rule finish (fwdDrained0 == fromInteger(messagesPerLane) &&
                 fwdDrained1 == fromInteger(messagesPerLane) &&
                 fwdDrained2 == fromInteger(messagesPerLane) &&
                 revDrained == fromInteger(messagesPerLane));
        if (fwdAccepted0 != fromInteger(messagesPerLane) ||
            fwdAccepted1 != fromInteger(messagesPerLane) ||
            fwdAccepted2 != fromInteger(messagesPerLane) ||
            revAccepted != fromInteger(messagesPerLane) ||
            fwdSource0.notEmpty || fwdSource1.notEmpty ||
            fwdSource2.notEmpty || revSource.notEmpty ||
            fwdSink0.notEmpty || fwdSink1.notEmpty ||
            fwdSink2.notEmpty || revSink.notEmpty) begin
            $display("FAIL: loss/duplicate or residual traffic fwd=%0d,%0d,%0d rev=%0d",
                fwdAccepted0, fwdAccepted1, fwdAccepted2, revAccepted);
            test_failure();
        end
        if (sparseCount0 == 0 || sparseCount2 == 0) begin
            $display("FAIL: sparse demand made no progress counts=%0d,%0d",
                sparseCount0, sparseCount2);
            test_failure();
        end
        $display("PASS: production chiplet lanes preserve asymmetric budgets, backpressure, order, and bidirectional progress");
        test_success();
    endrule

    rule timeout (cycle == 300);
        $display("FAIL: timeout sent=%0d,%0d,%0d/%0d drained=%0d,%0d,%0d/%0d",
            fwdSent0, fwdSent1, fwdSent2, revSent,
            fwdDrained0, fwdDrained1, fwdDrained2, revDrained);
        test_failure();
    endrule
endmodule

(* synthesize *)
module mkChipletDataLaneFinalTest(Empty);
    Empty test <- mkChipletDataLaneScenario(False);
    return test;
endmodule

// Expected to exit nonzero with the lane-0 order assertion.  This demonstrates
// that the payload/order checker is live while using unchanged production RTL.
(* synthesize *)
module mkChipletDataLaneNegativeControlTest(Empty);
    Empty test <- mkChipletDataLaneScenario(True);
    return test;
endmodule

// Expected to emit mkChipletBandwidth's production validation diagnostic.
// Bluesim maps this direct $finish(1) to process exit zero on this setup, so
// callers must check the exact diagnostic rather than the exit status.
(* synthesize *)
module mkChipletBandwidthInvalidPeriodTest(Empty);
    ChipletBandwidth#(1) invalid <- mkChipletBandwidth(1, 0, False);
    Reg#(UInt#(8)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 8) begin
            $display("FAIL: zero-period budget did not reject invalid configuration");
            test_failure();
        end
    endrule
endmodule

endpackage
