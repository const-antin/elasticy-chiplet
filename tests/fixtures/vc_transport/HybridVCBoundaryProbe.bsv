package HybridVCBoundaryProbe;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCBoundary::*;

module mkHybridVCBoundaryProbe(Empty);
    Location a = Location { x: 1, y: 1 };
    Location b = Location { x: 2, y: 1 };
    HybridVCRouter source <- mkHybridVCRouter(a);
    HybridVCRouter sink <- mkHybridVCRouter(b);
    HybridBoundaryLink link <- mkHybridBoundaryLink(source.mesh_out[3], sink.mesh_in[2]);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(HybridCounter) sent_private <- mkReg(0);
    Reg#(HybridCounter) got_private <- mkReg(0);
    Reg#(HybridCounter) sent_e2e <- mkReg(0);
    Reg#(HybridCounter) got_e2e <- mkReg(0);
    Reg#(UInt#(32)) first_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_cycle <- mkReg(0);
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
        if (cycles > 500) begin $display("FAIL boundary timeout"); $finish(1); end
    endrule
    rule source_permission;
        source.downstream_ready(HEast, link.ready);
    endrule
    rule bandwidth_permission;
        link.bandwidth_permission(phase != 3);
    endrule
    rule destination_permission;
        sink.destination_ready(phase == 1 ? 4'b0001 : 4'b0010);
    endrule
    rule inject_private (phase >= 1 && sent_private < 64);
        source.local_in[0].enq(packet(True, sent_private));
        sent_private <= sent_private + 1;
    endrule
    rule drain_private (phase == 1 && got_private < 32);
        let f = sink.local_out[0].dataout;
        if (f.sequence_number != got_private || f.payload != zeroExtend(pack(got_private))) begin
            $display("FAIL boundary private order"); $finish(1);
        end
        if (got_private == 0) first_cycle <= cycles;
        last_cycle <= cycles;
        got_private <= got_private + 1;
        sink.local_out[0].ack;
    endrule
    rule inject_e2e (phase == 2 && sent_e2e < 32);
        source.local_in[1].enq(packet(False, sent_e2e));
        sent_e2e <= sent_e2e + 1;
    endrule
    rule drain_e2e ((phase == 2 && got_e2e < 32) || (phase == 4 && got_e2e < 33));
        let f = sink.local_out[1].dataout;
        if (f.sequence_number != got_e2e || f.payload != zeroExtend(pack(got_e2e))) begin
            $display("FAIL boundary E2E order"); $finish(1);
        end
        got_e2e <= got_e2e + 1;
        sink.local_out[1].ack;
    endrule
    // Observe the forbidden result downstream, without reading link.transferred
    // or link.wants_bandwidth in the phase-3 observation window.  This rule's
    // schedule must remain independent of the boundary transfer rule.
    rule reject_unpermitted_arrival (phase == 3);
        let f = sink.local_out[1].dataout;
        $display("FAIL boundary ignored bandwidth permission sequence=%0d", f.sequence_number);
        $finish(1);
    endrule
    mkAutoFSM(seq
        sink.set_binding(HWest, 0, tagged Valid HybridBinding {
            owner: key(0), allocation_epoch: 1, next_vc: 0, next_allocation_epoch: 1 });
        phase <= 1;
        await(got_private == 32);
        action
            if (last_cycle - first_cycle != 31) begin
                $display("FAIL boundary bubble count=32 span=%0d", last_cycle - first_cycle); $finish(1);
            end
            phase <= 2;
        endaction
        await(got_e2e == 32);
        phase <= 3;
        source.local_in[1].enq(packet(False, 32));
        await(link.wants_bandwidth);
        repeat (4) noAction;
        phase <= 4;
        await(got_e2e == 33);
        action
            $display("PASS hybrid boundary reserved staging");
            $display("BOUNDARY private count=32 span=31; fallback progresses with private destination blocked");
            $finish(0);
        endaction
    endseq);
endmodule

// A staged flit owns a promised slot even before the receiving FIFO is nonempty.
module mkHybridVCBoundaryReservationProbe(Empty);
    Location a = Location { x: 1, y: 1 };
    Location b = Location { x: 2, y: 1 };
    HybridVCRouter source <- mkHybridVCRouter(a);
    HybridVCRouter sink <- mkHybridVCRouter(b);
    HybridBoundaryLink link <- mkHybridBoundaryLink(source.mesh_out[3], sink.mesh_in[2]);
    HybridConnectionKey key = HybridConnectionKey { source: a, source_port: 0, target: b,
        target_port: GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0 }, generation: 1 };
    rule ready; source.downstream_ready(HEast, link.ready); endrule
    // Deliberately no bandwidth grant; the payload remains in the one staging slot.
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 100) begin $display("FAIL missing reserved-binding rejection"); $finish(1); end
    endrule
    mkAutoFSM(seq
        sink.set_binding(HWest, 0, tagged Valid HybridBinding {
            owner: key, allocation_epoch: 1, next_vc: 0, next_allocation_epoch: 1 });
        source.local_in[0].enq(HybridDataFlit { key: key, mode_epoch: 0,
            sequence_number: 0, allocation_epoch: 1, vc: 0, private_mode: True, payload: 0 });
        await(link.wants_bandwidth);
        sink.set_binding(HWest, 0, tagged Invalid);
        repeat (4) noAction;
        $display("FAIL binding released while boundary reservation live");
        $finish(1);
    endseq);
endmodule
endpackage
