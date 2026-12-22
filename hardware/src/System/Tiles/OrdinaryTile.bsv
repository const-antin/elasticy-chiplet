package OrdinaryTile;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import Types::*;
import Parameters::*;
import Configs::*;
import Reconfigurable_Any::*;
import CommitIfc::*;
import HybridVCTypes::*;
import HybridVCMesh::*;
import HybridVCRouter::*;
import HybridVCTransportNode::*;
import HybridVCSetupPending::*;
import HybridSystemFabric::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import OrdinaryHybridVCSetup::*;
import OrdinaryHybridVCNode::*;
import OrdinaryHybridVCControl::*;
import OrdinaryHybridVCRouter::*;
import OrdinaryHybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
import Reconfigurable_COMPUTE_DIRECT::*;

interface OrdinaryTile;
 method Bool traffic_active;
 interface HybridMeshEdge north;
 interface HybridMeshEdge south;
 interface HybridMeshEdge west;
 interface HybridMeshEdge east;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 method Action write_config(ReconfigurableCOMPUTE_DIRECT_Config cfg, Bool ready);
 method Action start;
 method Bool is_finished;
 method Bool reconfig_applied;
endinterface
function HybridMeshEdge ordinaryEdge(OrdinaryHybridVCNode#(slots) node,Integer d,Wire#(Bit#(3)) permissions);
 Vector#(3,FIFOF#(HybridControlWord)) incoming=newVector;
 Vector#(3,SendCommit#(HybridControlWord)) outgoing=newVector;
 for(Integer c=0;c<3;c=c+1) begin
  incoming[c]=node.control.planes[c].mesh_in[d];
  outgoing[c]=node.control.planes[c].mesh_out[d];
 end
 return interface HybridMeshEdge;
  interface data_in=node.data.mesh_in[d];
  interface data_out=node.data.mesh_out[d];
  interface data_permissions=node.data.downstream_permissions[d];
  interface control_in=incoming;
  interface control_out=outgoing;
  method Bit#(3) control_returned;
   Bit#(3) result=0;
   for(Integer c=0;c<3;c=c+1) result[c]=node.control.planes[c].mesh_returned[d];
   return result;
  endmethod
  interface Put control_permissions;
   method Action put(Bit#(3) value); permissions<=value; endmethod
  endinterface
 endinterface;
endfunction
(* synthesize *)
module mkOrdinarySetup#(Location here)(OrdinaryHybridSetupNode#(HybridSystemSourceSlots));
 HybridSetupPending#(HybridSystemSourceSlots) pending <- mkHybridSystemPending;
 let setup <- mkOrdinaryHybridSetupNodeWithPending(here,pending);
 return setup;
endmodule
module mkOrdinaryTransportWithPhase#(Integer phase, Location here)(OrdinaryHybridTransportNode#(HybridSystemSourceSlots));
 let setup <- mkOrdinarySetup(here);
 let router <- mkOrdinaryHybridVCNodeWithSetupAndPhase(phase,here,setup);
 Vector#(4,HybridSourceEndpoint) sources=newVector;
 Vector#(4,HybridDestinationEndpoint#(HybridSystemSourceSlots)) destinations=newVector;
 for(Integer p=0;p<4;p=p+1) begin
  sources[p] <- mkHybridSystemSource(here,fromInteger(p));
  destinations[p] <- mkHybridSystemDestination(here,fromInteger(p));
 end
 let transport <- mkOrdinaryHybridTransportNodeWithEndpoints(router,sources,destinations);
 return transport;
endmodule
(* synthesize *)
module mkOrdinaryTransport#(Location here)(OrdinaryHybridTransportNode#(HybridSystemSourceSlots));
 let transport <- mkOrdinaryTransportWithPhase(0,here);
 return transport;
endmodule
(* synthesize *)
module mkOrdinaryTransportBypass#(Location here)(OrdinaryHybridTransportNode#(HybridSystemSourceSlots));
 let transport <- mkOrdinaryTransportWithPhase(1,here);
 return transport;
endmodule
module mkOrdinaryTileWithPhase#(Integer phase, Location here)(OrdinaryTile);
 let transport <- (phase%2==0) ? mkOrdinaryTransport(here) : mkOrdinaryTransportBypass(here);
 let unit <- mkReconfigurableCOMPUTE_DIRECT(here);
 Vector#(4,HybridHandshakeBridge) bridges=newVector;
 for(Integer p=0;p<4;p=p+1)
  bridges[p] <- mkHybridHandshakeFabricBridge(here,p,unit.sends[p],unit.recvs[p],unit.public_output_handshakes[p],unit.get_port_responses[p],unit.scheduler_requests[p],transport.sources[p],transport.destinations[p]);
 rule transport_idle;
  Bool idle=True;
  for(Integer p=0;p<4;p=p+1) idle=idle && bridges[p].idle;
  unit.transport_idle(idle);
 endrule
 Vector#(4,Wire#(Bit#(3))) permissions <- replicateM(mkDWire(0));
 for(Integer c=0;c<3;c=c+1) begin
  rule control_permissions;
   Bit#(4) mask=0;
   for(Integer d=0;d<4;d=d+1) mask[d]=permissions[d][c];
   transport.fabric.control.planes[c].mesh_ready(mask);
  endrule
 end
 Vector#(4,Reg#(OrdinaryHybridDeliveryStats)) previous_delivery <- replicateM(mkReg(unpack(0)));
 rule track_delivery;
  for(Integer p=0;p<4;p=p+1) previous_delivery[p]<=transport.delivery_stats[p];
 endrule
 method Bool traffic_active;
  Bool changed=False;
  for(Integer p=0;p<4;p=p+1) changed=changed || transport.delivery_stats[p]!=previous_delivery[p];
  return changed;
 endmethod
 method Action set_location(Location loc);
  transport.set_location(loc);unit.set_location(loc);
  for(Integer p=0;p<4;p=p+1) bridges[p].set_location(loc);
 endmethod
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
  transport.fabric.set_ctx_demand(incoming, ctx, count);
 endmethod
 interface north=ordinaryEdge(transport.fabric,0,permissions[0]);
 interface south=ordinaryEdge(transport.fabric,1,permissions[1]);
 interface west=ordinaryEdge(transport.fabric,2,permissions[2]);
 interface east=ordinaryEdge(transport.fabric,3,permissions[3]);
 method write_config=unit.write_config;
 method start=unit.start;
 method is_finished=unit.is_finished;
 method reconfig_applied=unit.reconfig_applied;
endmodule
(* synthesize *)
module mkOrdinaryTile#(Location here)(OrdinaryTile);
 let tile <- mkOrdinaryTileWithPhase(0,here);
 return tile;
endmodule
(* synthesize *)
module mkOrdinaryTileBypass#(Location here)(OrdinaryTile);
 let tile <- mkOrdinaryTileWithPhase(1,here);
 return tile;
endmodule
endpackage
