package HybridVCSetupProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCSetup::*;

function HybridControl request(Integer src, Integer dst, PortID port, HybridCounter gen);
    return HybridControl { tag: HSetup,
        key: HybridConnectionKey { source: Location {x: fromInteger(src), y: 0}, source_port: port,
            target: Location {x: fromInteger(dst), y: 0},
            target_port: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0}, generation: gen },
        setup_id: 1, age: gen, mode_epoch: 0, count: 0, vc: 0, allocation_epoch: 0,
        target: Location {x: fromInteger(src), y: 0}, waiter: Location {x: 0, y: 0},
        request_ctr: 9, private_possible: True, upgrade: False, reverse_path: False };
endfunction

function HybridControl cancellation(HybridControl c);
    c.tag = HCancel;
    return c;
endfunction

function HybridControl arming(HybridControl c, Integer blocker);
    c.tag = HArm;
    c.waiter = Location {x: fromInteger(blocker), y: 0};
    return c;
endfunction

module mkHybridVCSetupProbe(Empty);
    Vector#(4, HybridSetupNode#(8)) nodes;
    for (Integer n = 0; n < 4; n = n + 1)
        nodes[n] <- mkHybridVCSetupSynthProbe(Location {x: fromInteger(n), y: 0});
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(Bool) acknowledge <- mkReg(False);
    Vector#(4, Reg#(UInt#(8))) installed <- replicateM(mkReg(0));
    Vector#(4, Reg#(HybridBindingUpdate)) last_binding <- replicateM(mkRegU);
    Reg#(HybridControl) last_event <- mkRegU;
    Reg#(Bool) deliver_retry <- mkReg(True);
    Reg#(Bool) track_order <- mkReg(False);
    Reg#(Bit#(6)) retry_order <- mkReg(0);
    for (Integer n = 0; n < 4; n = n + 1) begin
        rule apply_binding (acknowledge);
            let b = nodes[n].binding_update.dataout;
            installed[n] <= installed[n] + (isValid(b.binding) ? 1 : 0);
            last_binding[n] <= b;
            nodes[n].binding_update.ack;
        endrule
        for (Integer cls = 0; cls < 3; cls = cls + 1)
            for (Integer dst = 0; dst < 4; dst = dst + 1)
                rule deliver (nodes[n].network_out[cls].first.target.x == fromInteger(dst) &&
                              (deliver_retry || nodes[n].network_out[cls].first.tag != HRetry));
                    nodes[dst].network_in[cls].enq(nodes[n].network_out[cls].first);
                    nodes[n].network_out[cls].deq;
                    if (n == 1 && cls == 2 && dst == 0 && track_order &&
                        nodes[n].network_out[cls].first.tag == HRetry)
                        retry_order <= (retry_order << 2) | zeroExtend(pack(nodes[n].network_out[cls].first.key.source_port));
                endrule
    end
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 10000) begin $display("FAIL setup timeout"); $finish(1); end
    endrule
    function Action check(Bool condition, String message);
        action if (!condition) begin $display("FAIL %s", message); $finish(1); end endaction
    endfunction
    function Stmt exchange(Integer n, Integer p, HybridControl c, HybridControlTag expected);
        return seq
            nodes[n].source_commands[p].enq(c);
            action
                let e = nodes[n].source_events[p].first;
                check(e.tag == expected && e.key == c.key && e.setup_id == c.setup_id,
                      "wrong setup/cleanup completion");
                last_event <= e;
                nodes[n].source_events[p].deq;
            endaction
        endseq;
    endfunction
    function Stmt fill(Integer bank, Integer generation);
        return seq
            exchange(bank - 1, 0, request(bank - 1, bank, 0, fromInteger(generation)), HCommit);
            exchange(bank - 1, 1, request(bank - 1, bank, 1, fromInteger(generation)), HCommit);
            exchange(bank - 1, 2, request(bank - 1, bank, 2, fromInteger(generation)), HCommit);
        endseq;
    endfunction
    function Stmt emptyBank(Integer bank, Integer generation);
        return seq
            exchange(bank - 1, 0, cancellation(request(bank - 1, bank, 0, fromInteger(generation))), HCancelAck);
            exchange(bank - 1, 1, cancellation(request(bank - 1, bank, 1, fromInteger(generation))), HCancelAck);
            exchange(bank - 1, 2, cancellation(request(bank - 1, bank, 2, fromInteger(generation))), HCancelAck);
        endseq;
    endfunction
    function Stmt failAt(Integer bank, Integer generation);
        return seq
            fill(bank, generation);
            exchange(0, 3, request(0, 3, 3, fromInteger(generation + 1)), HFallback);
            check(last_event.waiter.x == fromInteger(bank), "wrong blocking bank");
            nodes[0].source_commands[3].enq(arming(request(0, 3, 3, fromInteger(generation + 1)), bank));
            delay(20);
            check(!nodes[0].source_events[3].notEmpty, "prefix rollback self-triggered retry");
            exchange(0, 3, cancellation(request(0, 3, 3, fromInteger(generation + 1))), HCancelAck);
            emptyBank(bank, generation);
            nodes[0].source_commands[3].enq(arming(request(0, 3, 3, fromInteger(generation + 1)), bank));
            delay(20);
            check(!nodes[0].source_events[3].notEmpty, "late cancelled arm recreated waiter");
            exchange(0, 3, request(0, 3, 3, fromInteger(generation + 2)), HCommit);
            check(last_event.vc == 0, "tentative prefix leaked after rollback");
            exchange(0, 3, cancellation(request(0, 3, 3, fromInteger(generation + 2))), HCancelAck);
        endseq;
    endfunction
    Stmt test = seq
        nodes[0].source_commands[0].enq(request(0, 3, 0, 1));
        delay(30);
        check(!nodes[0].source_events[0].notEmpty, "source committed before mapping acknowledgement");
        acknowledge <= True;
        action
            let e = nodes[0].source_events[0].first;
            check(e.tag == HCommit && e.vc == 0 && e.allocation_epoch == 1 && e.request_ctr == 9,
                  "wrong first-hop result");
            check(installed[1] == 1 && installed[2] == 1 && installed[3] == 1,
                  "source observed incomplete reverse commit");
            nodes[0].source_events[0].deq;
        endaction
        exchange(0, 0, cancellation(request(0, 3, 0, 1)), HCancelAck);
        exchange(0, 0, request(0, 0, 0, 2), HCommit);
        check(last_event.allocation_epoch == 0, "zero-hop setup reserved transit bank");

        // Reserve different numbers of banks at consecutive hops, then verify
        // the actual updates map VC 0 -> 1 -> 2, not a global path VC number.
        exchange(1, 1, request(1, 2, 1, 10), HCommit);
        exchange(2, 1, request(2, 3, 1, 11), HCommit);
        exchange(2, 2, request(2, 3, 2, 12), HCommit);
        exchange(0, 0, request(0, 3, 0, 20), HCommit);
        check(last_event.vc == 0 && last_binding[1].vc == 0 &&
              fromMaybe(?, last_binding[1].binding).next_vc == 1 &&
              last_binding[2].vc == 1 && fromMaybe(?, last_binding[2].binding).next_vc == 2 &&
              last_binding[3].vc == 2, "per-hop VC remapping lost");
        exchange(0, 0, cancellation(request(0, 3, 0, 20)), HCancelAck);
        check(!isValid(last_binding[1].binding) && !isValid(last_binding[2].binding) &&
              !isValid(last_binding[3].binding), "cleanup acknowledged before unbind");
        exchange(1, 1, cancellation(request(1, 2, 1, 10)), HCancelAck);
        exchange(2, 1, cancellation(request(2, 3, 1, 11)), HCancelAck);
        exchange(2, 2, cancellation(request(2, 3, 2, 12)), HCancelAck);

        failAt(1, 30);
        failAt(2, 40);
        failAt(3, 50);

        // Free-before-arm must be noticed by level-sensitive availability.
        fill(2, 60);
        exchange(0, 3, request(0, 3, 3, 61), HFallback);
        exchange(1, 0, cancellation(request(1, 2, 0, 60)), HCancelAck);
        delay(15);
        check(!nodes[0].source_events[3].notEmpty, "unarmed waiter woke");
        nodes[0].source_commands[3].enq(arming(request(0, 3, 3, 61), 2));
        action
            let e = nodes[0].source_events[3].first;
            check(e.tag == HRetry && e.age == 61 && e.setup_id == 1 && e.waiter.x == 2,
                  "free-before-arm lost wake or original identity");
            nodes[0].source_events[3].deq;
        endaction
        delay(15);
        check(!nodes[0].source_events[3].notEmpty, "retry entry was not popped");

        // The internal attempt moves to a later blocking bank with age intact.
        fill(3, 70);
        action
            let c = request(0, 3, 3, 61);
            c.setup_id = 2;
            c.upgrade = True;
            nodes[0].source_commands[3].enq(c);
        endaction
        action
            let e = nodes[0].source_events[3].first;
            check(e.tag == HFallback && e.waiter.x == 3 && e.age == 61 && e.setup_id == 2 && e.upgrade,
                  "retry did not move blocker preserving age");
            nodes[0].source_events[3].deq;
        endaction
        // Old attempt cleanup and arm cannot remove or arm attempt two.
        exchange(0, 3, cancellation(request(0, 3, 3, 61)), HCancelAck);
        nodes[0].source_commands[3].enq(arming(request(0, 3, 3, 61), 3));
        emptyBank(3, 70);
        delay(20);
        check(!nodes[0].source_events[3].notEmpty, "old arm armed new attempt");
        deliver_retry <= False;
        action
            let c = arming(request(0, 3, 3, 61), 3);
            c.setup_id = 2;
            nodes[0].source_commands[3].enq(c);
        endaction
        delay(20);
        action
            let c = cancellation(request(0, 3, 3, 61));
            c.setup_id = 2;
            nodes[0].source_commands[3].enq(c);
        endaction
        action
            check(nodes[0].source_events[3].first.tag == HCancelAck, "delayed retry blocked route cleanup");
            nodes[0].source_events[3].deq;
        endaction
        deliver_retry <= True;
        action
            let e = nodes[0].source_events[3].first;
            check(e.tag == HRetry && e.setup_id == 2 && e.age == 61,
                  "delayed retry lost generation/attempt identity");
            nodes[0].source_events[3].deq;
        endaction
        exchange(1, 1, cancellation(request(1, 2, 1, 60)), HCancelAck);
        exchange(1, 2, cancellation(request(1, 2, 2, 60)), HCancelAck);
        // Oldest age wins; equal ages use full source identity even when
        // insertion order is reversed. All retry records are popped once.
        fill(1, 75);
        exchange(0, 3, request(0, 3, 3, 91), HFallback);
        exchange(0, 2, request(0, 3, 2, 90), HFallback);
        exchange(0, 1, request(0, 3, 1, 90), HFallback);
        nodes[0].source_commands[3].enq(arming(request(0, 3, 3, 91), 1));
        nodes[0].source_commands[2].enq(arming(request(0, 3, 2, 90), 1));
        nodes[0].source_commands[1].enq(arming(request(0, 3, 1, 90), 1));
        delay(20);
        track_order <= True;
        exchange(0, 0, cancellation(request(0, 1, 0, 75)), HCancelAck);
        delay(30);
        check(retry_order == 27, "oldest armed waiter or full-identity tie order violated");
        track_order <= False;
        action
            check(nodes[0].source_events[1].first.tag == HRetry, "missing first retry");
            check(nodes[0].source_events[2].first.tag == HRetry, "missing second retry");
            check(nodes[0].source_events[3].first.tag == HRetry, "missing third retry");
            nodes[0].source_events[1].deq;
            nodes[0].source_events[2].deq;
            nodes[0].source_events[3].deq;
        endaction
        exchange(0, 1, cancellation(request(0, 1, 1, 75)), HCancelAck);
        exchange(0, 2, cancellation(request(0, 1, 2, 75)), HCancelAck);
        fill(1, 80);
        emptyBank(1, 80);
        fill(2, 81);
        emptyBank(2, 81);
        fill(3, 82);
        emptyBank(3, 82);
        delay(30);
        check(!nodes[0].source_events[3].notEmpty, "leaked waiter caused retry storm");
        action $display("PASS hybrid setup acknowledged commit, rollback, arm, retry migration, stale cleanup and drain cleanup"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule

// Direct bounded-port harness: congested forward cleanup must not capture
// the reverse class's acknowledged metadata continuation storage.
module mkHybridVCSetupClassProbe(Empty);
    HybridSetupNode#(4) node <- mkHybridSetupNode(Location {x: 1, y: 0});
    Reg#(UInt#(16)) cycles <- mkReg(0);
    Reg#(Bool) drain_forward <- mkReg(True);
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 300) begin $display("FAIL control class continuation timeout"); $finish(1); end
    endrule
    rule apply_binding;
        let b = node.binding_update.dataout;
        node.binding_update.ack;
    endrule
    rule forward (drain_forward);
        node.network_out[0].deq;
    endrule
    Stmt test = seq
        node.network_in[0].enq(request(0, 2, 0, 100));
        node.network_in[0].enq(request(0, 2, 1, 100));
        node.network_in[0].enq(request(0, 2, 2, 100));
        node.network_in[0].enq(request(2, 0, 0, 101));
        delay(15);
        drain_forward <= False;
        node.network_in[0].enq(cancellation(request(0, 2, 0, 100)));
        node.network_in[0].enq(cancellation(request(0, 2, 1, 100)));
        node.network_in[0].enq(cancellation(request(0, 2, 2, 100)));
        delay(20);
        action
            let c = request(2, 0, 0, 101);
            c.tag = HCommit;
            c.vc = 2;
            c.allocation_epoch = 7;
            node.network_in[1].enq(c);
        endaction
        action
            let c = node.network_out[1].first;
            if (c.tag != HCommit || c.key.generation != 101 || c.vc != 0) begin
                $display("FAIL reverse continuation corrupted under forward congestion"); $finish(1);
            end
            node.network_out[1].deq;
        endaction
        action $display("PASS hybrid setup independent acknowledged control continuations"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule
// Reproduce the bounded reverse self-loop: one held transit continuation,
// two terminal self-commits in reverse input, and two more in reverse output.
// Independent timed release avoids making the test's producer wait for the
// very acknowledgement that the implementation needs to accept more setup.
(* synthesize *)
module mkHybridVCSetupSynthProbe#(Location here)(HybridSetupNode#(8));
    let node <- mkHybridSetupNode(here);
    return node;
endmodule

module mkHybridVCSetupDestinationCongestionProbe(Empty);
    Location here = Location {x: 1, y: 0};
    HybridSetupNode#(8) node <- mkHybridVCSetupSynthProbe(here);
    Reg#(UInt#(16)) cycles <- mkReg(0);
    Reg#(Bool) start_terminals <- mkReg(False);
    Reg#(UInt#(3)) injected <- mkReg(0);
    Reg#(UInt#(3)) completed <- mkReg(0);
    Reg#(Bit#(5)) acknowledged <- mkReg(0);
    Reg#(Bit#(5)) returned <- mkReg(0);
    Reg#(UInt#(3)) self_delivered <- mkReg(0);

    rule tick;
        cycles <= cycles + 1;
    endrule
    rule timeout (cycles == 250);
        $display("FAIL destination reverse congestion timeout completed=%0d acknowledged=%b self_delivered=%0d",
                 completed, acknowledged, self_delivered);
        $finish(1);
    endrule
    rule discard_forward;
        node.network_out[0].deq;
    endrule
    rule inject_terminals (start_terminals && injected < 4);
        HybridControl c = request(0, 1, 1, 201);
        case (injected)
            1: c = request(0, 1, 2, 202);
            2: c = request(2, 1, 1, 203);
            3: c = request(2, 1, 2, 204);
        endcase
        node.network_in[0].enq(c);
        injected <= injected + 1;
    endrule
    rule local_loop (node.network_out[1].first.target == here);
        node.network_in[1].enq(node.network_out[1].first);
        node.network_out[1].deq;
        self_delivered <= self_delivered + 1;
    endrule
    rule apply_binding (cycles >= 70);
        let b = node.binding_update.dataout;
        let owner = fromMaybe(?, b.binding).owner;
        Bit#(5) mask = 0;
        for (Integer i = 0; i < 5; i = i + 1)
            if (owner.generation == fromInteger(200 + i)) mask[i] = 1;
        if (!isValid(b.binding) || mask == 0 || (acknowledged & mask) != 0) begin
            $display("FAIL unexpected or repeated destination binding"); $finish(1);
        end
        acknowledged <= acknowledged | mask;
        node.binding_update.ack;
    endrule
    rule receive_completion (node.network_out[1].first.target != here);
        let c = node.network_out[1].first;
        Bit#(5) mask = 0;
        for (Integer i = 0; i < 5; i = i + 1)
            if (c.key.generation == fromInteger(200 + i)) mask[i] = 1;
        if (c.tag != HCommit || mask == 0 || (acknowledged & mask) == 0 ||
            (returned & mask) != 0 || c.allocation_epoch == 0) begin
            $display("FAIL destination completed before binding ACK or with wrong identity"); $finish(1);
        end
        returned <= returned | mask;
        completed <= completed + 1;
        node.network_out[1].deq;
    endrule
    rule success (completed == 5);
        if (acknowledged != 31 || returned != 31) begin
            $display("FAIL destination congestion lost a completion"); $finish(1);
        end
        $display("PASS hybrid setup bounded destination reverse congestion with acknowledged mappings");
        $finish(0);
    endrule
    Stmt test = seq
        node.network_in[0].enq(request(0, 2, 0, 200));
        delay(10);
        action
            let c = request(0, 2, 0, 200);
            c.tag = HCommit;
            c.vc = 2;
            c.allocation_epoch = 7;
            node.network_in[1].enq(c);
        endaction
        delay(10);
        start_terminals <= True;
    endseq;
    // mkAutoFSM would finish when injection completes, before congestion drain.
    FSM producer <- mkFSM(test);
    Reg#(Bool) started <- mkReg(False);
    rule start (!started);
        producer.start;
        started <= True;
    endrule
endmodule
endpackage
