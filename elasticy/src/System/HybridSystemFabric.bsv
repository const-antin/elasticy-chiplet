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

// Every supported physical source port across every chip can be live at once.
// Empty mesh locations retain NIC capacity but do not create source units.
`ifdef HYBRID_SYSTEM_SOURCE_SLOTS
// Design-driven node classes can have different local resource counts. The
// builder supplies the total physical source-port bound across the design.
typedef `HYBRID_SYSTEM_SOURCE_SLOTS HybridSystemSourceSlots;
`else
typedef TMul#(TMul#(NUM_RESOURCES, NUM_PORTS), TMul#(CHIPS_X, CHIPS_Y)) HybridSystemSourceSlots;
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

interface HybridSystemFabric;
    method Action set_location(Location offset);
    interface Vector#(HETERO_IC_HEIGHT, Vector#(HETERO_IC_WIDTH,
        HybridTransportNode#(HybridSystemSourceSlots))) nodes;
    interface HybridMeshEdges#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT) edges;
endinterface

module mkHybridSystemFabric#(Location offset)(HybridSystemFabric);
    Vector#(HETERO_IC_HEIGHT, Vector#(HETERO_IC_WIDTH,
        HybridVCNode#(HybridSystemSourceSlots))) routers = newVector;
    Vector#(HETERO_IC_HEIGHT, Vector#(HETERO_IC_WIDTH,
        HybridTransportNode#(HybridSystemSourceSlots))) transport = newVector;
    for(Integer y=0; y<valueOf(HETERO_IC_HEIGHT); y=y+1) begin
        // Explicit rows and a direct local alias avoid the observed BSC
        // elaboration blow-up while constructing this interface matrix.
        routers[y] = newVector;
        transport[y] = newVector;
        for(Integer x=0; x<valueOf(HETERO_IC_WIDTH); x=x+1) begin
            Location here = Location{x:offset.x+fromInteger(x), y:offset.y+fromInteger(y)};
            let setup <- mkHybridSystemSetup(here);
            let router <- mkHybridVCNodeWithSetup(here, setup);
            routers[y][x] = router;
            Vector#(4,HybridSourceEndpoint) sources = newVector;
            Vector#(4,HybridDestinationEndpoint#(HybridSystemSourceSlots)) destinations = newVector;
            for(Integer p=0; p<4; p=p+1) begin
                sources[p] <- mkHybridSystemSource(here, fromInteger(p));
                destinations[p] <- mkHybridSystemDestination(here, fromInteger(p));
            end
            transport[y][x] <- mkHybridTransportNodeWithEndpoints(router,sources,destinations);
        end
    end
    let mesh <- mkHybridVCMeshConnections(routers);
    method Action set_location(Location new_offset);
        for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
            for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1)
                transport[y][x].set_location(Location{x:new_offset.x+fromInteger(x),y:new_offset.y+fromInteger(y)});
    endmethod
    interface nodes = transport;
    interface edges = mesh;
endmodule
endpackage
