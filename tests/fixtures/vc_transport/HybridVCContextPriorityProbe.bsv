package HybridVCContextPriorityProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCSetup::*;

function HybridControl mkReq(Integer src, Integer dst, PortID port, HybridGeneration gen,
                             HybridAttempt attempt, HybridContextID ctx, Bool upgrade);
    HybridControl c = emptyHybridControl;
    c.tag = HSetup;
    c.key = HybridConnectionKey {
        source: Location {x: fromInteger(src), y: 0},
        source_port: port,
        target: Location {x: fromInteger(dst), y: 0},
        target_port: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0},
        generation: gen,
        route_yx: False
    };
    c.setup_id = attempt;
    c.context_id = ctx;
    c.target = Location {x: fromInteger(src), y: 0};
    c.upgrade = upgrade;
    return c;
endfunction

function HybridControl mkCancel(HybridControl c);
    c.tag = HCancel;
    return c;
endfunction

function HybridControl mkArm(HybridControl c, Integer blocker);
    c.tag = HArm;
    c.target = Location {x: fromInteger(blocker), y: 0};
    c.waiter = Location {x: fromInteger(blocker), y: 0};
    return c;
endfunction

(* synthesize *)
module mkHybridVCCtxSetupSynth#(Location here)(HybridSetupNode#(20));
    let node <- mkHybridSetupNode(here);
    return node;
endmodule

(* synthesize *)
module mkHybridVCContextPriorityProbe(Empty);
    Vector#(4, HybridSetupNode#(20)) nodes;
    for (Integer n = 0; n < 4; n = n + 1)
        nodes[n] <- mkHybridVCCtxSetupSynth(Location {x: fromInteger(n), y: 0});

    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(HybridControl) last_event <- mkRegU;

    for (Integer n = 0; n < 4; n = n + 1) begin
        rule apply_binding;
            let _b = nodes[n].binding_update.dataout;
            nodes[n].binding_update.ack;
        endrule
        for (Integer cls = 0; cls < 3; cls = cls + 1)
            for (Integer dst = 0; dst < 4; dst = dst + 1)
                rule deliver (nodes[n].network_out[cls].first.target.x == fromInteger(dst));
                    nodes[dst].network_in[cls].enq(nodes[n].network_out[cls].first);
                    nodes[n].network_out[cls].deq;
                endrule
    end

    rule tick;
        cycles <= cycles + 1;
        if (cycles > 20000) begin
            $display("FAIL ctx priority probe timeout");
            $finish(1);
        end
    endrule

    function Action check(Bool condition, String message);
        action
            if (!condition) begin
                $display("FAIL %s (cycle=%0d)", message, cycles);
                $finish(1);
            end
        endaction
    endfunction

    function Stmt sendAndExpect(Integer n, Integer p, HybridControl c, HybridControlTag expected);
        return seq
            nodes[n].source_commands[p].enq(c);
            action
                let e = nodes[n].source_events[p].first;
                if (!(e.tag == expected && e.key.source == c.key.source &&
                      e.key.source_port == c.key.source_port && e.setup_id == c.setup_id)) begin
                    $display("FAIL unexpected event cyc=%0d n=%0d p=%0d got_tag=%0d exp_tag=%0d got_setup=%0d exp_setup=%0d",
                             cycles, n, p, pack(e.tag), pack(expected), e.setup_id, c.setup_id);
                    $finish(1);
                end
                last_event <= e;
                nodes[n].source_events[p].deq;
            endaction
        endseq;
    endfunction

    function Stmt expectRetry(Integer n, Integer p, HybridAttempt expected_setup);
        return seq
            action
                let e = nodes[n].source_events[p].first;
                check(e.tag == HRetry && e.setup_id == expected_setup,
                      "unexpected retry event");
                nodes[n].source_events[p].deq;
            endaction
        endseq;
    endfunction

    Stmt test_seq = seq
        // Verify we kept 2 E2E destination slots (default).
        check(valueOf(HybridDestinationSlots) == 2, "HybridDestinationSlots must remain 2");

        // =====================================================================
        // TEST 1: Unstarted earlier-context route protects private VC on link
        //         0 -> 1 (incoming HWest at node 1).
        //   - ctx=2 asks FIRST -> must get HFallback (runs E2E), VC stays free.
        //   - ctx=1 asks LATER -> immediately gets HCommit (Private VC).
        //   - ctx=1 closes (HCancel) -> ctx=2 wakes via HRetry -> HCommit!
        // =====================================================================
        nodes[1].set_ctx_demand(HWest, 1, 1);
        nodes[1].set_ctx_demand(HWest, 2, 1);

        // ctx=2 arrives before ctx=1 even starts -> blocked, gets HFallback.
        sendAndExpect(0, 0, mkReq(0, 1, 0, 1, 1, 2, False), HFallback);
        check(last_event.waiter.x == 1, "T1 ctx2 waiter must be node 1");
        nodes[0].source_commands[0].enq(mkArm(mkReq(0, 1, 0, 1, 1, 2, False), 1));

        // Disjoint link check (TEST 3): link 2 -> 3 (incoming HWest at node 3)
        // has NO ctx=1 demand, only ctx=2 -> must get HCommit immediately!
        nodes[3].set_ctx_demand(HWest, 2, 1);
        sendAndExpect(2, 0, mkReq(2, 3, 0, 1, 1, 2, False), HCommit);
        sendAndExpect(2, 0, mkCancel(mkReq(2, 3, 0, 1, 1, 2, False)), HCancelAck);

        // ctx=1 arrives later on link 0 -> 1 -> immediately gets HCommit!
        sendAndExpect(0, 1, mkReq(0, 1, 1, 2, 1, 1, False), HCommit);

        // ctx=1 finishes -> HCancel decrements ctx_remaining[1] to 0 -> wakes ctx=2!
        sendAndExpect(0, 1, mkCancel(mkReq(0, 1, 1, 2, 1, 1, False)), HCancelAck);
        expectRetry(0, 0, 1);
        sendAndExpect(0, 0, mkReq(0, 1, 0, 1, 2, 2, True), HCommit);
        sendAndExpect(0, 0, mkCancel(mkReq(0, 1, 0, 1, 2, 2, True)), HCancelAck);
        $display("PASS T1+T3 unstarted-earlier-ctx protection & disjoint-link freedom");

        // =====================================================================
        // TEST 2: Flat FIFO within ctx=1; ALL ctx=1 waiters upgrade BEFORE ctx=2
        //         even when ctx=2 entered the waiter queue earlier.
        //   - Fill all 3 private VCs on node 1 (HWest) with ctx=1 routes.
        //   - Queue ctx=2 waiter FIRST (node 0, port 3).
        //   - Queue two ctx=1 waiters AFTER ctx=2 (node 0, port 2 then port 1?
        //     Use distinct source ports: 0,1,2 hold VCs on node 0? We have 4 ports
        //     per node, so fill 3 VCs from node 0 ports 0,1,2 -> node 1,
        //     and enqueue waiters from node 0 port 3 (ctx=2), plus reuse?
        //     Wait: node 0 has 4 ports, node 0->1->2 has 4 ports at node 0.
        //     Use node 0 ports 0,1,2 for 3 active VCs (to node 2 via node 1?
        //     No, incoming HWest at node 2 gets traffic from BOTH node 0 and node 1!).
        //   - Brilliant! At node 2 (incoming HWest):
        //     - Active VCs (3x ctx=1): node 1 ports 0, 1, 2 -> node 2
        //     - Waiter #1 (ctx=2, earliest): node 0 port 0 -> node 2
        //     - Waiter #2 (ctx=1, 2nd):      node 0 port 1 -> node 2
        //     - Waiter #3 (ctx=1, 3rd):      node 0 port 2 -> node 2
        // =====================================================================
        nodes[1].set_ctx_demand(HWest, 1, 0);
        nodes[1].set_ctx_demand(HWest, 2, 1);
        nodes[2].set_ctx_demand(HWest, 1, 6);
        nodes[2].set_ctx_demand(HWest, 2, 1);

        // Fill all 4 private VCs (HybridPrivateVCs = 4) on node 2 (HWest) with ctx=1 from node 1 (ports 0..3).
        sendAndExpect(1, 0, mkReq(1, 2, 0, 3, 1, 1, False), HCommit);
        sendAndExpect(1, 1, mkReq(1, 2, 1, 4, 1, 1, False), HCommit);
        sendAndExpect(1, 2, mkReq(1, 2, 2, 5, 1, 1, False), HCommit);
        sendAndExpect(1, 3, mkReq(1, 2, 3, 11, 1, 1, False), HCommit);

        // Enqueue ctx=2 waiter FIRST at node 2 behind the 4 active ctx=1 VCs.
        sendAndExpect(0, 0, mkReq(0, 2, 0, 6, 1, 2, False), HFallback);
        check(last_event.waiter.x == 2, "T2 ctx2 waiter must be node 2");
        nodes[0].source_commands[0].enq(mkArm(mkReq(0, 2, 0, 6, 1, 2, False), 2));

        // Now enqueue two ctx=1 waiters AFTER ctx=2 at node 2 (node 0 port 1, then port 2).
        sendAndExpect(0, 1, mkReq(0, 2, 1, 7, 1, 1, False), HFallback);
        check(last_event.waiter.x == 2, "T2 ctx1-A waiter must be node 2");
        nodes[0].source_commands[1].enq(mkArm(mkReq(0, 2, 1, 7, 1, 1, False), 2));

        sendAndExpect(0, 2, mkReq(0, 2, 2, 8, 1, 1, False), HFallback);
        check(last_event.waiter.x == 2, "T2 ctx1-B waiter must be node 2");
        nodes[0].source_commands[2].enq(mkArm(mkReq(0, 2, 2, 8, 1, 1, False), 2));

        // Free 1st active ctx=1 VC -> MUST wake ctx=1 port 1 FIRST (ahead of ctx=2)!
        sendAndExpect(1, 0, mkCancel(mkReq(1, 2, 0, 3, 1, 1, False)), HCancelAck);
        expectRetry(0, 1, 1);
        sendAndExpect(0, 1, mkReq(0, 2, 1, 7, 2, 1, True), HCommit);

        // Free 2nd active ctx=1 VC -> MUST wake ctx=1 port 2 SECOND (still ahead of ctx=2)!
        sendAndExpect(1, 1, mkCancel(mkReq(1, 2, 1, 4, 1, 1, False)), HCancelAck);
        expectRetry(0, 2, 1);
        sendAndExpect(0, 2, mkReq(0, 2, 2, 8, 2, 1, True), HCommit);

        // Free remaining ctx=1 VCs -> ctx=2 MUST NOT wake until ctx_remaining[1] hits 0!
        sendAndExpect(1, 2, mkCancel(mkReq(1, 2, 2, 5, 1, 1, False)), HCancelAck);
        check(!nodes[0].source_events[0].notEmpty, "T2 ctx2 must not wake while 3 ctx1 routes remain");
        sendAndExpect(1, 3, mkCancel(mkReq(1, 2, 3, 11, 1, 1, False)), HCancelAck);
        check(!nodes[0].source_events[0].notEmpty, "T2 ctx2 must not wake while 2 ctx1 routes remain");
        sendAndExpect(0, 1, mkCancel(mkReq(0, 2, 1, 7, 2, 1, True)), HCancelAck);
        check(!nodes[0].source_events[0].notEmpty, "T2 ctx2 must not wake while 1 ctx1 route remains");
        sendAndExpect(0, 2, mkCancel(mkReq(0, 2, 2, 8, 2, 1, True)), HCancelAck);

        // Now ctx_remaining[1] == 0 -> ctx=2 wakes and commits!
        expectRetry(0, 0, 1);
        sendAndExpect(0, 0, mkReq(0, 2, 0, 6, 2, 2, True), HCommit);
        sendAndExpect(0, 0, mkCancel(mkReq(0, 2, 0, 6, 2, 2, True)), HCancelAck);
        $display("PASS T2 intra-context flat FIFO & cross-context promotion order");

        // =====================================================================
        // TEST 4: E2E-only ctx=1 route (never acquired Private VC) still
        //         decrements ctx_remaining[1] on HCancel and unblocks ctx=2!
        // =====================================================================
        nodes[1].set_ctx_demand(HWest, 1, 1);
        nodes[1].set_ctx_demand(HWest, 2, 1);
        sendAndExpect(0, 0, mkReq(0, 1, 0, 9, 1, 2, False), HFallback);
        nodes[0].source_commands[0].enq(mkArm(mkReq(0, 1, 0, 9, 1, 2, False), 1));
        // ctx=1 completes on E2E without ever committing a Private VC -> sends HCancel.
        sendAndExpect(0, 1, mkCancel(mkReq(0, 1, 1, 10, 1, 1, False)), HCancelAck);
        expectRetry(0, 0, 1);
        sendAndExpect(0, 0, mkReq(0, 1, 0, 9, 2, 2, True), HCommit);
        sendAndExpect(0, 0, mkCancel(mkReq(0, 1, 0, 9, 2, 2, True)), HCancelAck);
        $display("PASS T4 e2e-only ctx=1 release unblocks ctx=2");

        $display("PASS hybrid context link priority");
        $finish(0);
    endseq;

    mkAutoFSM(test_seq);
endmodule
endpackage
