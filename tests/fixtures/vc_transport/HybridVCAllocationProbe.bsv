package HybridVCAllocationProbe;
import HybridVCAllocation::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;

function HybridConnectionKey key(PortID port);
    return HybridConnectionKey {
        source: Location {x: 1, y: 1}, source_port: port,
        target: Location {x: 2, y: 2},
        target_port: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0},
        generation: 1
    };
endfunction

module mkHybridVCAllocationProbe(Empty);
    HybridAllocationBank#(1) bank <- mkHybridAllocationBank;
    HybridAllocationBank#(3) max_bank <- mkHybridAllocationBank;
    HybridPendingQueue#(4) pending <- mkHybridPendingQueue;
    Reg#(HybridCounter) old_epoch <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 200) begin $display("FAIL allocation timeout"); $finish(1); end
    endrule
    function Action check(Bool condition, String message);
        action
            if (!condition) begin $display("FAIL %s", message); $finish(1); end
        endaction
    endfunction
    Stmt test = seq
        action
            let g <- bank.reserve(key(3), 1);
            check(isValid(g), "first private allocation failed");
            old_epoch <= fromMaybe(?, g).allocation_epoch;
        endaction
        action
            let g <- bank.reserve(key(2), 1);
            check(!isValid(g), "double private ownership");
        endaction
        action
            let g <- bank.reserve(key(3), 1);
            check(isValid(g) && fromMaybe(?, g).allocation_epoch == old_epoch,
                  "duplicate setup allocated twice");
        endaction
        bank.commit(key(3), 1, 2, 9);
        action
            let b = bank.binding(0);
            check(isValid(b) && fromMaybe(?, b).owner.source_port == 3 &&
                  fromMaybe(?, b).next_vc == 2, "wrong installed VC mapping");
        endaction
        bank.rollback(key(3), 1);
        check(isValid(bank.binding(0)), "rollback freed committed path");
        bank.free_vc(key(3), old_epoch, True);
        check(!isValid(bank.binding(0)), "close did not free allocation");
        action
            let g <- bank.reserve(key(2), 2);
            check(isValid(g) && fromMaybe(?, g).allocation_epoch > old_epoch,
                  "allocation epoch reused");
        endaction
        bank.commit(key(2), 2, 0, 10);
        bank.free_vc(key(3), old_epoch, True);
        check(isValid(bank.binding(0)), "stale release freed new owner");
        pending.enq(HybridPending {key: key(1), setup_id: 1, age: 20, incoming: HWest, armed: True, control: ?});
        pending.enq(HybridPending {key: key(2), setup_id: 1, age: 10, incoming: HWest, armed: True, control: ?});
        pending.enq(HybridPending {key: key(1), setup_id: 1, age: 20, incoming: HWest, armed: True, control: ?});
        action
            check(pending.count == 2, "duplicate pending record");
            let request <- pending.oldest;
            check(request.key == key(2), "local oldest-first violated");
        endaction
        pending.cancel(key(1));
        check(pending.count == 0, "cancel left pending waiter");
        pending.enq(HybridPending {key: key(0), setup_id: 2, age: 1, incoming: HWest, armed: True, control: ?});
        pending.enq(HybridPending {key: key(1), setup_id: 2, age: 2, incoming: HNorth, armed: True, control: ?});
        pending.enq(HybridPending {key: key(2), setup_id: 2, age: 0, incoming: HNorth, armed: False, control: ?});
        action
            let e = pending.eligible(1);
            check(isValid(e) && fromMaybe(?, e).key == key(1),
                  "unavailable or unarmed older waiter blocked eligible bank");
        endaction
        pending.arm(key(2), 1);
        check(fromMaybe(?, pending.eligible(1)).key == key(1), "old attempt armed a newer waiter");
        pending.cancel_through(key(2), 1);
        check(pending.count == 3, "old cleanup cancelled newer waiter");
        pending.arm(key(2), 2);
        check(fromMaybe(?, pending.eligible(1)).key == key(2), "arming missed already-free bank");
        pending.remove(key(2), 1);
        check(pending.count == 3, "old retry pop removed newer waiter");
        pending.remove(key(2), 2);
        pending.cancel(key(0));
        pending.cancel(key(1));
        check(pending.count == 0, "qualified queue cleanup leaked entry");
        action
            let g <- max_bank.reserve(key(0), 1);
            check(isValid(g) && fromMaybe(?, g).vc == 0,
                  "first maximum-bank VC was not private VC 0");
        endaction
        action
            let g <- max_bank.reserve(key(1), 1);
            check(isValid(g) && fromMaybe(?, g).vc == 1,
                  "second maximum-bank VC was not private VC 1");
        endaction
        action
            let g <- max_bank.reserve(key(2), 1);
            check(isValid(g) && fromMaybe(?, g).vc == 2,
                  "third maximum-bank VC was not private VC 2");
        endaction
        action
            let g <- max_bank.reserve(key(3), 1);
            check(!isValid(g), "maximum private bank allocated fallback VC");
        endaction
        action $display("PASS hybrid allocation ownership and local queue"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
