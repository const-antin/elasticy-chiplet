package HybridVCRegisteredBoundaryProbe;
import Vector::*;
import FIFOF::*;
import RWire::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCRegisteredBoundary::*;

// Explicit registers model the two independent, atomic Bluesim workers:
// output at t arrives at t+1; dequeue feedback at t is usable at t+1.
module mkHybridVCRegisteredBoundaryProbe(Empty);
    Location a = Location { x: 1, y: 1 };
    Location b = Location { x: 2, y: 1 };
    HybridVCRouter source <- mkHybridVCRouter(a);
    HybridVCRouter sink <- mkHybridVCRouter(b);
    HybridBoundaryCredits tx <- mkHybridBoundaryCredits;
    HybridRegisteredIngress rx <- mkHybridRegisteredIngress(sink.mesh_in[2]);
    Reg#(Maybe#(HybridDataFlit)) forward <- mkReg(tagged Invalid);
    Reg#(Bit#(HybridDataVCs)) reverse <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(HybridCounter) sent_private <- mkReg(0);
    Reg#(HybridCounter) got_private <- mkReg(0);
    Reg#(HybridCounter) sent_e2e <- mkReg(0);
    Reg#(HybridCounter) got_e2e <- mkReg(0);
    Reg#(UInt#(32)) first_cycle <- mkReg(0);
    Reg#(UInt#(32)) first_sent <- mkReg(0);
    Reg#(UInt#(32)) last_cycle <- mkReg(0);
    Reg#(UInt#(32)) fallback_first <- mkReg(0);
    Reg#(UInt#(32)) fallback_last <- mkReg(0);
    function HybridConnectionKey key(PortID port);
        return HybridConnectionKey { source: a, source_port: port, target: b,
            target_port: GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: port },
            generation: 1 };
    endfunction
    function HybridDataFlit packet(Bool p, HybridCounter n);
        return HybridDataFlit { key: key(p ? 0 : 1), mode_epoch: 0,
            sequence_number: n, allocation_epoch: p ? 1 : 0,
            vc: p ? 0 : fromInteger(valueOf(HybridPrivateVCs)), private_mode: p,
            payload: zeroExtend(pack(n)) };
    endfunction
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 1500) begin $display("FAIL registered boundary timeout"); $finish(1); end
    endrule
    rule feedback;
        tx.returned(reverse);
    endrule
    rule report_credit;
        reverse <= rx.returned;
    endrule
    rule source_permission;
        source.downstream_ready(HEast, phase == 3 ? 0 : tx.ready);
    endrule
    rule destination_permission;
        sink.destination_ready(phase == 1 || phase == 5 ? 4'b0001 : 4'b0010);
    endrule
    // A default DWire would erase the forward register if there is no send;
    // split the optional transfer from its unconditional registered update.
    Wire#(Maybe#(HybridDataFlit)) offered <- mkDWire(tagged Invalid);
    rule send (phase != 3);
        let f = source.mesh_out[3].dataout;
        tx.sent(f.vc);
        source.mesh_out[3].ack;
        offered <= tagged Valid f;
        if (f.private_mode && f.sequence_number == 0) first_sent <= cycles;
    endrule
    rule transport;
        forward <= offered;
        if (forward matches tagged Valid .f) rx.put(f);
    endrule
    rule inject_private (phase >= 1 && phase <= 2 && sent_private < 160);
        source.local_in[0].enq(packet(True, sent_private));
        sent_private <= sent_private + 1;
    endrule
    rule drain_private ((phase == 1 && got_private < 128) || phase == 5);
        let f = sink.local_out[0].dataout;
        if (f.sequence_number != got_private || f.payload != zeroExtend(pack(got_private))) begin
            $display("FAIL registered private order"); $finish(1);
        end
        if (got_private == 0) begin
            first_cycle <= cycles;
            if (cycles - first_sent != 2) begin
                $display("FAIL registered empty-path latency=%0d", cycles-first_sent);
                $finish(1);
            end
        end
        last_cycle <= cycles;
        got_private <= got_private + 1;
        sink.local_out[0].ack;
    endrule
    rule inject_e2e (phase == 2 && sent_e2e < 64);
        source.local_in[1].enq(packet(False, sent_e2e));
        sent_e2e <= sent_e2e + 1;
    endrule
    rule drain_e2e ((phase == 2 && got_e2e < 64) || phase == 4);
        let f = sink.local_out[1].dataout;
        if (f.sequence_number != got_e2e || f.payload != zeroExtend(pack(got_e2e))) begin
            $display("FAIL registered fallback order"); $finish(1);
        end
        got_e2e <= got_e2e + 1;
        if (got_e2e == 32) fallback_first <= cycles;
        if (got_e2e < 64) fallback_last <= cycles;
        sink.local_out[1].ack;
    endrule
    rule reject_denied_arrival (phase == 3);
        let f = sink.local_out[1].dataout;
        $display("FAIL registered bandwidth denial sequence=%0d", f.sequence_number);
        $finish(1);
    endrule
    mkAutoFSM(seq
        sink.set_binding(HWest, 0, tagged Valid HybridBinding {
            owner: key(0), allocation_epoch: 1, next_vc: 0, next_allocation_epoch: 1 });
        phase <= 1;
        await(got_private == 128);
        action
            if (last_cycle - first_cycle != 127) begin
                $display("FAIL registered bubble count=128 span=%0d", last_cycle-first_cycle); $finish(1);
            end
            $display("REGISTERED private count=128 span=127");
            phase <= 2;
        endaction
        await(got_e2e == 64);
        action
            if (fallback_last - fallback_first != 31) begin
                $display("FAIL registered blocked-private fallback bubble span=%0d", fallback_last-fallback_first);
                $finish(1);
            end
            $display("REGISTERED blocked-private fallback count=32 span=31");
            phase <= 3;
        endaction
        source.local_in[1].enq(packet(False, 64));
        repeat (8) noAction;
        phase <= 4;
        await(got_e2e == 65);
        phase <= 5;
        await(got_private == sent_private);
        repeat (4) noAction;
        action
            if (!rx.idle || !tx.idle) begin
                $display("FAIL registered boundary did not drain"); $finish(1);
            end
            $display("PASS mkHybridVCRegisteredBoundaryProbe");
            $finish(0);
        endaction
    endseq);
endmodule

module mkHybridBoundaryCreditOverflowProbe(Empty);
    HybridBoundaryCredits tx <- mkHybridBoundaryCredits;
    mkAutoFSM(seq
        tx.returned(1);
        repeat (3) noAction;
        $display("FAIL accepted an unearned boundary credit");
        $finish(1);
    endseq);
endmodule

module mkHybridBoundaryCreditUnderflowProbe(Empty);
    HybridBoundaryCredits tx <- mkHybridBoundaryCredits;
    mkAutoFSM(seq
        repeat (fromInteger(valueOf(HybridVCDepth)+2)) tx.sent(0);
        repeat (3) noAction;
        $display("FAIL accepted a transfer without a boundary credit");
        $finish(1);
    endseq);
endmodule

// Deliberately violate the sender contract: the fourth arrival cannot fit in
// the unchanged two-slot bank plus one skid slot. It must fail, never vanish.
module mkHybridRegisteredIngressOverflowProbe(Empty);
    HybridVCRouter sink <- mkHybridVCRouter(Location {x: 2, y: 1});
    HybridRegisteredIngress rx <- mkHybridRegisteredIngress(sink.mesh_in[2]);
    HybridDataFlit f = unpack(0);
    f.key.target = Location {x: 2, y: 1};
    f.vc = fromInteger(valueOf(HybridPrivateVCs));
    f.private_mode = False;
    mkAutoFSM(seq
        repeat (fromInteger(valueOf(HybridVCDepth)+2)) rx.put(f);
        repeat (3) noAction;
        $display("FAIL silently dropped an over-capacity boundary arrival");
        $finish(1);
    endseq);
endmodule

// VC 0 recovers while two credited fallback-3 flits arrive in succession.
// The old per-VC one-slot skid rejects the second fallback even though its
// bank is empty: VC 0 won the preceding cycle's sole bank transfer.
module mkHybridRegisteredIngressRecoveryProbe(Empty);
    Location b = Location {x: 2, y: 1};
    HybridVCRouter sink <- mkHybridVCRouter(b);
    HybridRegisteredIngress rx <- mkHybridRegisteredIngress(sink.mesh_in[2]);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(HybridCounter) got_private <- mkReg(0);
    Reg#(HybridCounter) got_fallback <- mkReg(0);
    function HybridDataFlit packet(Bool private_mode, HybridCounter n);
        HybridDataFlit f = unpack(0);
        f.key.source = Location {x: 1, y: 1};
        f.key.target = b;
        f.key.target_port = GlobalPortID {
            sid: StreamID {id: 0, compute_type: ComputeType_IO},
            pid: private_mode ? 0 : 1 };
        f.key.generation = 1;
        f.private_mode = private_mode;
        f.vc = private_mode ? 0 : fromInteger(valueOf(HybridPrivateVCs));
        f.allocation_epoch = private_mode ? 1 : 0;
        f.sequence_number = n;
        f.payload = zeroExtend(pack(n));
        return f;
    endfunction
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 100) begin
            $display("FAIL registered recovery timeout private=%0d fallback=%0d", got_private, got_fallback);
            $finish(1);
        end
    endrule
    rule permissions;
        sink.destination_ready(phase == 1 || phase == 2 ? 4'b0011 : 4'b0010);
    endrule
    rule drain_private (phase == 1 || phase == 2);
        let f = sink.local_out[0].dataout;
        if (f.sequence_number != got_private) begin
            $display("FAIL registered recovery private order"); $finish(1);
        end
        got_private <= got_private + 1;
        sink.local_out[0].ack;
    endrule
    rule drain_fallback;
        let f = sink.local_out[1].dataout;
        if (f.sequence_number != got_fallback) begin
            $display("FAIL registered recovery fallback order"); $finish(1);
        end
        got_fallback <= got_fallback + 1;
        sink.local_out[1].ack;
    endrule
    mkAutoFSM(seq
        sink.set_binding(HWest, 0, tagged Valid HybridBinding {
            owner: packet(True, 0).key, allocation_epoch: 1,
            next_vc: 0, next_allocation_epoch: 1 });
        rx.put(packet(True, 0));
        rx.put(packet(True, 1));
        rx.put(packet(True, 2));
        repeat (5) noAction;
        rx.put(packet(False, 0));
        await(got_fallback == 1);
        repeat (3) noAction;
        phase <= 1;
        repeat (1) noAction;
        rx.put(packet(False, 1));
        rx.put(packet(False, 2));
        phase <= 2;
        await(got_private == 3 && got_fallback == 3);
        repeat (3) noAction;
        action
            if (!rx.idle) begin
                $display("FAIL registered recovery pool not idle"); $finish(1);
            end
            $display("PASS mkHybridRegisteredIngressRecoveryProbe");
            $finish(0);
        endaction
    endseq);
endmodule

module mkHybridRegisteredIngressCompetingRecoveryProbe(Empty);
    Location b = Location {x: 2, y: 1};
    HybridVCRouter sink <- mkHybridVCRouter(b);
    HybridRegisteredIngress rx <- mkHybridRegisteredIngress(sink.mesh_in[2]);
    HybridBoundaryCredits tx <- mkHybridBoundaryCredits;
    Reg#(Bit#(HybridDataVCs)) reverse <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(HybridCounter) sent_fallback <- mkReg(0);
    Reg#(HybridCounter) got_fallback <- mkReg(0);
    Reg#(HybridCounter) got_private0 <- mkReg(0);
    Reg#(HybridCounter) got_private1 <- mkReg(0);
    Reg#(Bool) recovered_during_competition <- mkReg(False);
    function HybridDataFlit packet(HybridVCID vc, HybridCounter n);
        HybridDataFlit f = unpack(0);
        f.key.source = Location {x: 1, y: 1};
        f.key.target = b;
        f.key.target_port = GlobalPortID {
            sid: StreamID {id: 0, compute_type: ComputeType_IO},
            pid: vc == 0 ? 0 : vc == 1 ? 2 : 1 };
        f.key.generation = 1;
        f.private_mode = vc < fromInteger(valueOf(HybridPrivateVCs));
        f.vc = vc;
        f.allocation_epoch = f.private_mode ? 1 : 0;
        f.sequence_number = n;
        f.payload = zeroExtend(pack(n));
        return f;
    endfunction
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 150) begin
            $display("FAIL registered competing recovery timeout"); $finish(1);
        end
    endrule
    rule permissions;
        sink.destination_ready(phase == 2 ? 4'b0111 : 4'b0010);
    endrule
    rule feedback;
        Bit#(HybridDataVCs) mask = 0;
        mask[valueOf(HybridPrivateVCs)] = reverse[valueOf(HybridPrivateVCs)];
        tx.returned(mask);
    endrule
    rule report_credit;
        reverse <= rx.returned;
    endrule
    rule send_fallback (phase >= 1 && sent_fallback < 24 &&
                        tx.ready[valueOf(HybridPrivateVCs)] == 1);
        rx.put(packet(fromInteger(valueOf(HybridPrivateVCs)), sent_fallback));
        tx.sent(fromInteger(valueOf(HybridPrivateVCs)));
        sent_fallback <= sent_fallback + 1;
    endrule
    rule drain_fallback;
        let f = sink.local_out[1].dataout;
        if (f.sequence_number != got_fallback) begin
            $display("FAIL registered competing fallback order"); $finish(1);
        end
        got_fallback <= got_fallback + 1;
        sink.local_out[1].ack;
    endrule
    rule drain_private0 (phase == 2);
        let f = sink.local_out[0].dataout;
        if (f.sequence_number != got_private0) begin
            $display("FAIL registered competing private0 order"); $finish(1);
        end
        got_private0 <= got_private0 + 1;
        sink.local_out[0].ack;
    endrule
    rule drain_private1 (phase == 2);
        let f = sink.local_out[2].dataout;
        if (f.sequence_number != got_private1) begin
            $display("FAIL registered competing private1 order"); $finish(1);
        end
        got_private1 <= got_private1 + 1;
        sink.local_out[2].ack;
    endrule
    rule observe_recovery (phase == 2 && got_private0 == 3 && got_private1 == 3 &&
                           sent_fallback > 8 && sent_fallback < 24);
        recovered_during_competition <= True;
    endrule
    mkAutoFSM(seq
        sink.set_binding(HWest, 0, tagged Valid HybridBinding {
            owner: packet(0, 0).key, allocation_epoch: 1,
            next_vc: 0, next_allocation_epoch: 1 });
        sink.set_binding(HWest, 1, tagged Valid HybridBinding {
            owner: packet(1, 0).key, allocation_epoch: 1,
            next_vc: 1, next_allocation_epoch: 1 });
        rx.put(packet(0, 0));
        rx.put(packet(0, 1));
        rx.put(packet(0, 2));
        rx.put(packet(1, 0));
        rx.put(packet(1, 1));
        rx.put(packet(1, 2));
        repeat (5) noAction;
        phase <= 1;
        await(sent_fallback == 8);
        phase <= 2;
        await(got_private0 == 3 && got_private1 == 3 && got_fallback == 24);
        repeat (4) noAction;
        action
            if (!recovered_during_competition || !rx.idle) begin
                $display("FAIL registered competing recovery did not drain during traffic");
                $finish(1);
            end
            $display("PASS mkHybridRegisteredIngressCompetingRecoveryProbe");
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
