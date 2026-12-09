package HybridSystemFabric;
import Vector::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import HybridVCTypes::*;
import HybridVCSetup::*;
import HybridVCSetupPending::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
`ifdef HYBRID_HIERARCHICAL
import HybridUpperVCTransportNode::*;
import HybridUpperVCNode::*;
import HybridUpperVCSetup::*;
`endif

// Four directional ingress links, each with twenty local waiting records.
// This is setup metadata, separate from the 20-entry connection tables.
// Overflow falls back to end-to-end mode with source-managed retry.
// The hierarchy adds one local-contending gateway, not fabric-wide sources.
typedef TMul#(HybridMeshPorts, HybridDestinationConnections) HybridSystemSourceSlots;
`ifdef DAM_SPLIT_LOWER
typedef HETERO_IC_WIDTH HybridLocalWidth;
`elsif DAM_PARTITION_LOCAL
typedef HETERO_IC_WIDTH HybridLocalWidth;
`elsif HYBRID_HIERARCHICAL
typedef TSub#(HETERO_IC_WIDTH,1) HybridLocalWidth;
`else
typedef HETERO_IC_WIDTH HybridLocalWidth;
`endif

(* synthesize *)
module mkHybridSystemPending(HybridSetupPending#(HybridSystemSourceSlots));
    let pending <- mkHybridSetupPending;
    return pending;
endmodule

(* synthesize *)
module mkHybridSystemSetup#(Location here)(HybridSetupNode#(HybridSystemSourceSlots));
    HybridSetupPending#(HybridSystemSourceSlots) pending <- mkHybridSystemPending;
    let setup <- mkHybridSetupNodeWithPending(here, pending);
    return setup;
endmodule

`ifdef HYBRID_HIERARCHICAL
// Match the local router's synthesis boundary. Inlining the setup allocator
// into the full fabric can make an always-ready binding ACK inherit conflicts
// from unrelated external routing rules; the accepted pulse must never be lost.
(* synthesize *)
module mkHybridSystemUpperSetup#(Location here)(HybridUpperSetupNode#(HybridSystemSourceSlots));
    HybridSetupPending#(HybridSystemSourceSlots) pending <- mkHybridSystemPending;
    let setup <- mkHybridUpperSetupNodeWithPending(here, pending);
    return setup;
endmodule
`endif

(* synthesize *)
module mkHybridSystemSource#(Location here, PortID port)(HybridSourceEndpoint);
    let source <- mkHybridSourceEndpoint(here, port);
    return source;
endmodule

(* synthesize *)
module mkHybridSystemDestination#(Location here, PortID port)
    (HybridDestinationEndpoint#(HybridSystemSourceSlots));
    let destination <- mkHybridDestinationEndpoint(here, port,
        min(14, valueOf(HybridDestinationSlots)));
    return destination;
endmodule

// Compile the repeated router/endpoint wiring once instead of flattening its
// internal rules and schedule into every site of the chiplet. This boundary
// adds no registers, FIFOs, credits, or protocol stages.
(* synthesize *)
module mkHybridSystemTransport#(Location here)
    (HybridTransportNode#(HybridSystemSourceSlots));
    let setup <- mkHybridSystemSetup(here);
    let router <- mkHybridVCNodeWithSetup(here, setup);
    Vector#(4,HybridSourceEndpoint) sources = newVector;
    Vector#(4,HybridDestinationEndpoint#(HybridSystemSourceSlots)) destinations = newVector;
    for(Integer p=0; p<4; p=p+1) begin
        sources[p] <- mkHybridSystemSource(here, fromInteger(p));
        destinations[p] <- mkHybridSystemDestination(here, fromInteger(p));
    end
    let transport <- mkHybridTransportNodeWithEndpoints(router,sources,destinations);
    return transport;
endmodule

`ifdef HYBRID_HIERARCHICAL
`ifndef DAM_SPLIT_LOWER
`ifndef DAM_PARTITION_LOCAL
`define HYBRID_FABRIC_INLINE_UPPER
`endif
`endif
`endif
interface HybridSystemFabric;
    method Action set_location(Location offset);
    interface Vector#(HETERO_IC_HEIGHT, Vector#(HETERO_IC_WIDTH,
        HybridTransportNode#(HybridSystemSourceSlots))) nodes;
    interface HybridMeshEdges#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT) edges;
`ifdef HYBRID_FABRIC_INLINE_UPPER
    interface HybridUpperTransportNode#(HybridSystemSourceSlots) collective;
`endif
endinterface

module mkHybridSystemFabric#(Location offset)(HybridSystemFabric);
    Vector#(HETERO_IC_HEIGHT, Vector#(HybridLocalWidth,
        HybridVCNode#(HybridSystemSourceSlots))) routers = newVector;
    Vector#(HETERO_IC_HEIGHT, Vector#(HETERO_IC_WIDTH,
        HybridTransportNode#(HybridSystemSourceSlots))) transport = newVector;
    for(Integer y=0; y<valueOf(HETERO_IC_HEIGHT); y=y+1) begin
        // Explicit rows and a direct local alias avoid the observed BSC
        // elaboration blow-up while constructing this interface matrix.
        routers[y] = newVector;
        transport[y] = newVector;
        for(Integer x=0; x<valueOf(HybridLocalWidth); x=x+1) begin
            Location here = Location{x:offset.x+fromInteger(x), y:offset.y+fromInteger(y)};
            let local_transport <- mkHybridSystemTransport(here);
            transport[y][x] = local_transport;
            routers[y][x] = local_transport.fabric;
        end
    end
`ifdef HYBRID_FABRIC_INLINE_UPPER
    Location upper_location=Location{x:offset.x+fromInteger(valueOf(HybridLocalWidth)),y:offset.y};
    let upper_setup <- mkHybridSystemUpperSetup(upper_location);
    let upper_router <- mkHybridUpperVCNodeWithSetup(upper_location,upper_setup);
    Vector#(12,HybridSourceEndpoint) upper_sources=newVector;
    Vector#(12,HybridDestinationEndpoint#(HybridSystemSourceSlots)) upper_destinations=newVector;
    for(Integer p=0;p<12;p=p+1) begin
        upper_sources[p] <- mkHybridSystemSource(upper_location,fromInteger(p));
        upper_destinations[p] <- mkHybridSystemDestination(upper_location,fromInteger(p));
    end
    let upper_transport <- mkHybridUpperTransportNodeWithEndpoints(upper_router,upper_sources,upper_destinations);
    // Only row zero of the reserved column is a placeable resource. Aliases in
    // other rows fill the fixed interface matrix, never additional endpoints.
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
        transport[y][valueOf(HybridLocalWidth)]=transport[y][0];
    let hierarchy <- mkHybridLargeHierarchyConnections(routers,upper_router);
    // Keep the stable boundary ABI. Only lane zero on each side carries
    // package traffic; other lanes face unused local-mesh perimeter ports.
    Vector#(HETERO_IC_HEIGHT,HybridMeshEdge) left=newVector;
    Vector#(HETERO_IC_HEIGHT,HybridMeshEdge) right=newVector;
    Vector#(HETERO_IC_WIDTH,HybridMeshEdge) top=newVector;
    Vector#(HETERO_IC_WIDTH,HybridMeshEdge) bottom=newVector;
    left[0]=hierarchy.upper_edges.left[0];right[0]=hierarchy.upper_edges.right[0];
    top[0]=hierarchy.upper_edges.top[0];bottom[0]=hierarchy.upper_edges.bottom[0];
    for(Integer y=1;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        left[y]=hierarchy.local_edges.left[y];right[y]=hierarchy.local_edges.right[y];
    end
    for(Integer x=1;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
        top[x]=hierarchy.local_edges.top[x-1];bottom[x]=hierarchy.local_edges.bottom[x-1];
    end
`else
    let mesh <- mkHybridVCMeshConnections(routers);
`endif
    method Action set_location(Location new_offset);
        for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
            for(Integer x=0;x<valueOf(HybridLocalWidth);x=x+1)
                transport[y][x].set_location(Location{x:new_offset.x+fromInteger(x),y:new_offset.y+fromInteger(y)});
`ifdef HYBRID_FABRIC_INLINE_UPPER
        upper_transport.set_location(Location{x:new_offset.x+fromInteger(valueOf(HybridLocalWidth)),y:new_offset.y});
`endif
    endmethod
    interface nodes = transport;
`ifdef HYBRID_FABRIC_INLINE_UPPER
    interface collective = upper_transport;
`endif
`ifdef HYBRID_FABRIC_INLINE_UPPER
    interface HybridMeshEdges edges;
        interface left=left;interface right=right;interface top=top;interface bottom=bottom;
        interface gateway=hierarchy.upper_edges.gateway;
    endinterface
`else
    interface edges = mesh;
`endif
endmodule
endpackage
