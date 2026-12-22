package OrdinaryHybridVCNode;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import OrdinaryHybridVCRouter::*;
import OrdinaryHybridVCControl::*;
import OrdinaryHybridVCSetup::*;

interface OrdinaryHybridVCNode#(numeric type pending_capacity);
    // Call once before traffic, together with attached endpoint relocation.
    method Action set_location(Location location);
    // Program per-link route demand for context ctx before traffic starts.
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
    // Parent may enqueue local_in and consume local_out, and wire the mesh.
    // set_binding is owned exclusively by this node's setup controller.
    interface OrdinaryHybridVCRouterCore data;
    // Local port4 and local_ready are owned here. Parent uses endpoint local
    // ports0..3, mesh interfaces, mesh_ready, and endpoint_permissions below.
    interface OrdinaryHybridControlRouter control;
    interface Vector#(3, Put#(Bit#(4))) endpoint_permissions;
    interface Vector#(4, FIFOF#(HybridControl)) source_commands;
    interface Vector#(4, FIFOF#(HybridControl)) source_events;
endinterface

// Composition adds no payload or management FIFO. Existing bounded component
// queues are connected directly; bindings are ACKed only when applied.
module mkOrdinaryHybridVCNodeWithSetupAndPhase#(Integer phase, Location here, OrdinaryHybridSetupNode#(pending_capacity) setup)
    (OrdinaryHybridVCNode#(pending_capacity));
    OrdinaryHybridVCRouterCore router;
    if (phase%2==0) router <- mkOrdinaryHybridVCRouterCore(here);
    else router <- mkOrdinaryHybridVCRouterBypassCore(here);
    OrdinaryHybridControlRouter management <- mkOrdinaryHybridControlRouter(here);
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
module mkOrdinaryHybridVCNodeWithSetup#(Location here, OrdinaryHybridSetupNode#(pending_capacity) setup)
    (OrdinaryHybridVCNode#(pending_capacity));
    let node <- mkOrdinaryHybridVCNodeWithSetupAndPhase(0,here,setup);
    return node;
endmodule

module mkOrdinaryHybridVCNode#(Location here)(OrdinaryHybridVCNode#(pending_capacity))
    provisos(Add#(1, spare, pending_capacity));
    OrdinaryHybridSetupNode#(pending_capacity) setup <- mkOrdinaryHybridSetupNode(here);
    let node <- mkOrdinaryHybridVCNodeWithSetup(here,setup);
    return node;
endmodule
endpackage
