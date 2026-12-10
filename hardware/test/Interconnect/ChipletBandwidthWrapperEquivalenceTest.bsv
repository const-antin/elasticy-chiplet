package ChipletBandwidthWrapperEquivalenceTest;

import Vector::*;
import ChipletBandwidth::*;
import SynthChipletBandwidth::*;
import TestBase::*;

function Bool demanded(Integer port, UInt#(16) cycle);
    Bool denseP1 = cycle >= 6 && cycle <= 12 && port < 8;
    Bool held = cycle >= 14 && cycle <= 16 && port == 9;
    Bool fractional = (port == 0 && cycle >= 25 && cycle <= 27) ||
                      (port == 4 && cycle >= 30 && cycle <= 32) ||
                      (port == 12 && cycle >= 35 && cycle <= 37);
    Bool excess = cycle >= 41 && cycle <= 47;
    return denseP1 || held || fractional || excess;
endfunction

function Bool consumed(Integer port, UInt#(16) cycle);
    Bool denseP1 = cycle >= 6 && cycle <= 12 && port < 8;
    Bool releaseHeld = cycle == 19 && port == 9;
    Bool fractional = cycle >= 25 && cycle <= 39;
    Bool excess = cycle >= 42 && cycle <= 48;
    return denseP1 || releaseHeld || fractional || excess;
endfunction

// The negative-control path compares against a one-cycle delayed view of the
// wrapper.  It models exactly the forbidden extra boundary register/latency;
// the first availability transition must trip the per-cycle comparator.
module mkChipletBandwidthWrapperScenario#(Bool negativeControl)(Empty);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(32)) credits <- mkReg(0);
    Reg#(UInt#(32)) period <- mkReg(1);
    Reg#(Bool) bypass <- mkReg(False);

    ChipletBandwidth#(CHIPLET_BW_PORTS) inlineBudget <-
        mkChipletBandwidth(credits, period, bypass);
    ChipletSideBandwidth wrapped <- mkChipletSideBandwidth;

    Vector#(CHIPLET_BW_PORTS, Reg#(Bool)) priorWrapped <- replicateM(mkReg(False));
    Vector#(CHIPLET_BW_PORTS, Reg#(UInt#(16))) inlineTransfers <- replicateM(mkReg(0));
    Vector#(CHIPLET_BW_PORTS, Reg#(UInt#(16))) wrappedTransfers <- replicateM(mkReg(0));
    Reg#(UInt#(8)) p1MultiGrantCycles <- mkReg(0);
    Reg#(Bool) sawHeldGrant <- mkReg(False);
    Reg#(Bool) sawFractionalGrant <- mkReg(False);
    Reg#(Bool) sawFractionalGap <- mkReg(False);
    Reg#(Bool) sawExcessAllPorts <- mkReg(False);
    Reg#(Bool) sawExcessAllPortsPrevious <- mkReg(False);
    Reg#(Bool) sawSameCycleRefill <- mkReg(False);
    Reg#(Bool) sawBypassAllPorts <- mkReg(False);

    rule tick;
        cycle <= cycle + 1;
    endrule

    // These are the same value arguments used by the system: safe startup
    // (0,1,False), followed by loaded runtime settings without configuration
    // registers inside either budget implementation.
    rule configure;
        if (cycle == 5) begin
            credits <= 3;
            period <= 1;
            bypass <= False;
        end
        else if (cycle == 13) begin
            credits <= 1;
            period <= 1;
            bypass <= False;
        end
        else if (cycle == 20) begin
            credits <= 0;
            period <= 1;
            bypass <= False;
        end
        else if (cycle == 24) begin
            credits <= 2;
            period <= 3;
            bypass <= False;
        end
        else if (cycle == 40) begin
            credits <= 20;
            period <= 1;
            bypass <= False;
        end
        else if (cycle == 49) begin
            credits <= 0;
            period <= 7;
            bypass <= True;
        end
    endrule

    rule driveWrappedSettings;
        wrapped.drive_settings(credits, period, bypass);
    endrule

    for (Integer i = 0; i < valueOf(CHIPLET_BW_PORTS); i = i + 1) begin
        rule requestBoth (demanded(i, cycle));
            inlineBudget.ports[i].request;
            wrapped.budget.ports[i].request;
        endrule

        // Keep consumers independently guarded.  A mismatch cannot suppress
        // every take and accidentally make the two aggregate counts agree.
        rule takeInline (consumed(i, cycle) && inlineBudget.ports[i].available);
            inlineBudget.ports[i].take;
            inlineTransfers[i] <= inlineTransfers[i] + 1;
        endrule
        rule takeWrapped (consumed(i, cycle) && wrapped.budget.ports[i].available);
            wrapped.budget.ports[i].take;
            wrappedTransfers[i] <= wrappedTransfers[i] + 1;
        endrule
    end

    rule compareEveryPort;
        UInt#(8) availableCount = 0;
        for (Integer i = 0; i < valueOf(CHIPLET_BW_PORTS); i = i + 1) begin
            Bool observedWrapped = negativeControl && cycle > 0
                ? priorWrapped[i] : wrapped.budget.ports[i].available;
            if (inlineBudget.ports[i].available != observedWrapped) begin
                $display("FAIL: wrapper availability mismatch cycle=%0d port=%0d inline=%0d wrapped=%0d",
                    cycle, i, inlineBudget.ports[i].available, observedWrapped);
                test_failure();
            end
            priorWrapped[i] <= wrapped.budget.ports[i].available;
            if (inlineBudget.ports[i].available) availableCount = availableCount + 1;
        end

        if (cycle <= 5 && availableCount != 0) begin
            $display("FAIL: startup C=0 granted %0d ports at cycle %0d", availableCount, cycle);
            test_failure();
        end
        if (cycle >= 7 && cycle <= 12 && availableCount >= 2)
            p1MultiGrantCycles <= p1MultiGrantCycles + 1;
        if (cycle == 18 && inlineBudget.ports[9].available)
            sawHeldGrant <= True;
        if (cycle >= 26 && cycle <= 39) begin
            if (availableCount == 0) sawFractionalGap <= True;
            else sawFractionalGrant <= True;
        end
        if (cycle >= 43 && cycle <= 47) begin
            Bool allPorts = availableCount == fromInteger(valueOf(CHIPLET_BW_PORTS));
            if (allPorts) sawExcessAllPorts <= True;
            if (allPorts && sawExcessAllPortsPrevious) sawSameCycleRefill <= True;
            sawExcessAllPortsPrevious <= allPorts;
        end
        if (cycle == 52 && availableCount == fromInteger(valueOf(CHIPLET_BW_PORTS)))
            sawBypassAllPorts <= True;
    endrule

    rule finish (cycle == 60);
        for (Integer i = 0; i < valueOf(CHIPLET_BW_PORTS); i = i + 1)
            if (inlineTransfers[i] != wrappedTransfers[i]) begin
                $display("FAIL: wrapper transfer mismatch port=%0d inline=%0d wrapped=%0d",
                    i, inlineTransfers[i], wrappedTransfers[i]);
                test_failure();
            end
        if (p1MultiGrantCycles < 4 || !sawHeldGrant ||
            !sawFractionalGrant || !sawFractionalGap ||
            !sawExcessAllPorts || !sawSameCycleRefill || !sawBypassAllPorts) begin
            $display("FAIL: incomplete coverage p1=%0d held=%0d fractional=%0d/%0d excess=%0d refill=%0d bypass=%0d",
                p1MultiGrantCycles, sawHeldGrant, sawFractionalGrant,
                sawFractionalGap, sawExcessAllPorts, sawSameCycleRefill,
                sawBypassAllPorts);
            test_failure();
        end
        $display("PASS: inline n16 and synthesized side budget are cycle-equivalent");
        test_success();
    endrule
endmodule

(* synthesize *)
module mkChipletBandwidthWrapperEquivalenceTest(Empty);
    Empty test <- mkChipletBandwidthWrapperScenario(False);
    return test;
endmodule

(* synthesize *)
module mkChipletBandwidthWrapperLatencyNegativeTest(Empty);
    Empty test <- mkChipletBandwidthWrapperScenario(True);
    return test;
endmodule

(* synthesize *)
module mkChipletBandwidthWrapperInvalidPeriodTest(Empty);
    ChipletSideBandwidth invalid <- mkChipletSideBandwidth;
    Reg#(UInt#(8)) cycle <- mkReg(0);
    rule driveInvalidSettings;
        invalid.drive_settings(1, 0, False);
    endrule
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 8) begin
            $display("FAIL: zero-period wrapper did not reach production validation");
            test_failure();
        end
    endrule
endmodule

endpackage
