package HybridPendingBanksProbe;
import HybridVCSetupPending::*;
import HybridVCAllocation::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;

function HybridConnectionKey pendingKey(UInt#(6) i);
    return HybridConnectionKey {
        source: Location {x: truncate(31 - i), y: 1}, source_port: 0,
        target: Location {x: 40, y: 2},
        target_port: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0},
        generation: 1
    };
endfunction

function HybridPending pendingEntry(UInt#(6) i);
    HybridCounter age = zeroExtend(i) + 100;
    HybridDirection incoming = HNorth;
    Bool armed = True;
    if (i == 0) age = 8;
    if (i == 16) age = 5;
    if (i == 17) begin age = 1; incoming = HWest; end
    if (i == 18) begin age = 0; armed = False; end
    if (i == 19) age = 8;
    HybridControl control = ?;
    control.age = age;
    return HybridPending {key: pendingKey(i), setup_id: 2, age: age,
        incoming: incoming, armed: armed, control: control};
endfunction

module mkHybridPendingBanksProbe(Empty);
    HybridSetupPending#(32) queue <- mkHybridSetupPending;
    Reg#(UInt#(6)) index <- mkReg(0);
    Reg#(Bool) overflow_requested <- mkReg(False);
    Reg#(UInt#(8)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 140) begin $display("FAIL pending banks timeout"); $finish(1); end
    endrule
    function Action check(Bool condition, String label);
        action
            if (!condition) begin $display("FAIL pending banks %s", label); $finish(1); end
        endaction
    endfunction
    Stmt test = seq
        check(!isValid(queue.eligible(15)), "empty candidate");
        while (index < 32) action
            queue.enq(pendingEntry(index));
            index <= index + 1;
        endaction
        action
            let overflow <- $test$plusargs("overflow");
            overflow_requested <= overflow;
        endaction
        if (overflow_requested) queue.enq(pendingEntry(32));
        check(isValid(queue.eligible(1)) &&
              fromMaybe(?, queue.eligible(1)).key == pendingKey(16),
              "global oldest skips blocked and unarmed across banks");
        action
            HybridPending duplicate = pendingEntry(16);
            duplicate.setup_id = 3;
            duplicate.age = 999;
            duplicate.control.age = 999;
            queue.enq(duplicate);
        endaction
        check(isValid(queue.eligible(1)) &&
              fromMaybe(?, queue.eligible(1)).key == pendingKey(16) &&
              fromMaybe(?, queue.eligible(1)).age == 5 &&
              fromMaybe(?, queue.eligible(1)).control.age == 5 &&
              fromMaybe(?, queue.eligible(1)).setup_id == 3,
              "full duplicate preserves bank and age but advances attempt");
        queue.remove(pendingKey(16), 2);
        queue.cancel_through(pendingKey(16), 2);
        check(isValid(queue.eligible(1)) &&
              fromMaybe(?, queue.eligible(1)).key == pendingKey(16),
              "stale remove and cancel preserve newer duplicate");
        queue.arm(pendingKey(18), 1);
        check(fromMaybe(?, queue.eligible(1)).key == pendingKey(16),
              "stale arm does not expose unarmed record");
        queue.arm(pendingKey(18), 2);
        check(fromMaybe(?, queue.eligible(1)).key == pendingKey(18),
              "qualified arm exposes global oldest");
        queue.remove(pendingKey(18), 2);
        action
            HybridPending next_generation = pendingEntry(18);
            next_generation.key.generation = 2;
            next_generation.armed = True;
            queue.enq(next_generation);
        endaction
        queue.cancel_through(pendingKey(18), 3);
        check(fromMaybe(?, queue.eligible(1)).key.generation == 2,
              "old generation cleanup cannot remove replacement");
        action
            HybridConnectionKey newer = pendingKey(18);
            newer.generation = 2;
            queue.remove(newer, 2);
        endaction
        check(fromMaybe(?, queue.eligible(1)).key == pendingKey(16),
              "remove reveals next cross-bank candidate");
        check(fromMaybe(?, queue.eligible(4)).key == pendingKey(17),
              "blocked resource becomes eligible");
        queue.remove(pendingKey(16), 3);
        check(fromMaybe(?, queue.eligible(1)).key == pendingKey(19),
              "equal-age lower key wins across banks");
        queue.remove(pendingKey(19), 2);
        check(fromMaybe(?, queue.eligible(1)).key == pendingKey(0),
              "other bank wins after qualified removal");
        index <= 0;
        while (index < 32) action
            queue.cancel_through(pendingKey(index), 3);
            index <= index + 1;
        endaction
        check(!isValid(queue.eligible(15)), "drained all records");
        action $display("PASS hybrid pending banked full-capacity ordering and cleanup"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule

module mkHybridPendingFallbackProbe(Empty);
    HybridSetupPending#(17) queue <- mkHybridSetupPending;
    Reg#(UInt#(6)) index <- mkReg(0);
    Reg#(Bool) overflow_requested <- mkReg(False);
    Reg#(UInt#(8)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 80) begin $display("FAIL pending fallback timeout"); $finish(1); end
    endrule
    Stmt test = seq
        while (index < 17) action
            queue.enq(pendingEntry(index));
            index <= index + 1;
        endaction
        action
            let overflow <- $test$plusargs("overflow");
            overflow_requested <= overflow;
        endaction
        if (overflow_requested) queue.enq(pendingEntry(17));
        action
            if (!isValid(queue.eligible(1))) begin
                $display("FAIL pending fallback lost eligible record"); $finish(1);
            end
        endaction
        action $display("PASS hybrid pending exact 17-entry flat fallback"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
