package HybridVCControlProbe;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import RWire::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCControl::*;

module mkHybridVCControlProbe(Empty);
    Location here = Location { x: 1, y: 1 };
    HybridControlRouter router <- mkHybridControlRouter(here);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(Bool) stream <- mkReg(False);
    Vector#(4, Reg#(UInt#(8))) sent <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(8))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) first_cycle <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) last_cycle <- replicateM(mkReg(0));
    Reg#(Bool) xy_seen <- mkReg(False);
    Reg#(Bool) yx_seen <- mkReg(False);
    function HybridControl packet(Integer port, HybridCounter count, Location target);
        return HybridControl { tag: HGrant,
            key: HybridConnectionKey { source: here, source_port: fromInteger(port),
                target: here, target_port: GlobalPortID {
                    sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: fromInteger((port + 1) % 4) }, generation: 1 },
            setup_id: 1, mode_epoch: 0, count: count, age: 1, allocation_epoch: 0,
            vc: 0, target: target, waiter: here, request_ctr: 0,
            private_possible: False, upgrade: False, reverse_path: False };
    endfunction
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 200) begin $display("FAIL control timeout"); $finish(1); end
    endrule
    rule permissions;
        router.planes[0].mesh_ready(4'b1000);
        router.planes[1].mesh_ready(4'b0010);
        router.planes[2].local_ready(5'b01111);
    endrule
    for (Integer p = 0; p < 4; p = p + 1) begin
        rule inject (stream && sent[p] < 32);
            router.planes[2].local_in[p].enq(packet(p, zeroExtend(sent[p]), here));
            sent[p] <= sent[p] + 1;
        endrule
        rule drain (stream && received[p] < 32);
            let f = router.planes[2].local_out[p].dataout;
            if (f.count != zeroExtend(received[p]) || f.key.source_port != fromInteger(p)) begin
                $display("FAIL control ordering or port dispatch"); $finish(1);
            end
            if (received[p] == 0) first_cycle[p] <= cycles;
            last_cycle[p] <= cycles;
            router.planes[2].local_out[p].ack;
            received[p] <= received[p] + 1;
        endrule
    end
    rule drain_xy (!xy_seen);
        let f = router.planes[0].mesh_out[3].dataout;
        router.planes[0].mesh_out[3].ack;
        xy_seen <= True;
    endrule
    rule drain_yx (!yx_seen);
        let f = router.planes[1].mesh_out[1].dataout;
        router.planes[1].mesh_out[1].ack;
        yx_seen <= True;
    endrule
    mkAutoFSM(seq
        action
            let blocked = packet(0, 0, here);
            blocked.tag = HSetup;
            router.planes[0].local_in[4].enq(blocked);
        endaction
        action
            router.planes[0].local_in[0].enq(packet(0, 0, Location { x: 2, y: 2 }));
            router.planes[1].local_in[0].enq(packet(0, 0, Location { x: 2, y: 2 }));
            stream <= True;
        endaction
        await(received[0] == 32 && received[1] == 32 && received[2] == 32 && received[3] == 32 && xy_seen && yx_seen);
        action
            let request = packet(0, 99, here);
            request.tag = HEndpointRequest;
            router.planes[2].local_in[0].enq(request);
        endaction
        action
            let request = router.planes[2].local_out[1].dataout;
            if (request.tag != HEndpointRequest || request.key.source_port != 0 ||
                request.key.target_port.pid != 1 || request.count != 99) begin
                $display("FAIL request/response endpoint port semantics"); $finish(1);
            end
            router.planes[2].local_out[1].ack;
        endaction
        action
            for (Integer p = 0; p < 4; p = p + 1)
                if (last_cycle[p] - first_cycle[p] != 31 || first_cycle[p] != first_cycle[0]) begin
                    $display("FAIL control ports serialized"); $finish(1);
                end
            $display("PASS hybrid isolated control classes and four endpoint ports");
            $display("CONTROL_STORAGE slots=%0d bits_per_slot=%0d", 27 * valueOf(HybridControlDepth), valueOf(SizeOf#(HybridControl)));
            $finish(0);
        endaction
    endseq);
endmodule

// Return one credit for each committed receiving-bank dequeue, independently
// of class/direction and even after all queues have filled under backpressure.
module mkHybridControlCreditProbe(Empty);
    Location here = Location {x: 1, y: 1};
    HybridControlRouter router <- mkHybridControlRouter(here);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(3, Vector#(4, Reg#(UInt#(8)))) sent <- replicateM(replicateM(mkReg(0)));
    Vector#(3, Vector#(4, Reg#(UInt#(8)))) got <- replicateM(replicateM(mkReg(0)));
    Vector#(3, Vector#(4, PulseWire)) accepted <- replicateM(replicateM(mkPulseWire));
    Vector#(3, Reg#(UInt#(32))) credit_count <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 200) begin $display("FAIL control-credit timeout"); $finish(1); end
    endrule
    for (Integer c = 0; c < 3; c = c + 1) begin
        rule permissions;
            router.planes[c].local_ready(cycle >= 7 && !(cycle >= 20 && cycle < 25) ? 5'b01111 : 0);
        endrule
        for (Integer p = 0; p < 4; p = p + 1) begin
            rule inject (sent[c][p] < 32);
                HybridControl f = unpack(0);
                f.tag = HGrant;
                f.key.source = here;
                f.key.source_port = fromInteger(p);
                f.key.target_port.pid = fromInteger(p);
                f.target = here;
                f.count = zeroExtend(sent[c][p]);
                router.planes[c].mesh_in[p].enq(f);
                sent[c][p] <= sent[c][p] + 1;
            endrule
            rule drain;
                let f = router.planes[c].local_out[p].dataout;
                if (f.count != zeroExtend(got[c][p])) begin
                    $display("FAIL control-credit payload order"); $finish(1);
                end
                router.planes[c].local_out[p].ack;
                accepted[c][p].send;
                got[c][p] <= got[c][p] + 1;
            endrule
        end
        rule observe;
            Bit#(4) expected = 0;
            for (Integer p = 0; p < 4; p = p + 1)
                expected[p] = pack(accepted[c][p]);
            let actual = router.planes[c].mesh_returned;
            if (actual != expected) begin
                $display("FAIL control-credit events class=%0d expected=%b actual=%b", c, expected, actual);
                $finish(1);
            end
            credit_count[c] <= credit_count[c] + zeroExtend(countOnes(actual));
        endrule
    end
    Bool complete = True;
    for (Integer c = 0; c < 3; c = c + 1)
        for (Integer p = 0; p < 4; p = p + 1) complete = complete && got[c][p] == 32;
    rule finish (complete);
        for (Integer c = 0; c < 3; c = c + 1)
            if (credit_count[c] != 128) begin
                $display("FAIL control-credit count class=%0d count=%0d", c, credit_count[c]); $finish(1);
            end
        $display("PASS mkHybridControlCreditProbe");
        $finish(0);
    endrule
endmodule
endpackage
