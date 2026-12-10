package OrdinaryHybridVCTransportNode;
import Vector::*;
import ConfigReg::*;
import FIFOF::*;
import GetPut::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import OrdinaryHybridVCNode::*;
import OrdinaryHybridVCRouter::*;
import OrdinaryHybridVCControl::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;

typedef struct {
    HybridCounter private_tokens;
    HybridCounter e2e_tokens;
} OrdinaryHybridDeliveryStats deriving(Bits,Eq,FShow);

interface OrdinaryHybridTransportNode#(numeric type source_slots);
    // Atomic, one-time identity change through synthesized components before traffic.
    method Action set_location(Location location);
    // Mesh edges belong to the enclosing fabric. Local data/control ports and
    // setup command/event ports are wired exclusively by this composition.
    interface OrdinaryHybridVCNode#(source_slots) fabric;
    // Application side: source open/put/response/idle, destination requests/
    // endpoint_response/data_out/idle. Network-side methods are owned below.
    interface Vector#(4,HybridSourceEndpoint) sources;
    interface Vector#(4,HybridDestinationEndpoint#(source_slots)) destinations;
    // Source/destination data-connection lifetimes only. Transit payload,
    // reservations, setup/control and raw termination may remain in flight.
    // This is not fabric quiescence and must not determine global shutdown.
    method Bool endpoints_idle;
    // Cumulative committed destination arrivals, including ordered end tokens.
    // Eight counters/node add512 metadata bits, never payload capacity.
`ifndef RTL_FREEZE
    method Vector#(4,OrdinaryHybridDeliveryStats) delivery_stats;
    method OrdinaryHybridDeliveryStats delivered(PortID port);
`endif
endinterface

// No extra storage. Accept pre-instantiated components so callers can choose
// synthesis boundaries independently of the topology's source-port bound.
module mkOrdinaryHybridTransportNodeWithEndpoints#(OrdinaryHybridVCNode#(source_slots) node,
    Vector#(4,HybridSourceEndpoint) source,
    Vector#(4,HybridDestinationEndpoint#(source_slots)) destination)
    (OrdinaryHybridTransportNode#(source_slots));
`ifndef RTL_FREEZE
    Vector#(4,Reg#(OrdinaryHybridDeliveryStats)) counts <- replicateM(mkConfigReg(OrdinaryHybridDeliveryStats{private_tokens:0,e2e_tokens:0}));
`endif
    rule destination_permissions;
        Bit#(4) mask=0;
        Bit#(4) markers=0;
        Vector#(4,Maybe#(HybridConnectionID)) owners=newVector;
        for(Integer p=0;p<4;p=p+1) begin
            mask[p]=pack(destination[p].ready);
            markers[p]=pack(destination[p].marker_ready);
            owners[p]=destination[p].active_connection;
        end
        node.data.destination_ready(mask);
        node.data.destination_markers(markers);
        node.data.destination_owners(owners);
    endrule
    for(Integer c=0;c<3;c=c+1) begin
        rule endpoint_permissions;
            Bit#(4) mask=0;
            for(Integer p=0;p<4;p=p+1)
                mask[p]=pack(c==1 ? source[p].network_in.notFull : destination[p].network_in[c].notFull);
            node.endpoint_permissions[c].put(mask);
        endrule
    end
    for(Integer p=0;p<4;p=p+1) begin
        rule source_drain_state;
            source[p].injection_drained(!node.data.local_in[p].notEmpty);
        endrule
        rule inject_payload;
            let flit=source[p].data_out.dataout;
            node.data.local_in[p].enq(flit);
            source[p].data_out.ack;
        endrule
        rule deliver_payload;
            let flit=node.data.local_out[p].dataout;
            destination[p].put(flit);
            node.data.local_out[p].ack;
`ifndef RTL_FREEZE
            let next=counts[p];
            if(flit.kind!=HData) noAction;
            else if(flit.private_mode) begin
                if(next.private_tokens==maxBound) begin $display("FATAL hybrid private delivery counter overflow"); $finish(1); end
                next.private_tokens=next.private_tokens+1;
            end else begin
                if(next.e2e_tokens==maxBound) begin $display("FATAL hybrid E2E delivery counter overflow"); $finish(1); end
                next.e2e_tokens=next.e2e_tokens+1;
            end
            counts[p]<=next;
`endif
        endrule
        rule setup_request;
            node.source_commands[p].enq(source[p].setup_commands.first);
            source[p].setup_commands.deq;
        endrule
        rule setup_response;
            source[p].setup_events.enq(node.source_events[p].first);
            node.source_events[p].deq;
        endrule
        // Source requests travel XY in class0. Its independent addressed mode,
        // fence and close requests travel XY in class2. Destination replies use
        // class1 YX, with no request FIFO feeding itself through a local loop.
        rule source_control;
            let c=source[p].network_out.first;
            if(c.tag==HEndpointRequest || c.tag==HEndpointTerminate)
                node.control.planes[0].local_in[p].enq(c);
            else node.control.planes[2].local_in[p].enq(c);
            source[p].network_out.deq;
        endrule
        rule destination_control;
            node.control.planes[1].local_in[p].enq(destination[p].network_out.first);
            destination[p].network_out.deq;
        endrule
        for(Integer c=0;c<3;c=c+1) begin
            rule deliver_control;
                let f=node.control.planes[c].local_out[p].dataout;
                if(c==1) source[p].network_in.enq(f);
                else destination[p].network_in[c].enq(f);
                node.control.planes[c].local_out[p].ack;
            endrule
        end
    end
    method Action set_location(Location location);
        node.set_location(location);
        for(Integer p=0;p<4;p=p+1) begin
            source[p].set_location(location);
            destination[p].set_location(location);
        end
    endmethod
    interface fabric=node;
    interface sources=source;
    interface destinations=destination;
    method Bool endpoints_idle;
        Bool result=True;
        for(Integer p=0;p<4;p=p+1) result=result && source[p].idle && destination[p].idle;
        return result;
    endmethod
`ifndef RTL_FREEZE
    method Vector#(4,OrdinaryHybridDeliveryStats) delivery_stats = readVReg(counts);
    method OrdinaryHybridDeliveryStats delivered(PortID port);
        Vector#(4,OrdinaryHybridDeliveryStats) values=readVReg(counts);
        return values[port];
    endmethod
`endif
endmodule

module mkOrdinaryHybridTransportNodeWithFabric#(Location here, OrdinaryHybridVCNode#(source_slots) node,
    Integer window)(OrdinaryHybridTransportNode#(source_slots))
    provisos(Add#(1,spare,source_slots));
    Vector#(4,HybridSourceEndpoint) source=newVector;
    Vector#(4,HybridDestinationEndpoint#(source_slots)) destination=newVector;
    for(Integer p=0;p<4;p=p+1) begin
        source[p] <- mkHybridSourceEndpoint(here,fromInteger(p));
        destination[p] <- mkHybridDestinationEndpoint(here,fromInteger(p),window);
    end
    let transport <- mkOrdinaryHybridTransportNodeWithEndpoints(node,source,destination);
    return transport;
endmodule
endpackage
