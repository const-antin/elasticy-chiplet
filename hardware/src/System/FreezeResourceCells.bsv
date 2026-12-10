package FreezeResourceCells;
import Vector::*;
import Types::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import HybridSystemFabric::*;
import HybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;

// Scheduling boundaries around the unchanged resource/bridge/router composition.
// No queues, state or protocol stages are introduced here.
interface FreezeIOCell;
    interface ReconfigurableIO_3META unit;
    interface HybridSystemMeshNode transport;
    method Action set_bridge_location(Location here);
endinterface

module mkFreezeIOCellWithPhase#(Integer phase, Location here)(FreezeIOCell);
    let resource <- mkReconfigurableIO_3META(here);
    HybridTransportNode#(HybridSystemSourceSlots) node;
    if (phase%2==0) node <- mkHybridSystemTransportNode(here);
    else node <- mkHybridSystemTransportNodeBypass(here);
    Vector#(NUM_PORTS,HybridHandshakeBridge) bridges = newVector;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        bridges[p] <- mkHybridHandshakeFabricBridge(here,p,
            resource.sends[p],resource.recvs[p],resource.public_output_handshakes[p],
            resource.get_port_responses[p],resource.scheduler_requests[p],
            node.sources[p],node.destinations[p]);
    rule transport_idle;
        Bool idle=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) idle=idle && bridges[p].idle;
        resource.transport_idle(idle);
    endrule
    interface unit = resource;
    interface transport = meshNode(node);
    method Action set_bridge_location(Location location);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) bridges[p].set_location(location);
    endmethod
endmodule

interface FreezeCUCell;
    interface ReconfigurableCOMPUTE_DIRECT unit;
    interface HybridSystemMeshNode transport;
    method Action set_bridge_location(Location here);
endinterface

module mkFreezeCUCellWithPhase#(Integer phase, Location here)(FreezeCUCell);
    let resource <- mkReconfigurableCOMPUTE_DIRECT(here);
    HybridTransportNode#(HybridSystemSourceSlots) node;
    if (phase%2==0) node <- mkHybridSystemTransportNode(here);
    else node <- mkHybridSystemTransportNodeBypass(here);
    Vector#(NUM_PORTS,HybridHandshakeBridge) bridges = newVector;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        bridges[p] <- mkHybridHandshakeFabricBridge(here,p,
            resource.sends[p],resource.recvs[p],resource.public_output_handshakes[p],
            resource.get_port_responses[p],resource.scheduler_requests[p],
            node.sources[p],node.destinations[p]);
    rule transport_idle;
        Bool idle=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) idle=idle && bridges[p].idle;
        resource.transport_idle(idle);
    endrule
    interface unit = resource;
    interface transport = meshNode(node);
    method Action set_bridge_location(Location location);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) bridges[p].set_location(location);
    endmethod
endmodule

interface FreezeMMUCell;
    interface ReconfigurableMATMUL_2BUF_1BUF unit;
    interface HybridSystemMeshNode transport;
    method Action set_bridge_location(Location here);
endinterface

module mkFreezeMMUCellWithPhase#(Integer phase, Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) memory_flags)(FreezeMMUCell);
    let resource <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(here,memory_locations,memory_flags);
    HybridTransportNode#(HybridSystemSourceSlots) node;
    if (phase%2==0) node <- mkHybridSystemTransportNode(here);
    else node <- mkHybridSystemTransportNodeBypass(here);
    Vector#(NUM_PORTS,HybridHandshakeBridge) bridges = newVector;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        bridges[p] <- mkHybridHandshakeFabricBridge(here,p,
            resource.sends[p],resource.recvs[p],resource.public_output_handshakes[p],
            resource.get_port_responses[p],resource.scheduler_requests[p],
            node.sources[p],node.destinations[p]);
    rule transport_idle;
        Bool idle=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) idle=idle && bridges[p].idle;
        resource.transport_idle(idle);
    endrule
    interface unit = resource;
    interface transport = meshNode(node);
    method Action set_bridge_location(Location location);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) bridges[p].set_location(location);
    endmethod
endmodule

interface FreezePMUCell;
    interface ReconfigurablePMU_3META_COMPUTE unit;
    interface HybridSystemMeshNode transport;
    method Action set_bridge_location(Location here);
endinterface

module mkFreezePMUCellWithPhase#(Integer phase, Location here, Location memory_location, Bit#(4) memory_flags)(FreezePMUCell);
    let resource <- mkReconfigurablePMU_3META_COMPUTE(here,memory_location,memory_flags);
    HybridTransportNode#(HybridSystemSourceSlots) node;
    if (phase%2==0) node <- mkHybridSystemTransportNode(here);
    else node <- mkHybridSystemTransportNodeBypass(here);
    Vector#(NUM_PORTS,HybridHandshakeBridge) bridges = newVector;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        bridges[p] <- mkHybridHandshakeFabricBridge(here,p,
            resource.sends[p],resource.recvs[p],resource.public_output_handshakes[p],
            resource.get_port_responses[p],resource.scheduler_requests[p],
            node.sources[p],node.destinations[p]);
    rule transport_idle;
        Bool idle=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) idle=idle && bridges[p].idle;
        resource.transport_idle(idle);
    endrule
    interface unit = resource;
    interface transport = meshNode(node);
    method Action set_bridge_location(Location location);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) bridges[p].set_location(location);
    endmethod
endmodule

(* synthesize *)
module mkFreezeIOCell#(Location here)(FreezeIOCell);
    let resource_cell <- mkFreezeIOCellWithPhase(0,here);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezeIOCellBypass#(Location here)(FreezeIOCell);
    let resource_cell <- mkFreezeIOCellWithPhase(1,here);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezeCUCell#(Location here)(FreezeCUCell);
    let resource_cell <- mkFreezeCUCellWithPhase(0,here);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezeCUCellBypass#(Location here)(FreezeCUCell);
    let resource_cell <- mkFreezeCUCellWithPhase(1,here);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezeMMUCell#(Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) memory_flags)(FreezeMMUCell);
    let resource_cell <- mkFreezeMMUCellWithPhase(0,here,memory_locations,memory_flags);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezeMMUCellBypass#(Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) memory_flags)(FreezeMMUCell);
    let resource_cell <- mkFreezeMMUCellWithPhase(1,here,memory_locations,memory_flags);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezePMUCell#(Location here, Location memory_location, Bit#(4) memory_flags)(FreezePMUCell);
    let resource_cell <- mkFreezePMUCellWithPhase(0,here,memory_location,memory_flags);
    return resource_cell;
endmodule

(* synthesize *)
module mkFreezePMUCellBypass#(Location here, Location memory_location, Bit#(4) memory_flags)(FreezePMUCell);
    let resource_cell <- mkFreezePMUCellWithPhase(1,here,memory_location,memory_flags);
    return resource_cell;
endmodule

endpackage
