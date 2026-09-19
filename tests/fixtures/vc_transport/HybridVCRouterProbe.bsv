package HybridVCRouterProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCRouter::*;

function HybridConnectionKey key(Integer port, Location target);
    return HybridConnectionKey { source: Location { x: 4, y: 4 },
        source_port: 3, target: target,
        target_port: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU },
                                   pid: fromInteger(port) }, generation: 7 };
endfunction

function HybridDataFlit flit(Integer port, Location target, HybridVCID vc,
                             Bool private_mode, UInt#(32) index);
    return HybridDataFlit { key: key(port, target), mode_epoch: 2,
        sequence_number: zeroExtend(index), allocation_epoch: 11,
        vc: vc, private_mode: private_mode,
        payload: zeroExtend(pack(index + fromInteger(port * 1000))) };
endfunction

(* synthesize *)
module mkHybridVCRouterProbe(Empty);
    Location here = Location { x: 4, y: 4 };
    Vector#(4, Location) targets = newVector;
    targets[0] = Location { x: 4, y: 3 };
    targets[1] = Location { x: 4, y: 5 };
    targets[2] = Location { x: 3, y: 4 };
    targets[3] = Location { x: 5, y: 4 };
    HybridVCID fallback = fromInteger(valueOf(HybridPrivateVCs));
    HybridVCID next_private = fromInteger(valueOf(HybridPrivateVCs) - 1);
    HybridVCRouter router <- mkHybridVCRouter(here);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(4)) phase <- mkReg(0);
    Reg#(UInt#(32)) mixed_sent <- mkReg(0);
    Reg#(UInt#(32)) mixed_received <- mkReg(0);
    Vector#(4, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) first_cycle <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) last_cycle <- replicateM(mkReg(0));
    Reg#(UInt#(32)) setup <- mkReg(0);
    Reg#(UInt#(32)) capacity_sent <- mkReg(0);
    Reg#(UInt#(32)) capacity_received <- mkReg(0);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(3)) invalid_case <- mkReg(0);
    rule initialize (!initialized);
        let bad_owner <- $test$plusargs("invalid-owner");
        let bad_epoch <- $test$plusargs("invalid-epoch");
        let bad_class <- $test$plusargs("invalid-class");
        let protected_binding <- $test$plusargs("protected-binding");
        let live_release <- $test$plusargs("live-release");
        let live_rebind <- $test$plusargs("live-rebind");
        let invalid_vc <- $test$plusargs("invalid-vc");
        invalid_case <= bad_owner ? 1 : bad_epoch ? 2 : bad_class ? 3 : protected_binding ? 4 :
                        live_release ? 5 : live_rebind ? 6 : invalid_vc ? 7 : 0;
        initialized <= True;
    endrule

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule timeout (cycle > 600);
        $display("TIMEOUT hybrid phase=%0d", phase); $finish(1);
    endrule
    rule permissions;
        Bit#(HybridDataVCs) mask = '1;
        if (phase == 0 || phase == 4 || phase == 5 || phase == 9) mask = 0;
        if (phase == 1 && cycle < 16) mask = 1 << fallback;
        for (Integer d = 0; d < 4; d = d + 1)
            router.downstream_ready(unpack(fromInteger(d)), mask);
        router.destination_ready(phase == 3 ? '1 : 0);
    endrule
    rule initial_binding (initialized && phase == 0 && setup == 0);
        router.set_binding(HNorth, invalid_case == 4 ? fallback : 0, tagged Valid HybridBinding {
            owner: key(2, targets[3]), allocation_epoch: 11,
            next_vc: next_private, next_allocation_epoch: 29 });
        setup <= 1;
    endrule
    for (Integer p = 1; p < 4; p = p + 1) begin
        rule last_hop_binding (phase == 0 && setup == fromInteger(p));
            router.set_binding(unpack(fromInteger(p)), 0, tagged Valid HybridBinding {
                owner: key(p, here), allocation_epoch: 11,
                next_vc: next_private, next_allocation_epoch: 29 });
            if (p == 3) begin phase <= 1; setup <= 0; end
            else setup <= setup + 1;
        endrule
    end
    rule mixed_private (phase == 1 && mixed_sent == 0 && router.mesh_in[0].ready[0] == 1);
        let f = flit(2, targets[3], 0, True, 100);
        if (invalid_case == 1) f.key.generation = 8;
        if (invalid_case == 2) f.allocation_epoch = 12;
        if (invalid_case == 3) f.private_mode = False;
        if (invalid_case == 7) f.vc = '1;
        router.mesh_in[0].put(f);
        mixed_sent <= 1;
    endrule
    rule reject_live_release (phase == 1 && invalid_case == 5 && cycle == 10);
        router.set_binding(HNorth, 0, tagged Invalid);
    endrule
    rule reject_live_rebind (phase == 1 && invalid_case == 6 && cycle == 10);
        router.set_binding(HNorth, 0, tagged Valid HybridBinding {
            owner: key(0, targets[3]), allocation_epoch: 22,
            next_vc: 0, next_allocation_epoch: 30 });
    endrule
    rule mixed_fallback (phase == 1 && mixed_sent == 1 && router.mesh_in[0].ready[fallback] == 1);
        router.mesh_in[0].put(flit(1, targets[3], fallback, False, 101));
        mixed_sent <= 2;
    endrule
    rule drain_mixed (phase == 1);
        let f = router.mesh_out[3].dataout;
        router.mesh_out[3].ack;
        if (mixed_received == 0) begin
            if (f.private_mode || f.vc != fallback || f.payload != 1101 || cycle >= 16) begin
                $display("FAIL fallback blocked behind private or rewritten"); $finish(1);
            end
        end else begin
            if (!f.private_mode || f.vc != next_private || f.allocation_epoch != 29 ||
                f.key.source_port != 3 || f.key.target_port.pid != 2 || f.payload != 2100) begin
                $display("FAIL private next-hop mapping"); $finish(1);
            end
            $display("PASS hybrid mixed executable");
            phase <= 2;
        end
        mixed_received <= mixed_received + 1;
    endrule

    for (Integer p = 0; p < 4; p = p + 1) begin
        rule inject (phase == 2 && sent[p] < 32);
            router.local_in[p].enq(flit(p, targets[p], fallback, False, sent[p]));
            sent[p] <= sent[p] + 1;
        endrule
        rule receive_injection (phase == 2 && received[p] < 32);
            let f = router.mesh_out[p].dataout;
            router.mesh_out[p].ack;
            if (f.payload != zeroExtend(pack(received[p] + fromInteger(p * 1000))) ||
                f.vc != fallback || f.key.source_port != 3) begin
                $display("FAIL injection payload/order port=%0d", p); $finish(1);
            end
            if (received[p] == 0) first_cycle[p] <= cycle;
            last_cycle[p] <= cycle;
            received[p] <= received[p] + 1;
        endrule
        HybridVCID ejection_vc = p == 0 ? fallback : 0;
        rule send_ejection (phase == 3 && sent[p] < 32 && router.mesh_in[p].ready[ejection_vc] == 1);
            router.mesh_in[p].put(flit(p, here, ejection_vc, p != 0, sent[p]));
            sent[p] <= sent[p] + 1;
        endrule
        rule receive_ejection (phase == 3 && received[p] < 32);
            let f = router.local_out[p].dataout;
            router.local_out[p].ack;
            if (f.payload != zeroExtend(pack(received[p] + fromInteger(p * 1000)))) begin
                $display("FAIL ejection payload/order port=%0d", p); $finish(1);
            end
            if (received[p] == 0) first_cycle[p] <= cycle;
            last_cycle[p] <= cycle;
            received[p] <= received[p] + 1;
        endrule
    end
    // A repeated control commit must not suppress a simultaneous data enqueue.
    rule repeat_committed_binding (phase == 3);
        router.set_binding(HSouth, 0, tagged Valid HybridBinding {
            owner: key(1, here), allocation_epoch: 11,
            next_vc: next_private, next_allocation_epoch: 29 });
    endrule
    rule throughput_verdict ((phase == 2 || phase == 3) &&
        sent[0] == 32 && sent[1] == 32 && sent[2] == 32 && sent[3] == 32 &&
        received[0] == 32 && received[1] == 32 && received[2] == 32 && received[3] == 32);
        for (Integer p = 0; p < 4; p = p + 1) begin
            if (last_cycle[p] - first_cycle[p] != 31 || first_cycle[p] != first_cycle[0]) begin
                $display("FAIL continuous/concurrent phase=%0d port=%0d span=%0d", phase, p,
                         last_cycle[p] - first_cycle[p]); $finish(1);
            end
            sent[p] <= 0;
            received[p] <= 0;
        end
        if (phase == 2) $display("PASS hybrid injection continuous count=32 span=31 ports=4");
        else $display("PASS hybrid ejection continuous count=32 span=31 ports=4");
        phase <= phase + 1;
    endrule

    // Bind every private bank of one direction, then fill all banks while output
    // permission is absent. An extra hidden FIFO or incorrect partition changes
    // either the measured ready mask or the exact drained payload count.
    rule capacity_bind (phase == 4);
        HybridVCID vc = truncate(pack(setup));
        router.set_binding(HNorth, vc, tagged Valid HybridBinding {
            owner: key(0, targets[3]), allocation_epoch: 11,
            next_vc: 0, next_allocation_epoch: 29 });
        if (setup + 1 == fromInteger(valueOf(HybridPrivateVCs))) phase <= 5;
        setup <= setup + 1;
    endrule
    rule capacity_fill (phase == 5 && capacity_sent < fromInteger(valueOf(HybridDirectionSlots)));
        HybridVCID vc = truncate(pack(capacity_sent / fromInteger(valueOf(HybridVCDepth))));
        if (router.mesh_in[0].ready[vc] == 0) begin
            $display("FAIL premature full bank=%0d count=%0d", vc, capacity_sent); $finish(1);
        end
        router.mesh_in[0].put(flit(0, targets[3], vc,
            vc < fromInteger(valueOf(HybridPrivateVCs)), capacity_sent));
        capacity_sent <= capacity_sent + 1;
    endrule
    rule capacity_full (phase == 5 && capacity_sent == fromInteger(valueOf(HybridDirectionSlots)));
        if (router.mesh_in[0].ready != 0) begin $display("FAIL excess directional capacity"); $finish(1); end
        phase <= 6;
    endrule
    // Looking without ack must retain a flit. Let arbitration settle, then drain.
    Reg#(Maybe#(HybridDataFlit)) held <- mkReg(tagged Invalid);
    Reg#(UInt#(4)) hold_cycles <- mkReg(0);
    rule hold_output (phase == 6);
        let f = router.mesh_out[3].dataout;
        if (held matches tagged Valid .old) begin
            if (f != old) begin $display("FAIL unacknowledged output changed"); $finish(1); end
        end
        held <= tagged Valid f;
        hold_cycles <= hold_cycles + 1;
        if (hold_cycles == 3) phase <= 7;
    endrule
    Reg#(Bit#(HybridDirectionSlots)) seen <- mkReg(0);
    Reg#(Bit#(HybridDataVCs)) round_seen <- mkReg(0);
    rule drain_capacity (phase == 7);
        let f = router.mesh_out[3].dataout;
        router.mesh_out[3].ack;
        UInt#(32) index = unpack(truncate(f.payload));
        if (index >= fromInteger(valueOf(HybridDirectionSlots)) || seen[index] == 1) begin
            $display("FAIL capacity loss/duplicate"); $finish(1);
        end
        seen <= seen | (1 << index);
        UInt#(32) input_vc = index / fromInteger(valueOf(HybridVCDepth));
        if (round_seen[input_vc] == 1) begin $display("FAIL round robin starvation"); $finish(1); end
        Bit#(HybridDataVCs) next_round = round_seen | (1 << input_vc);
        round_seen <= next_round == '1 ? 0 : next_round;
        capacity_received <= capacity_received + 1;
        if (capacity_received + 1 == fromInteger(valueOf(HybridDirectionSlots))) phase <= 8;
    endrule
    rule finish_probe (phase == 8);
        if (seen != '1 || router.mesh_in[0].ready != '1) begin
            $display("FAIL capacity recovery"); $finish(1);
        end
        $display("PASS hybrid bounded capacity slots=%0d vcs=%0d depth=%0d",
                 valueOf(HybridDirectionSlots), valueOf(HybridDataVCs), valueOf(HybridVCDepth));
        capacity_sent <= 0;
        capacity_received <= 0;
        phase <= 9;
    endrule
    rule fill_for_full_start (phase == 9 && capacity_sent < fromInteger(valueOf(HybridVCDepth)));
        router.mesh_in[0].put(flit(0, targets[3], fallback, False, capacity_sent));
        capacity_sent <= capacity_sent + 1;
    endrule
    rule start_full_drain (phase == 9 && capacity_sent == fromInteger(valueOf(HybridVCDepth)));
        if (router.mesh_in[0].ready[fallback] != 0) begin $display("FAIL full start not full"); $finish(1); end
        phase <= 10;
    endrule
    rule replenish_full_start (phase == 10 && capacity_sent < 32 && router.mesh_in[0].ready[fallback] == 1);
        router.mesh_in[0].put(flit(0, targets[3], fallback, False, capacity_sent));
        capacity_sent <= capacity_sent + 1;
    endrule
    rule drain_full_start (phase == 10 && capacity_received < 32);
        let f = router.mesh_out[3].dataout;
        router.mesh_out[3].ack;
        if (f.payload != zeroExtend(pack(capacity_received))) begin $display("FAIL full start payload/order"); $finish(1); end
        if (capacity_received == 0) first_cycle[0] <= cycle;
        last_cycle[0] <= cycle;
        capacity_received <= capacity_received + 1;
    endrule
    rule final_verdict (phase == 10 && capacity_received == 32);
        if (last_cycle[0] - first_cycle[0] != 31) begin $display("FAIL full start throughput"); $finish(1); end
        $display("PASS hybrid full start continuous count=32 span=31");
        $display("PASS hybrid router transport"); $finish(0);
    endrule
endmodule
endpackage
