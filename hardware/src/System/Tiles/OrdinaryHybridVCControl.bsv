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

// Neither XY nor YX control routing (forward or reverse) ever U-turns on the
// same mesh port. Encoding that structurally removes U-turn mux paths.
function Bool legalOrdinaryControlTurn(Integer incoming, Integer output_port);
    return incoming >= valueOf(4) || output_port >= valueOf(4) ||
        incoming != output_port;
endfunction

(* synthesize *)
module mkOrdinaryHybridControlPlane#(Location initial_location, Bool reverse_path)(OrdinaryHybridControlPlane);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    staticAssert(valueOf(HybridControlDepth) >= 2, "Hybrid control queues need depth >= 2 for sustained service");
    Vector#(HybridControlPorts, FIFOF#(HybridControlPayload)) queues <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(HybridControlPorts, RWire#(HybridControlPayload)) heads <- replicateM(mkRWire);
    Vector#(HybridControlPorts, RWire#(HybridDirection)) head_route <- replicateM(mkRWire);
    Vector#(HybridControlPorts, RWire#(UInt#(4))) head_local_port <- replicateM(mkRWire);
    Vector#(HybridControlPorts, Wire#(Maybe#(UInt#(4)))) chosen <- replicateM(mkDWire(tagged Invalid));
    Vector#(HybridControlPorts, Wire#(Maybe#(HybridControlPayload))) outputs <- replicateM(mkDWire(tagged Invalid));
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
            if (source_port >= 12 || target_port >= 12) begin
                $display("FATAL hybrid control endpoint port outside 12-port unit"); $finish(1);
            end else begin
                heads[i].wset(word);
                head_route[i].wset(hybridControlRoute(here, f.target, f.target_upper, reverse_path != f.key.route_yx));
                head_local_port[i].wset(truncate(ordinary_hybridControlPort(f)));
            end
        endrule
        rule dequeue;
            Vector#(HybridControlPorts, Bool) takes = replicate(False);
            for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
                if (legalOrdinaryControlTurn(i, o))
                    takes[o] = isValid(chosen[o]) && accepted[o] && fromMaybe(0, chosen[o]) == fromInteger(i);
            if (pack(takes) != 0) begin
                queues[i].deq;
                if (i < valueOf(4)) mesh_dequeued[i].send;
            end
        endrule
    end
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1) begin
        (* fire_when_enabled, no_implicit_conditions *)
        rule arbitrate;
            Vector#(HybridControlPorts, Bool) mask_v = replicate(False);
            Vector#(HybridControlPorts, Bool) later_v = replicate(False);
            for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
                if (legalOrdinaryControlTurn(i, o)) begin
                    Bool valid = isValid(head_route[i].wget);
                    HybridDirection route = fromMaybe(HLocal, head_route[i].wget);
                    Bool can_take = False;
                    if (o < valueOf(4))
                        can_take = route == unpack(fromInteger(o)) && mesh_permissions[o] == 1;
                    else
                        can_take = route == HLocal &&
                                   fromMaybe(0, head_local_port[i].wget) == fromInteger(o - valueOf(4)) &&
                                   local_permissions[o - valueOf(4)] == 1;
                    Bool e = valid && can_take;
                    mask_v[i] = e;
                    later_v[i] = e && (fromInteger(i) >= turn[o]);
                end
            end
            Bit#(HybridControlPorts) mask = pack(mask_v);
            Bit#(HybridControlPorts) later = pack(later_v);
            let candidates = later == 0 ? mask : later;
            if (candidates != 0) chosen[o] <= tagged Valid truncate(countZerosLSB(candidates));
        endrule
        (* fire_when_enabled, no_implicit_conditions *)
        rule select_payload;
            if (chosen[o] matches tagged Valid .index) begin
                HybridControlPayload chosen_word = 0;
                for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1)
                    if (legalOrdinaryControlTurn(i, o) && index == fromInteger(i))
                        chosen_word = fromMaybe(0, heads[i].wget);
                outputs[o] <= tagged Valid chosen_word;
            end
        endrule
        (* fire_when_enabled, no_implicit_conditions *)
        rule rotate;
            if (accepted[o] &&& chosen[o] matches tagged Valid .index)
                turn[o] <= index == fromInteger(valueOf(HybridControlPorts) - 1) ? 0 : index + 1;
        endrule
    end
    Vector#(HybridControlPorts, SendCommit#(HybridControlPayload)) sends = newVector;
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
        sends[o] = interface SendCommit;
            method HybridControlPayload dataout if (outputs[o] matches tagged Valid .w);
                return w;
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
