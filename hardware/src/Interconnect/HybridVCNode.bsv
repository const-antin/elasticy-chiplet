`ifdef HYBRID_STREAMING_SETUP
package HybridVCNode;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCControl::*;
import HybridVCSetup::*;

interface HybridVCNode#(numeric type pending_capacity);
    // Call once before traffic, together with attached endpoint relocation.
    method Action set_location(Location location);
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
    // Parent may enqueue local_in and consume local_out, and wire the mesh.
    // set_binding is owned exclusively by this node's setup controller.
    interface HybridVCRouterCore data;
    // Local port4 and local_ready are owned here. Parent uses endpoint local
    // ports0..3, mesh interfaces, mesh_ready, and endpoint_permissions below.
    interface HybridControlRouter control;
    interface Vector#(3, Put#(Bit#(4))) endpoint_permissions;
    interface Vector#(4, FIFOF#(HybridControl)) source_commands;
    interface Vector#(4, FIFOF#(HybridControl)) source_events;
endinterface

// Composition adds no payload or management FIFO. Existing bounded component
// queues are connected directly; bindings are ACKed only when applied.
module mkHybridVCNodeWithSetup#(Location here, HybridSetupNode#(pending_capacity) setup)
    (HybridVCNode#(pending_capacity));
    HybridVCRouterCore router <- mkHybridVCRouterCore(here);
    HybridControlRouter management <- mkHybridControlRouter(here);
    Vector#(3, Wire#(Bit#(4))) endpoint_ready <- replicateM(mkDWire(0));
    // Streaming setup owns allocation; the old setup controller receives no
    // requests and must never write a binding.
    for(Integer c=0;c<3;c=c+1) begin
        rule local_permissions;
            management.planes[c].local_ready({1'b1,endpoint_ready[c]});
        endrule
    end
    rule inject_stream_request;
        let c <- router.stream_requests.get;
        if(c.tag==HEndpointRequest) management.planes[0].local_in[4].enq(c);
        else management.planes[2].local_in[4].enq(c);
    endrule
    rule receive_stream_response;
        let c=management.planes[1].local_out[4].dataout;
        router.stream_response(c);
        management.planes[1].local_out[4].ack;
    endrule
    rule release_stream_allocations;
        let c <- management.planes[1].completions.get;
        router.stream_complete(c);
    endrule
    Vector#(3, Put#(Bit#(4))) permission_ports=newVector;
    for(Integer c=0;c<3;c=c+1)
        permission_ports[c]=interface Put;
            method Action put(Bit#(4) mask); endpoint_ready[c]<=mask; endmethod
        endinterface;
    method Action set_location(Location location);
        router.set_location(location);
        management.set_location(location);
        setup.set_location(location);
    endmethod
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
        setup.set_ctx_demand(incoming, ctx, count);
    endmethod
    interface data=router;
    interface control=management;
    interface endpoint_permissions=permission_ports;
    interface source_commands=setup.source_commands;
    interface source_events=setup.source_events;
endmodule

module mkHybridVCNode#(Location here)(HybridVCNode#(pending_capacity))
    provisos(Add#(1, spare, pending_capacity));
    HybridSetupNode#(pending_capacity) setup <- mkHybridSetupNode(here);
    let node <- mkHybridVCNodeWithSetup(here,setup);
    return node;
endmodule
endpackage

`else
package HybridVCNode;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCControl::*;
import HybridVCSetup::*;

interface HybridVCNode#(numeric type pending_capacity);
    // Call once before traffic, together with attached endpoint relocation.
    method Action set_location(Location location);
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
    // Parent may enqueue local_in and consume local_out, and wire the mesh.
    // set_binding is owned exclusively by this node's setup controller.
    interface HybridVCRouterCore data;
    // Local port4 and local_ready are owned here. Parent uses endpoint local
    // ports0..3, mesh interfaces, mesh_ready, and endpoint_permissions below.
    interface HybridControlRouter control;
    interface Vector#(3, Put#(Bit#(4))) endpoint_permissions;
    interface Vector#(4, FIFOF#(HybridControl)) source_commands;
    interface Vector#(4, FIFOF#(HybridControl)) source_events;
endinterface

// Composition adds no payload or management FIFO. Existing bounded component
// queues are connected directly; bindings are ACKed only when applied.
module mkHybridVCNodeWithSetupAndPhase#(Integer phase, Location here, HybridSetupNode#(pending_capacity) setup)
    (HybridVCNode#(pending_capacity));
    HybridVCRouterCore router;
    if (phase%2==0) router <- mkHybridVCRouterCore(here);
    else router <- mkHybridVCRouterBypassCore(here);
    HybridControlRouter management <- mkHybridControlRouter(here);
    Vector#(3, Wire#(Bit#(4))) endpoint_ready <- replicateM(mkDWire(0));
    for(Integer c=0;c<3;c=c+1) begin
        rule local_permissions;
            management.planes[c].local_ready({pack(setup.network_in[c].notFull),endpoint_ready[c]});
        endrule
        rule inject_management;
            management.planes[c].local_in[4].enq(setup.network_out[c].first);
            setup.network_out[c].deq;
        endrule
        rule receive_management;
            let f=management.planes[c].local_out[4].dataout;
            setup.network_in[c].enq(f);
            management.planes[c].local_out[4].ack;
        endrule
    end
    rule apply_binding;
        let update=setup.binding_update.dataout;
        router.set_binding(update.incoming,update.vc,update.change);
        setup.binding_update.ack;
    endrule
    Vector#(3, Put#(Bit#(4))) permission_ports=newVector;
    for(Integer c=0;c<3;c=c+1)
        permission_ports[c]=interface Put;
            method Action put(Bit#(4) mask); endpoint_ready[c]<=mask; endmethod
        endinterface;
    method Action set_location(Location location);
        router.set_location(location);
        management.set_location(location);
        setup.set_location(location);
    endmethod
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
        setup.set_ctx_demand(incoming, ctx, count);
    endmethod
    interface data=router;
    interface control=management;
    interface endpoint_permissions=permission_ports;
    interface source_commands=setup.source_commands;
    interface source_events=setup.source_events;
endmodule

// Compatibility constructor for isolated routers and explicitly pipelined nodes.
// Mesh compositions use WithSetupAndPhase and alternate phase on adjacent nodes.
module mkHybridVCNodeWithSetup#(Location here, HybridSetupNode#(pending_capacity) setup)
    (HybridVCNode#(pending_capacity));
    let node <- mkHybridVCNodeWithSetupAndPhase(0,here,setup);
    return node;
endmodule

module mkHybridVCNode#(Location here)(HybridVCNode#(pending_capacity))
    provisos(Add#(1, spare, pending_capacity));
    HybridSetupNode#(pending_capacity) setup <- mkHybridSetupNode(here);
    let node <- mkHybridVCNodeWithSetup(here,setup);
    return node;
endmodule
endpackage
`endif
