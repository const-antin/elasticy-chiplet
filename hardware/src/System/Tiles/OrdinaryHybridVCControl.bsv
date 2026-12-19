package OrdinaryHybridVCControl;
import Vector::*;
import FIFOF::*;
import RWire::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
typedef TAdd#(4, 5) HybridControlPorts;

// Separate bounded networks, not merely priority tags in a shared FIFO.
// 0: forward setup XY; 1: reverse-path completion YX; 2: addressed events XY.
// Local ports 0..3 are endpoint accounting; port 4 is local allocation control.
interface OrdinaryHybridControlPlane;
    // Optional once before enqueuing control; constructor remains the fallback.
    method Action set_location(Location location);
    interface Vector#(4, FIFOF#(HybridControlWord)) mesh_in;
    interface Vector#(4, SendCommit#(HybridControlWord)) mesh_out;
    interface Vector#(5, FIFOF#(HybridControl)) local_in;
    interface Vector#(5, SendCommit#(HybridControl)) local_out;
    // Supply permission masks every cycle; omitted calls permit no transfer.
    method Action mesh_ready(Bit#(4) mask);
    method Action local_ready(Bit#(5) mask);
    // Registered boundaries use these committed receiving-bank dequeue
    // pulses. External owners may enqueue mesh_in, never dequeue/clear it.
    method Bit#(4) mesh_returned;
endinterface

interface OrdinaryHybridControlRouter;
    method Action set_location(Location location);
    interface Vector#(3, OrdinaryHybridControlPlane) planes;
endinterface

function UInt#(32) ordinary_hybridControlPort(HybridControl f);
    UInt#(32) port = 4;
    case (f.tag)
        HGrant, HFenceResponse, HCloseResponse, HEndpointResponse:
            port = zeroExtend(f.key.source_port);
        HEndpointRequest, HInitialMode, HEndpointTerminate:
            port = zeroExtend(f.key.target_port.pid);
        default: port = 4;
    endcase
    return port;
endfunction

(* synthesize *)
module mkOrdinaryHybridControlPlane#(Location initial_location, Bool reverse_path)(OrdinaryHybridControlPlane);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    staticAssert(valueOf(HybridControlDepth) >= 2, "Hybrid control queues need depth >= 2 for sustained service");
    Vector#(HybridControlPorts, FIFOF#(HybridControlPayload)) queues <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(HybridControlPorts, RWire#(HybridControlPayload)) heads <- replicateM(mkRWire);
    Vector#(HybridControlPorts, Vector#(HybridControlPorts, Wire#(Bool))) eligible <- replicateM(replicateM(mkDWire(False)));
    Vector#(HybridControlPorts, RWire#(UInt#(4))) chosen <- replicateM(mkRWire);
    Vector#(HybridControlPorts, RWire#(HybridControlPayload)) outputs <- replicateM(mkRWire);
    Vector#(HybridControlPorts, PulseWire) accepted <- replicateM(mkPulseWire);
    Vector#(4, PulseWire) mesh_dequeued <- replicateM(mkPulseWire);
    Vector#(HybridControlPorts, Reg#(UInt#(4))) turn <- replicateM(mkReg(0));
    Wire#(Bit#(4)) mesh_permissions <- mkDWire(0);
    Wire#(Bit#(5)) local_permissions <- mkDWire(0);
    for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
        rule snapshot;
            let word = queues[i].first;
            HybridControl f = unpack(zeroExtend(word));
            UInt#(32) source_port = zeroExtend(f.key.source_port);
            UInt#(32) target_port = zeroExtend(f.key.target_port.pid);
            if (source_port >= 4 || target_port >= 4) begin
                $display("FATAL hybrid control endpoint port outside four-port unit"); $finish(1);
            end else heads[i].wset(word);
        endrule
        rule dequeue;
            Bool take = False;
            for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
                if (chosen[o].wget matches tagged Valid .index)
                    take = take || (index == fromInteger(i) && accepted[o]);
            if (take) begin
                queues[i].deq;
                if (i < valueOf(4)) mesh_dequeued[i].send;
            end
        endrule
    end
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1) begin
        for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
            rule candidate;
                let head = heads[i].wget;
                HybridControl f = unpack(zeroExtend(fromMaybe(?, head)));
                let route = hybridControlRoute(here, f.target, f.target_upper, reverse_path != f.key.route_yx);
                Bool can_take = False;
                if (o < valueOf(4))
                    can_take = route == unpack(fromInteger(o)) && mesh_permissions[o] == 1;
                else
                    can_take = route == HLocal && ordinary_hybridControlPort(f) == fromInteger(o - valueOf(4)) &&
                               local_permissions[o - valueOf(4)] == 1;
                eligible[o][i] <= isValid(head) && can_take;
            endrule
        end
        rule arbitrate;
            Bit#(HybridControlPorts) mask = 0;
            Bit#(HybridControlPorts) later = 0;
            for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
                mask[i] = pack(eligible[o][i]);
                later[i] = mask[i] & pack(fromInteger(i) >= turn[o]);
            end
            let candidates = later == 0 ? mask : later;
            if (candidates != 0) chosen[o].wset(countZerosLSB(candidates));
        endrule
        rule select_payload (chosen[o].wget matches tagged Valid .index);
            Vector#(HybridControlPorts, HybridControlPayload) values = newVector;
            for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) values[i] = fromMaybe(?, heads[i].wget);
            outputs[o].wset(values[index]);
        endrule
        rule rotate (accepted[o] &&& chosen[o].wget matches tagged Valid .index);
            turn[o] <= index == fromInteger(valueOf(HybridControlPorts) - 1) ? 0 : index + 1;
        endrule
    end
    Vector#(HybridControlPorts, SendCommit#(HybridControlPayload)) sends = newVector;
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
        sends[o] = interface SendCommit;
            method HybridControlPayload dataout if (isValid(outputs[o].wget));
                return fromMaybe(?, outputs[o].wget);
            endmethod
            method Action ack;
                accepted[o].send;
            endmethod
        endinterface;
    // Strip only the reserved external padding. Meaningful encoded bits
    // remain opaque through storage and arbitration, with no tag repacking.
    Vector#(4, FIFOF#(HybridControlWord)) mesh_queues = newVector;
    Vector#(4, SendCommit#(HybridControlWord)) mesh_sends = newVector;
    for (Integer p=0; p<valueOf(4); p=p+1) begin
        mesh_queues[p] = interface FIFOF;
            method Action enq(HybridControlWord value); queues[p].enq(truncate(value)); endmethod
            method HybridControlWord first = zeroExtend(queues[p].first);
            method Action deq; queues[p].deq; endmethod
            method Action clear; queues[p].clear; endmethod
            method Bool notEmpty = queues[p].notEmpty;
            method Bool notFull = queues[p].notFull;
        endinterface;
        mesh_sends[p] = interface SendCommit;
            method HybridControlWord dataout = zeroExtend(sends[p].dataout);
            method Action ack; sends[p].ack; endmethod
        endinterface;
    end
    // Decode only at controller-local ports; transit payloads stay opaque.
    Vector#(5, FIFOF#(HybridControl)) local_queues = newVector;
    Vector#(5, SendCommit#(HybridControl)) local_sends = newVector;
    for (Integer p=0; p<5; p=p+1) begin
        Integer lp = p + valueOf(4);
        local_queues[p] = interface FIFOF;
            method Action enq(HybridControl value); queues[lp].enq(truncate(pack(value))); endmethod
            method HybridControl first = unpack(zeroExtend(queues[lp].first));
            method Action deq; queues[lp].deq; endmethod
            method Action clear; queues[lp].clear; endmethod
            method Bool notEmpty = queues[lp].notEmpty;
            method Bool notFull = queues[lp].notFull;
        endinterface;
        local_sends[p] = interface SendCommit;
            method HybridControl dataout = unpack(zeroExtend(sends[lp].dataout));
            method Action ack; sends[lp].ack; endmethod
        endinterface;
    end
    method Action set_location(Location location) if(!isValid(relocated));
        relocated<=tagged Valid location;
    endmethod
    interface mesh_in = mesh_queues;
    interface local_in = local_queues;
    interface mesh_out = mesh_sends;
    interface local_out = local_sends;
    method Action mesh_ready(Bit#(4) mask); mesh_permissions <= mask; endmethod
    method Action local_ready(Bit#(5) mask); local_permissions <= mask; endmethod
    method Bit#(4) mesh_returned;
        Bit#(4) mask = 0;
        for (Integer d = 0; d < valueOf(4); d = d + 1) mask[d] = pack(mesh_dequeued[d]);
        return mask;
    endmethod
endmodule

module mkOrdinaryHybridControlRouter#(Location here)(OrdinaryHybridControlRouter);
    Vector#(3, OrdinaryHybridControlPlane) networks = newVector;
    networks[0] <- mkOrdinaryHybridControlPlane(here, False);
    networks[1] <- mkOrdinaryHybridControlPlane(here, True);
    networks[2] <- mkOrdinaryHybridControlPlane(here, False);
    method Action set_location(Location location);
        for(Integer c=0;c<3;c=c+1) networks[c].set_location(location);
    endmethod
    interface planes = networks;
endmodule
endpackage
