package HybridVCProtocolProbe;
import HybridVCProtocol::*;
import StmtFSM::*;

module mkHybridVCProtocolProbe(Empty);
    HybridSource source <- mkHybridSource;
    HybridLocalCredits#(2) hop <- mkHybridLocalCredits;
    HybridDestination#(4) destination <- mkHybridDestination;
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 200) begin $display("FAIL protocol timeout"); $finish(1); end
    endrule
    function Action check(Bool condition, String message);
        action
            if (!condition) begin $display("FAIL %s", message); $finish(1); end
        endaction
    endfunction
    Stmt test = seq
        source.open(1);
        source.mode_ready(False);
        action
            source.grant(1, 0, 2);
            check(!source.can_send, "transport mode bypassed endpoint readiness");
        endaction
        source.endpoint_ready;
        check(source.can_send, "missing initial grant");
        source.admit(False);
        source.admit(False);
        check(!source.can_send, "E2E overgrant");
        source.grant(1, 0, 2);
        check(!source.can_send, "duplicate grant added credit");
        source.grant(1, 0, 3);
        source.upgrade_ready;
        action
            check(!source.can_send, "fence permits data admission");
            check(source.boundary == 2, "fence misses admitted source tokens");
        endaction
        source.fence_ack(1, 0, 2);
        action
            check(source.can_send && source.is_private, "private restart failed");
            check(source.epoch == 1, "mode epoch not advanced");
        endaction
        source.grant(1, 0, 100);
        source.admit(True);
        action
            check(!source.can_send && !source.idle, "end permits premature reuse");
            check(source.boundary == 3, "end missing from close boundary");
        endaction
        source.close_ack(1, 1, 3);
        check(source.idle, "close did not free source");
        source.open(2);
        source.mode_ready(False);
        source.endpoint_ready;
        source.grant(1, 0, 100);
        check(!source.can_send, "old generation grant credits reused source");
        source.upgrade_ready;
        action
            check(source.boundary == 0, "empty fence phantom data");
            source.fence_ack(2, 0, 0);
        endaction
        source.close;
        source.close_ack(2, 1, 0);
        hop.allocate(1);
        hop.spend;
        hop.spend;
        check(!hop.available, "local credit overrun");
        hop.free_vc(1, True);
        hop.allocate(2);
        hop.spend;
        hop.give_back(1);
        check(hop.count == 1, "old credit affects new VC owner");
        hop.give_back(2);
        check(hop.count == 2, "local credit missing");
        hop.spend;
        action
            hop.give_back(2);
            hop.spend;
        endaction
        check(hop.count == 1, "simultaneous credit consume/return lost update");
        destination.open(1, False, 4);
        noAction;
        check(destination.granted == 4, "destination did not reserve initial window");
        destination.arrive(1, 0, 0, False);
        destination.arrive(1, 0, 1, False);
        destination.fence(1, 0, 3);
        check(!destination.fence_ready, "fence acknowledged missing pipeline data");
        destination.arrive(1, 0, 2, False);
        check(destination.fence_ready, "fence waits for computation instead of arrival");
        destination.ack_fence;
        action
            check(destination.occupied == 3, "fence discarded queued payloads");
            check(destination.reserved == 0, "fence leaked unused grants");
        endaction
        destination.arrive(1, 1, 3, True);
        check(!destination.can_arrive(True), "private arrival overwrites full destination");
        destination.retire;
        noAction;
        destination.arrive(1, 1, 4, True);
        destination.close(1, 1, 5);
        check(destination.close_ready, "close waits for computation");
        destination.ack_close;
        check(!destination.reusable, "close deleted unconsumed destination state");
        destination.retire;
        destination.retire;
        destination.retire;
        destination.retire;
        check(destination.reusable, "retired destination cannot be reused");
        action $display("PASS hybrid source lifecycle and local credits"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
