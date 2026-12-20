`ifdef HYBRID_STREAMING_SETUP
package HybridVCControl;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;

typedef TAdd#(HybridMeshPorts, 5) HybridControlPorts;

// Separate bounded networks, not merely priority tags in a shared FIFO.
// 0: forward setup XY; 1: reverse-path completion YX; 2: addressed events XY.
// Local ports 0..3 are endpoint accounting; port 4 is local allocation control.
interface HybridControlPlane;
    // Optional once before enqueuing control; constructor remains the fallback.
    method Action set_location(Location location);
    interface Vector#(HybridMeshPorts, FIFOF#(HybridControl)) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridControl)) mesh_out;
    interface Vector#(5, FIFOF#(HybridControl)) local_in;
    interface Vector#(5, SendCommit#(HybridControl)) local_out;
    // Supply permission masks every cycle; omitted calls permit no transfer.
    method Action mesh_ready(Bit#(HybridMeshPorts) mask);
    method Action local_ready(Bit#(5) mask);
    // Registered boundaries use these committed receiving-bank dequeue
    // pulses. External owners may enqueue mesh_in, never dequeue/clear it.
    method Bit#(HybridMeshPorts) mesh_returned;
    interface Get#(HybridControl) completions;
endinterface

interface HybridControlRouter;
    method Action set_location(Location location);
    interface Vector#(3, HybridControlPlane) planes;
endinterface

function UInt#(32) hybridControlPort(HybridControl f);
    UInt#(32) port = 4;
    case (f.tag)
        HGrant, HFenceResponse, HCloseResponse, HEndpointResponse:
            port = zeroExtend(f.key.source_port);
        HFenceRequest, HCloseRequest, HEndpointRequest, HInitialMode, HEndpointTerminate:
            port = zeroExtend(f.key.target_port.pid);
        default: port = 4;
    endcase
    return port;
endfunction

(* synthesize *)
module mkHybridControlPlane#(Location initial_location, Bool reverse_path)(HybridControlPlane);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    staticAssert(valueOf(HybridControlDepth) >= 2, "Hybrid control queues need depth >= 2 for sustained service");
    Vector#(HybridControlPorts, FIFOF#(HybridControl)) queues <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(HybridControlPorts, RWire#(HybridControl)) heads <- replicateM(mkRWire);
    Vector#(HybridControlPorts, Vector#(HybridControlPorts, Wire#(Bool))) eligible <- replicateM(replicateM(mkDWire(False)));
    Vector#(HybridControlPorts, RWire#(UInt#(4))) chosen <- replicateM(mkRWire);
    Vector#(HybridControlPorts, RWire#(HybridControl)) outputs <- replicateM(mkRWire);
    Vector#(HybridControlPorts, PulseWire) accepted <- replicateM(mkPulseWire);
    Vector#(HybridMeshPorts, PulseWire) mesh_dequeued <- replicateM(mkPulseWire);
    Vector#(HybridControlPorts, Reg#(UInt#(4))) turn <- replicateM(mkReg(0));
    Wire#(Bit#(HybridMeshPorts)) mesh_permissions <- mkDWire(0);
    Wire#(Bit#(5)) local_permissions <- mkDWire(0);
    Vector#(HybridControlPorts,FIFOF#(HybridControl)) completion_queues <- replicateM(mkUGSizedFIFOF(2));
    RWire#(UInt#(TLog#(HybridControlPorts))) completion_choice <- mkRWire;
    rule choose_completion;
        Bit#(HybridControlPorts) mask=0;
        for(Integer o=0;o<valueOf(HybridControlPorts);o=o+1)
            mask[o]=pack(completion_queues[o].notEmpty);
        if(mask!=0) completion_choice.wset(truncate(countZerosLSB(mask)));
    endrule
    for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
        rule snapshot;
            let f = queues[i].first;
            UInt#(32) source_port = zeroExtend(f.key.source_port);
            UInt#(32) target_port = zeroExtend(f.key.target_port.pid);
            if (source_port >= fromInteger(valueOf(MaxEndpointPorts)) || target_port >= fromInteger(valueOf(MaxEndpointPorts))) begin
                $display("FATAL hybrid control endpoint port outside endpoint address range"); $finish(1);
            end else heads[i].wset(f);
        endrule
        rule dequeue;
            Bool take = False;
            for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
                if (chosen[o].wget matches tagged Valid .index)
                    take = take || (index == fromInteger(i) && accepted[o]);
            if (take) begin
                queues[i].deq;
                if (i < valueOf(HybridMeshPorts)) mesh_dequeued[i].send;
            end
        endrule
    end
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1) begin
        for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
            rule candidate;
                let head = heads[i].wget;
                let f = fromMaybe(?, head);
                let route = hybridControlRoute(here, f.target, f.target_upper, reverse_path != f.key.route_yx);
                Bool can_take = False;
                if (o < valueOf(HybridMeshPorts))
                    can_take = route == unpack(fromInteger(o)) && mesh_permissions[o] == 1;
                else
                    can_take = route == HLocal && hybridControlPort(f) == fromInteger(o - valueOf(HybridMeshPorts)) &&
                               local_permissions[o - valueOf(HybridMeshPorts)] == 1;
                eligible[o][i] <= isValid(head) && can_take && (f.tag!=HCloseResponse || completion_queues[o].notFull);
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
            Vector#(HybridControlPorts, HybridControl) values = newVector;
            for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) values[i] = fromMaybe(?, heads[i].wget);
            outputs[o].wset(values[index]);
        endrule
        rule rotate (accepted[o] &&& chosen[o].wget matches tagged Valid .index);
            turn[o] <= index == fromInteger(valueOf(HybridControlPorts)-1) ? 0 : index + 1;
        endrule
    end
    Vector#(HybridControlPorts, SendCommit#(HybridControl)) sends = newVector;
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
        sends[o] = interface SendCommit;
            method HybridControl dataout if (isValid(outputs[o].wget));
                return fromMaybe(?, outputs[o].wget);
            endmethod
            method Action ack;
                let f=fromMaybe(?,outputs[o].wget);
                if(f.tag==HCloseResponse) completion_queues[o].enq(f);
                accepted[o].send;
            endmethod
        endinterface;
    method Action set_location(Location location) if(!isValid(relocated));
        relocated<=tagged Valid location;
    endmethod
    interface Get completions;
        method ActionValue#(HybridControl) get if(isValid(completion_choice.wget));
            let selected=fromMaybe(?,completion_choice.wget);
            Vector#(HybridControlPorts,HybridControl) values=newVector;
            for(Integer o=0;o<valueOf(HybridControlPorts);o=o+1)
                values[o]=completion_queues[o].first;
            for(Integer o=0;o<valueOf(HybridControlPorts);o=o+1)
                if(selected==fromInteger(o) && completion_queues[o].notEmpty) begin
                    completion_queues[o].deq;
                end
            return values[selected];
        endmethod
    endinterface
    interface mesh_in = take(queues);
    interface local_in = drop(queues);
    interface mesh_out = take(sends);
    interface local_out = drop(sends);
    method Action mesh_ready(Bit#(HybridMeshPorts) mask); mesh_permissions <= mask; endmethod
    method Action local_ready(Bit#(5) mask); local_permissions <= mask; endmethod
    method Bit#(HybridMeshPorts) mesh_returned;
        Bit#(HybridMeshPorts) mask = 0;
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) mask[d] = pack(mesh_dequeued[d]);
        return mask;
    endmethod
endmodule

module mkHybridControlRouter#(Location here)(HybridControlRouter);
    Vector#(3, HybridControlPlane) networks = newVector;
    networks[0] <- mkHybridControlPlane(here, False);
    networks[1] <- mkHybridControlPlane(here, True);
    networks[2] <- mkHybridControlPlane(here, False);
    method Action set_location(Location location);
        for(Integer c=0;c<3;c=c+1) networks[c].set_location(location);
    endmethod
    interface planes = networks;
endmodule
endpackage

`else
package HybridVCControl;
import Vector::*;
import FIFOF::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Parameters::*;
import HybridVCTypes::*;
typedef TAdd#(HybridMeshPorts, 5) HybridControlPorts;

// Separate bounded networks, not merely priority tags in a shared FIFO.
// 0: forward setup XY; 1: reverse-path completion YX; 2: addressed events XY.
// Local ports 0..3 are endpoint accounting; port 4 is local allocation control.
interface HybridControlPlane;
    // Optional once before enqueuing control; constructor remains the fallback.
    method Action set_location(Location location);
    interface Vector#(HybridMeshPorts, FIFOF#(HybridControlWord)) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridControlWord)) mesh_out;
    interface Vector#(5, FIFOF#(HybridControl)) local_in;
    interface Vector#(5, SendCommit#(HybridControl)) local_out;
    // Supply permission masks every cycle; omitted calls permit no transfer.
    method Action mesh_ready(Bit#(HybridMeshPorts) mask);
    method Action local_ready(Bit#(5) mask);
    // Registered boundaries use these committed receiving-bank dequeue
    // pulses. External owners may enqueue mesh_in, never dequeue/clear it.
    method Bit#(HybridMeshPorts) mesh_returned;
endinterface

interface HybridControlRouter;
    method Action set_location(Location location);
    interface Vector#(3, HybridControlPlane) planes;
endinterface

function UInt#(32) hybridControlPort(HybridControl f);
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
// same mesh/gateway port. Encoding that structurally removes U-turn mux paths.
function Bool legalControlTurn(Integer incoming, Integer output_port);
    return incoming >= valueOf(HybridMeshPorts) || output_port >= valueOf(HybridMeshPorts) ||
        incoming != output_port;
endfunction

(* synthesize *)
module mkHybridControlPlane#(Location initial_location, Bool reverse_path)(HybridControlPlane);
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
    Vector#(HybridMeshPorts, PulseWire) mesh_dequeued <- replicateM(mkPulseWire);
    Vector#(HybridControlPorts, Reg#(UInt#(4))) turn <- replicateM(mkReg(0));
    Wire#(Bit#(HybridMeshPorts)) mesh_permissions <- mkDWire(0);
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
                head_local_port[i].wset(truncate(hybridControlPort(f)));
            end
        endrule
        rule dequeue;
            Vector#(HybridControlPorts, Bool) takes = replicate(False);
            for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1)
                if (legalControlTurn(i, o))
                    takes[o] = isValid(chosen[o]) && accepted[o] && fromMaybe(0, chosen[o]) == fromInteger(i);
            if (pack(takes) != 0) begin
                queues[i].deq;
                if (i < valueOf(HybridMeshPorts)) mesh_dequeued[i].send;
            end
        endrule
    end
    for (Integer o = 0; o < valueOf(HybridControlPorts); o = o + 1) begin
        (* fire_when_enabled, no_implicit_conditions *)
        rule arbitrate;
            Vector#(HybridControlPorts, Bool) mask_v = replicate(False);
            Vector#(HybridControlPorts, Bool) later_v = replicate(False);
            for (Integer i = 0; i < valueOf(HybridControlPorts); i = i + 1) begin
                if (legalControlTurn(i, o)) begin
                    Bool valid = isValid(head_route[i].wget);
                    HybridDirection route = fromMaybe(HLocal, head_route[i].wget);
                    Bool can_take = False;
                    if (o < valueOf(HybridMeshPorts))
                        can_take = route == unpack(fromInteger(o)) && mesh_permissions[o] == 1;
                    else
                        can_take = route == HLocal &&
                                   fromMaybe(0, head_local_port[i].wget) == fromInteger(o - valueOf(HybridMeshPorts)) &&
                                   local_permissions[o - valueOf(HybridMeshPorts)] == 1;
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
                    if (legalControlTurn(i, o) && index == fromInteger(i))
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
    Vector#(HybridMeshPorts, FIFOF#(HybridControlWord)) mesh_queues = newVector;
    Vector#(HybridMeshPorts, SendCommit#(HybridControlWord)) mesh_sends = newVector;
    for (Integer p=0; p<valueOf(HybridMeshPorts); p=p+1) begin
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
        Integer lp = p + valueOf(HybridMeshPorts);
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
    method Action mesh_ready(Bit#(HybridMeshPorts) mask); mesh_permissions <= mask; endmethod
    method Action local_ready(Bit#(5) mask); local_permissions <= mask; endmethod
    method Bit#(HybridMeshPorts) mesh_returned;
        Bit#(HybridMeshPorts) mask = 0;
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) mask[d] = pack(mesh_dequeued[d]);
        return mask;
    endmethod
endmodule

module mkHybridControlRouter#(Location here)(HybridControlRouter);
    Vector#(3, HybridControlPlane) networks = newVector;
    networks[0] <- mkHybridControlPlane(here, False);
    networks[1] <- mkHybridControlPlane(here, True);
    networks[2] <- mkHybridControlPlane(here, False);
    method Action set_location(Location location);
        for(Integer c=0;c<3;c=c+1) networks[c].set_location(location);
    endmethod
    interface planes = networks;
endmodule
endpackage
`endif
