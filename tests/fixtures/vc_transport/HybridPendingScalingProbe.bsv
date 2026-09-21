package HybridPendingScalingProbe;
import HybridVCAllocation::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;

function HybridConnectionKey probeKey(Integer i);
    return HybridConnectionKey {
        source: Location {x: i == 4 ? 2 : 1, y: 1},
        source_port: fromInteger(i % 4),
        target: Location {x: 3, y: 3},
        target_port: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0},
        generation: 1
    };
endfunction

function HybridPending probeEntry(Integer i, HybridCounter age, HybridDirection incoming,
                                  Bool armed);
    return HybridPending {key: probeKey(i), setup_id: 2, age: age,
        incoming: incoming, armed: armed, control: ?};
endfunction

module mkHybridPendingBehaviorProbe(Empty);
    HybridPendingQueue#(5) queue <- mkHybridPendingQueue;
    Reg#(Bit#(4)) available <- mkReg(0);
    Reg#(UInt#(8)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 100) begin $display("FAIL pending behavior timeout"); $finish(1); end
    endrule
    function Action check(Bool condition, String label);
        action
            if (!condition) begin $display("FAIL pending %s", label); $finish(1); end
        endaction
    endfunction
    Stmt test = seq
        check(!isValid(queue.eligible(15)) && queue.count == 0, "empty eligible");
        queue.enq(probeEntry(2, 1, HNorth, False));
        queue.enq(probeEntry(3, 2, HWest, True));
        queue.enq(probeEntry(1, 2, HNorth, True));
        queue.enq(probeEntry(0, 2, HNorth, True));
        queue.enq(probeEntry(4, 2, HEast, True));
        available <= 1;
        check(queue.count == 5 && isValid(queue.eligible(available)) &&
              fromMaybe(?, queue.eligible(available)).key == probeKey(0),
              "unarmed older and equal-age lower-key priority");
        check(queue.count == 5 &&
              fromMaybe(?, queue.eligible(available)).key == probeKey(0),
              "eligible must be non-destructive");
        available <= 4;
        check(fromMaybe(?, queue.eligible(available)).key == probeKey(3),
              "blocked older skipped for west");
        available <= 8;
        check(fromMaybe(?, queue.eligible(available)).key == probeKey(4),
              "odd-capacity last leaf");
        available <= 0;
        check(!isValid(queue.eligible(available)), "no local resource available");
        queue.arm(probeKey(2), 1);
        check(fromMaybe(?, queue.eligible(1)).key == probeKey(0),
              "stale attempt did not arm");
        queue.arm(probeKey(2), 2);
        check(fromMaybe(?, queue.eligible(1)).key == probeKey(2),
              "armed older wins");
        queue.remove(probeKey(2), 1);
        check(queue.count == 5 && fromMaybe(?, queue.eligible(1)).key == probeKey(2),
              "stale attempt did not remove");
        queue.remove(probeKey(2), 2);
        check(queue.count == 4 && fromMaybe(?, queue.eligible(1)).key == probeKey(0),
              "qualified removal");
        action
            let p <- queue.oldest;
            check(p.key == probeKey(0), "oldest equal-age lower-key priority");
        endaction
        check(queue.count == 3 && fromMaybe(?, queue.eligible(1)).key == probeKey(1),
              "oldest removes exactly one");
        queue.enq(probeEntry(0, 0, HNorth, True));
        check(queue.count == 4 && fromMaybe(?, queue.eligible(1)).key == probeKey(0),
              "hole reuse and younger age");
        queue.cancel_through(probeKey(3), 1);
        check(queue.count == 4, "old cancel did not remove newer attempt");
        queue.cancel_through(probeKey(3), 2);
        check(queue.count == 3, "qualified cancel through");
        action $display("PASS hybrid pending balanced-selection behavior"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
