package HybridVCProtocolProbe;
import HybridVCProtocol::*;
import StmtFSM::*;

module mkHybridVCProtocolProbe(Empty);
    HybridSource source <- mkHybridSource;
    HybridLocalCredits#(2) hop <- mkHybridLocalCredits;
    HybridDestination#(HybridCounter, 4) destination <- mkHybridDestination;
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
        source.mode_ready(1, False);
        action
            source.grant(1, 0, 2);
            check(!source.can_send, "transport mode bypassed endpoint readiness");
        endaction
        source.endpoint_ready(1);
        check(source.can_send, "missing initial grant");
        source.admit(False);
        source.admit(False);
        check(!source.can_send, "E2E overgrant");
        source.grant(1, 0, 2);
        check(!source.can_send, "duplicate grant added credit");
        source.grant(1, 0, 3);
        source.upgrade_ready(1, 0);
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
        source.mode_ready(2, False);
        source.endpoint_ready(2);
        source.grant(1, 0, 100);
        check(!source.can_send, "old generation grant credits reused source");
        source.upgrade_ready(2, 0);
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
// Management must never suppress the accounting rule that consumes retire.
// Four separate destinations cover independent rules and atomic callers.
module mkHybridVCManagementProbe(Empty);
    HybridDestination#(HybridCounter, 4) independentFence <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) independentClose <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) atomicFence <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) atomicClose <- mkHybridDestination;
    Reg#(UInt#(8)) phase <- mkReg(0);
    rule clock;
        phase <= phase + 1;
        if (phase == 30) begin $display("FAIL management timeout"); $finish(1); end
    endrule
    rule open (phase == 0);
        independentFence.open(1, False, 4);
        independentClose.open(1, False, 4);
        atomicFence.open(1, False, 4);
        atomicClose.open(1, False, 4);
    endrule
    rule arrive (phase == 2 || phase == 3);
        HybridCounter n = zeroExtend(phase - 2);
        independentFence.arrive(1, 0, n, False);
        independentClose.arrive(1, 0, n, False);
        atomicFence.arrive(1, 0, n, False);
        atomicClose.arrive(1, 0, n, False);
    endrule
    rule independent_fence_retire (phase == 4);
        independentFence.retire;
    endrule
    rule independent_fence (phase == 4);
        independentFence.fence(1, 0, 2);
    endrule
    rule independent_close_retire (phase == 4);
        independentClose.retire;
    endrule
    rule independent_close (phase == 4);
        independentClose.close(1, 0, 2);
    endrule
    rule atomic_management (phase == 4);
        atomicFence.retire;
        atomicFence.fence(1, 0, 2);
        atomicClose.retire;
        atomicClose.close(1, 0, 2);
    endrule
    rule check_management (phase == 5);
        if (independentFence.occupied != 1 || independentClose.occupied != 1 ||
            atomicFence.occupied != 1 || atomicClose.occupied != 1) begin
            $display("FAIL retire+management accounting fence=%0d close=%0d atomic_fence=%0d atomic_close=%0d",
                independentFence.occupied, independentClose.occupied,
                atomicFence.occupied, atomicClose.occupied);
            $finish(1);
        end
        if (!independentFence.fence_ready || !independentClose.close_ready ||
            !atomicFence.fence_ready || !atomicClose.close_ready) begin
            $display("FAIL management boundary"); $finish(1);
        end
        if (independentFence.reserved != 2 || independentClose.reserved != 2 ||
            atomicFence.reserved != 2 || atomicClose.reserved != 2) begin
            $display("FAIL management issued grants after boundary"); $finish(1);
        end
    endrule
    rule independent_ack_fence (phase == 6); independentFence.ack_fence; endrule
    rule independent_ack_close (phase == 6); independentClose.ack_close; endrule
    rule independent_ack_fence_retire (phase == 6); independentFence.retire; endrule
    rule independent_ack_close_retire (phase == 6); independentClose.retire; endrule
    rule atomic_ack (phase == 6);
        atomicFence.ack_fence;
        atomicFence.retire;
        atomicClose.ack_close;
        atomicClose.retire;
    endrule
    rule check_ack (phase == 7);
        if (independentFence.occupied != 0 || atomicFence.occupied != 0 ||
            !independentClose.reusable || !atomicClose.reusable ||
            independentFence.reserved != 0 || independentClose.reserved != 0 ||
            atomicFence.reserved != 0 || atomicClose.reserved != 0) begin
            $display("FAIL retire+ack accounting"); $finish(1);
        end
        $display("PASS mkHybridVCManagementProbe"); $finish(0);
    endrule
endmodule
module mkHybridVCArrivalManagementProbe(Empty);
    HybridDestination#(HybridCounter, 4) independentFence <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) independentClose <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) atomicFence <- mkHybridDestination;
    HybridDestination#(HybridCounter, 4) atomicClose <- mkHybridDestination;
    Reg#(UInt#(8)) phase <- mkReg(0);
    Reg#(Bool) invalidFence <- mkReg(False);
    Reg#(Bool) invalidClose <- mkReg(False);
    Reg#(Bool) invalidIndependentFence <- mkReg(False);
    Reg#(Bool) invalidIndependentClose <- mkReg(False);
    rule clock;
        phase <= phase + 1;
        if (phase == 0) begin
            let f <- $test$plusargs("invalid-fence");
            let c <- $test$plusargs("invalid-close");
            let independent_f <- $test$plusargs("invalid-independent-fence");
            let independent_c <- $test$plusargs("invalid-independent-close");
            invalidFence <= f;
            invalidClose <= c;
            invalidIndependentFence <= independent_f;
            invalidIndependentClose <= independent_c;
        end
        if (phase == 30) begin $display("FAIL arrival management timeout"); $finish(1); end
    endrule
    rule open (phase == 0);
        independentFence.open(1, False, 4);
        independentClose.open(1, False, 4);
        atomicFence.open(1, False, 4);
        atomicClose.open(1, False, 4);
    endrule
    rule independent_fence_arrive (phase == 2); independentFence.arrive(1, 0, 0, False); endrule
    rule independent_close_arrive (phase == 2); independentClose.arrive(1, 0, 0, False); endrule
    rule independent_fence (phase == 2); independentFence.fence(1, 0, invalidIndependentFence ? 0 : 1); endrule
    rule independent_close (phase == 2); independentClose.close(1, 0, invalidIndependentClose ? 0 : 1); endrule
    rule atomic_management (phase == 2);
        atomicFence.arrive(1, 0, 0, False);
        atomicFence.fence(1, 0, invalidFence ? 0 : 1);
        atomicClose.arrive(1, 0, 0, False);
        atomicClose.close(1, 0, invalidClose ? 0 : 1);
    endrule
    rule check (phase == 3);
        if (independentFence.occupied != 1 || independentClose.occupied != 1 ||
            atomicFence.occupied != 1 || atomicClose.occupied != 1 ||
            !independentFence.fence_ready || !independentClose.close_ready ||
            !atomicFence.fence_ready || !atomicClose.close_ready) begin
            $display("FAIL arrival+management accounting fence=%0d close=%0d atomic_fence=%0d atomic_close=%0d",
                independentFence.occupied, independentClose.occupied,
                atomicFence.occupied, atomicClose.occupied); $finish(1);
        end
        $display("PASS mkHybridVCArrivalManagementProbe"); $finish(0);
    endrule
endmodule
module mkHybridVCEarlyGrantProbe(Empty);
    HybridSource modeFirst <- mkHybridSource;
    HybridSource endpointFirst <- mkHybridSource;
    Reg#(UInt#(8)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 60) begin $display("FAIL early grant timeout"); $finish(1); end
    endrule
    Stmt test = seq
        action modeFirst.open(1); endpointFirst.open(1); endaction
        action modeFirst.grant(1, 0, 3); endpointFirst.grant(1, 0, 3); endaction
        action modeFirst.mode_ready(1, False); endpointFirst.endpoint_ready(1); endaction
        action
            if (modeFirst.can_send || endpointFirst.can_send) begin
                $display("FAIL incomplete readiness admitted data"); $finish(1);
            end
        endaction
        action modeFirst.endpoint_ready(1); endpointFirst.mode_ready(1, False); endaction
        action
            if (!modeFirst.can_send || !endpointFirst.can_send) begin
                $display("FAIL early grant lost before mode decision"); $finish(1);
            end
        endaction
        action modeFirst.admit(False); endpointFirst.admit(False); endaction
        action modeFirst.admit(False); endpointFirst.admit(False); endaction
        action modeFirst.admit(False); endpointFirst.admit(False); endaction
        action
            if (modeFirst.can_send || endpointFirst.can_send) begin
                $display("FAIL early grant overcounted"); $finish(1);
            end
            $display("PASS mkHybridVCEarlyGrantProbe"); $finish(0);
        endaction
    endseq;
    mkAutoFSM(test);
endmodule

module mkHybridVCSourceIdentityProbe(Empty);
    HybridSource source <- mkHybridSource;
    Reg#(UInt#(8)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 80) begin $display("FAIL stale source event blocked ingress"); $finish(1); end
    endrule
    Stmt test = seq
        source.open(1);
        source.mode_ready(1, True);
        source.endpoint_ready(1);
        source.close;
        source.close_ack(1, 0, 0);
        source.open(2);
        // These events belong to the former generation (1).
        source.mode_ready(1, True);
        source.endpoint_ready(1);
        action
            if (source.is_private || source.can_send) begin
                $display("FAIL stale source readiness affected reused generation"); $finish(1);
            end
        endaction
        source.mode_ready(2, False);
        source.grant(2, 0, 1);
        action
            if (source.can_send) begin $display("FAIL stale endpoint readiness admitted data"); $finish(1); end
        endaction
        source.endpoint_ready(2);
        source.upgrade_ready(1, 0);
        action
            if (source.fencing) begin $display("FAIL stale upgrade fenced reused generation"); $finish(1); end
        endaction
        source.upgrade_ready(2, 9);
        action
            if (source.fencing) begin $display("FAIL wrong epoch upgrade fenced source"); $finish(1); end
        endaction
        source.upgrade_ready(2, 0);
        source.fence_ack(2, 0, 0);
        source.close;
        source.close_ack(2, 1, 0);
        // A shared control consumer must always be able to discard stale events.
        source.mode_ready(1, False);
        source.endpoint_ready(1);
        source.upgrade_ready(1, 0);
        action $display("PASS mkHybridVCSourceIdentityProbe"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule

typedef struct {
    Bit#(8) source;
    HybridCounter generation;
} TestConnectionKey deriving (Bits, Eq, FShow);

function TestConnectionKey testKey(Bit#(8) source, HybridCounter generation);
    return TestConnectionKey { source: source, generation: generation };
endfunction

module mkHybridVCDestinationIdentityProbe(Empty);
    HybridDestination#(TestConnectionKey, 2) destination <- mkHybridDestination;
    Reg#(UInt#(8)) cycles <- mkReg(0);
    Reg#(Bool) invalidArrival <- mkReg(False);
    Reg#(Bool) invalidEpoch <- mkReg(False);
    Reg#(Bool) invalidGeneration <- mkReg(False);
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 0) begin
            let invalid <- $test$plusargs("invalid-arrival");
            let invalid_epoch <- $test$plusargs("invalid-epoch");
            let invalid_generation <- $test$plusargs("invalid-generation");
            invalidArrival <= invalid;
            invalidEpoch <= invalid_epoch;
            invalidGeneration <= invalid_generation;
        end
        if (cycles == 80) begin $display("FAIL identity timeout"); $finish(1); end
    endrule
    Stmt test = seq
        destination.open(testKey(1, 1), False, 2);
        destination.close(testKey(1, 1), 0, 0);
        destination.ack_close;
        destination.open(testKey(2, 1), False, 2);
        noAction;
        if (invalidArrival || invalidEpoch || invalidGeneration) seq
            destination.arrive(invalidArrival ? testKey(1, 1) : testKey(2, invalidGeneration ? 0 : 1),
                invalidEpoch ? 9 : 0, 0, False);
            action $display("FAIL stale arrival enqueued"); $finish(1); endaction
        endseq
        destination.fence(testKey(1, 1), 0, 0);
        destination.fence(testKey(2, 0), 0, 0);
        destination.fence(testKey(2, 1), 9, 0);
        action
            if (destination.fence_ready) begin
                $display("FAIL cross-source same-generation fence accepted"); $finish(1);
            end
        endaction
        destination.close(testKey(1, 1), 0, 0);
        destination.close(testKey(2, 0), 0, 0);
        destination.close(testKey(2, 1), 9, 0);
        action
            if (destination.close_ready) begin
                $display("FAIL cross-source same-generation close accepted"); $finish(1);
            end
        endaction
        destination.arrive(testKey(2, 1), 0, 0, False);
        destination.close(testKey(2, 1), 0, 1);
        destination.ack_close;
        destination.retire;
        action
            if (!destination.reusable) begin $display("FAIL valid new owner lost"); $finish(1); end
            $display("PASS mkHybridVCDestinationIdentityProbe"); $finish(0);
        endaction
    endseq;
    mkAutoFSM(test);
endmodule
// Independent producer/consumer rules deliberately hit zero credits/full
// occupancy. Depth two restarts one cycle later and then sustains II=1;
// depth one alternates production and consumption (II=2).
module mkHybridVCThroughputProbe(Empty);
    HybridLocalCredits#(2) credit2 <- mkHybridLocalCredits;
    HybridLocalCredits#(1) credit1 <- mkHybridLocalCredits;
    HybridLocalCredits#(2) atomicCredit <- mkHybridLocalCredits;
    HybridDestination#(HybridCounter, 2) dest2 <- mkHybridDestination;
    HybridDestination#(HybridCounter, 1) dest1 <- mkHybridDestination;
    HybridDestination#(HybridCounter, 2) atomicDest <- mkHybridDestination;
    HybridSource source <- mkHybridSource;
    Reg#(UInt#(8)) phase <- mkReg(0);
    Reg#(HybridCounter) spent2 <- mkReg(0);
    Reg#(HybridCounter) spent1 <- mkReg(0);
    Reg#(HybridCounter) returned2 <- mkReg(0);
    Reg#(HybridCounter) returned1 <- mkReg(0);
    Reg#(HybridCounter) arrived2 <- mkReg(0);
    Reg#(HybridCounter) arrived1 <- mkReg(0);
    Reg#(HybridCounter) retired2 <- mkReg(0);
    Reg#(HybridCounter) retired1 <- mkReg(0);
    Reg#(HybridCounter) atomicSequence <- mkReg(1);
    rule clock;
        phase <= phase + 1;
        if (phase == 50) begin $display("FAIL throughput timeout"); $finish(1); end
    endrule
    rule open (phase == 0);
        credit2.allocate(1); credit1.allocate(1); atomicCredit.allocate(1);
        dest2.open(1, True, 0); dest1.open(1, True, 0); atomicDest.open(1, True, 0);
        source.open(1);
    endrule
    rule initialize (phase == 1);
        atomicCredit.spend;
        atomicDest.arrive(1, 0, 0, True);
        source.mode_ready(1, False);
        source.endpoint_ready(1);
    endrule
    rule source_grants (phase >= 2 && phase < 20);
        source.grant(1, 0, zeroExtend(phase));
    endrule
    rule source_admits (phase >= 3 && phase < 20);
        source.admit(False);
    endrule
    rule spend2 (phase >= 1 && phase < 20);
        credit2.spend; spent2 <= spent2 + 1;
    endrule
    rule spend1 (phase >= 1 && phase < 20);
        credit1.spend; spent1 <= spent1 + 1;
    endrule
    rule return2 (phase >= 3 && phase < 20 && returned2 < spent2);
        credit2.give_back(1); returned2 <= returned2 + 1;
    endrule
    rule return1 (phase >= 3 && phase < 20 && returned1 < spent1);
        credit1.give_back(1); returned1 <= returned1 + 1;
    endrule
    rule arrive2 (phase >= 1 && phase < 20);
        dest2.arrive(1, 0, arrived2, True); arrived2 <= arrived2 + 1;
    endrule
    rule arrive1 (phase >= 1 && phase < 20);
        dest1.arrive(1, 0, arrived1, True); arrived1 <= arrived1 + 1;
    endrule
    rule retire2 (phase >= 3 && phase < 20);
        dest2.retire; retired2 <= retired2 + 1;
    endrule
    rule retire1 (phase >= 3 && phase < 20);
        dest1.retire; retired1 <= retired1 + 1;
    endrule
    rule atomic_pairs (phase >= 4 && phase < 20);
        atomicCredit.spend; atomicCredit.give_back(1);
        atomicDest.arrive(1, 0, atomicSequence, True); atomicDest.retire;
        atomicSequence <= atomicSequence + 1;
    endrule
    rule check_full (phase == 3);
        if (credit2.available || credit1.available || dest2.can_arrive(True) || dest1.can_arrive(True)) begin
            $display("FAIL conservative boundary unexpectedly bypassed"); $finish(1);
        end
    endrule
    rule check_continuous (phase >= 4 && phase < 20);
        if (!credit2.available || !dest2.can_arrive(True) || credit2.count != 1 || dest2.occupied != 1) begin
            $display("FAIL depth two sustained II=1 phase=%0d credit=%0d q=%0d", phase, credit2.count, dest2.occupied);
            $finish(1);
        end
    endrule
    rule check_counts (phase == 20);
        if (spent2 != 18 || returned2 != 17 || arrived2 != 18 || retired2 != 17 ||
            spent1 != 9 || returned1 != 9 || arrived1 != 9 || retired1 != 9 ||
            atomicCredit.count != 1 || atomicDest.occupied != 1 || atomicSequence != 17 || source.boundary != 17) begin
            $display("FAIL throughput counts credit2=%0d/%0d dest2=%0d/%0d credit1=%0d/%0d dest1=%0d/%0d source=%0d",
                spent2, returned2, arrived2, retired2, spent1, returned1, arrived1, retired1, source.boundary);
            $finish(1);
        end
        $display("PASS depth 2 independent producers: 16 sends / 16 cycles after one-cycle restart");
        $display("PASS depth 1 independent producers: 8 sends / 16 cycles (II=2)");
        $display("PASS atomic credit and destination pairs: 16 pairs / 16 cycles");
        $display("PASS source independent grants/admissions: 17 sends / 17 cycles");
        $display("PASS mkHybridVCThroughputProbe"); $finish(0);
    endrule
endmodule
endpackage
