package PackedTileSupport;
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
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCRouter::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import HybridSystemFabric::*;
import HybridUpperVCNode::*;
import HybridUpperVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
import OrdinaryTile::*;
import OrdinaryHybridVCTransportNode::*;
import OrdinaryHybridVCNode::*;
import OrdinaryHybridVCControl::*;
import OrdinaryHybridVCRouter::*;
import Reconfigurable_COMM::*;

interface TileEdges;
 interface HybridMeshEdge north;
 interface HybridMeshEdge south;
 interface HybridMeshEdge west;
 interface HybridMeshEdge east;
endinterface
interface GatewayTile;
 interface TileEdges links;
 interface HybridMeshEdge upper;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
endinterface
interface CollectiveTile;
 method Bool traffic_active;
 interface TileEdges links;
 interface HybridMeshEdge local_mesh;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 method Action write_config(ReconfigurableCOMM_Config cfg, Bool ready);
 method Action start;
 method Bool is_finished;
 method Bool reconfig_applied;
endinterface
function TileEdges fourEdges(HybridMeshEdges#(1,1) mesh);
 return interface TileEdges;
  interface north=mesh.top[0]; interface south=mesh.bottom[0];
  interface west=mesh.left[0]; interface east=mesh.right[0];
 endinterface;
endfunction
// Exact direct-link wiring used by the existing mesh: no new storage.
module mkPhysicalPair#(HybridMeshEdge a, HybridMeshEdge b)(Empty);
 for(Integer d=0;d<2;d=d+1) begin
  let source=d==0 ? a : b;
  let receiver=d==0 ? b : a;
  rule permissions;
   source.data_permissions.put(receiver.data_in.ready);
   Bit#(3) ready=0;
   for(Integer c=0;c<3;c=c+1) ready[c]=pack(receiver.control_in[c].notFull);
   source.control_permissions.put(ready);
  endrule
  rule data_transfer;
   receiver.data_in.put(source.data_out.dataout); source.data_out.ack;
  endrule
  for(Integer c=0;c<3;c=c+1) begin
   rule control_transfer;
    receiver.control_in[c].enq(source.control_out[c].dataout); source.control_out[c].ack;
   endrule
  end
 end
endmodule

(* synthesize *)
module mkGatewayTile#(Location here)(GatewayTile);
 let transport <- mkHybridSystemTransport(here);
 Vector#(1,Vector#(1,HybridVCNode#(HybridSystemSourceSlots))) routers=replicate(replicate(transport.fabric));
 let mesh <- mkHybridVCMeshConnections(routers);
 method Action set_location(Location loc);
 transport.set_location(loc);
 endmethod
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 transport.fabric.set_ctx_demand(incoming, ctx, count);
 endmethod
 interface links=fourEdges(mesh);
 interface upper=mesh.gateway;
endmodule

(* synthesize *)
module mkCollectiveTile#(Location here)(CollectiveTile);
 let setup <- mkHybridSystemUpperSetup(here);
 let router <- mkHybridUpperVCNodeWithSetup(here,setup);
 Vector#(12,HybridSourceEndpoint) sources=newVector;
 Vector#(12,HybridDestinationEndpoint#(HybridSystemSourceSlots)) destinations=newVector;
 for(Integer p=0;p<12;p=p+1) begin
 sources[p] <- mkHybridSystemSource(here,fromInteger(p));
 destinations[p] <- mkHybridSystemDestination(here,fromInteger(p));
 end
 let transport <- mkHybridUpperTransportNodeWithEndpoints(router,sources,destinations);
 let mesh <- mkHybridUpperMeshSingle(router);
 let unit <- mkReconfigurableCOMM(here);
 Vector#(12,HybridHandshakeBridge) bridges=newVector;
 for(Integer p=0;p<12;p=p+1)
 bridges[p] <- mkHybridHandshakeFabricBridge(here,p,unit.sends[p],unit.recvs[p],unit.public_output_handshakes[p],unit.get_port_responses[p],unit.scheduler_requests[p],transport.sources[p],transport.destinations[p]);
 rule transport_idle;
 Bool idle=True;
 for(Integer p=0;p<12;p=p+1) idle=idle && bridges[p].idle;
 unit.transport_idle(idle);
 endrule
 Vector#(12,Reg#(HybridUpperDeliveryStats)) previous_delivery <- replicateM(mkReg(unpack(0)));
 rule track_delivery;
  for(Integer p=0;p<12;p=p+1) previous_delivery[p]<=transport.delivery_stats[p];
 endrule
 method Bool traffic_active;
  Bool changed=False;
  for(Integer p=0;p<12;p=p+1) changed=changed || transport.delivery_stats[p]!=previous_delivery[p];
  return changed;
 endmethod
 method Action set_location(Location loc);
 transport.set_location(loc);
 unit.set_location(loc);
 for(Integer p=0;p<12;p=p+1) bridges[p].set_location(loc);
 endmethod
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 router.set_ctx_demand(incoming, ctx, count);
 endmethod
 interface links=fourEdges(mesh);
 interface local_mesh=mesh.gateway;
 method write_config=unit.write_config;
 method start=unit.start;
 method is_finished=unit.is_finished;
 method reconfig_applied=unit.reconfig_applied;
endmodule


interface BlankTile;
 interface TileEdges links;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
endinterface
module mkBlankTileWithPhase#(Integer phase, Location here)(BlankTile);
 let transport <- (phase%2==0) ? mkOrdinaryTransport(here) : mkOrdinaryTransportBypass(here);
 Vector#(4,Wire#(Bit#(3))) permissions <- replicateM(mkDWire(0));
 for(Integer c=0;c<3;c=c+1) begin
  rule control_permissions;
   Bit#(4) mask=0;
   for(Integer d=0;d<4;d=d+1) mask[d]=permissions[d][c];
   transport.fabric.control.planes[c].mesh_ready(mask);
  endrule
 end
 interface TileEdges links;
  interface north=ordinaryEdge(transport.fabric,0,permissions[0]);
  interface south=ordinaryEdge(transport.fabric,1,permissions[1]);
  interface west=ordinaryEdge(transport.fabric,2,permissions[2]);
  interface east=ordinaryEdge(transport.fabric,3,permissions[3]);
 endinterface
 method set_location=transport.set_location;
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
  transport.fabric.set_ctx_demand(incoming, ctx, count);
 endmethod
endmodule
(* synthesize *)
module mkBlankTile#(Location here)(BlankTile);
 let tile <- mkBlankTileWithPhase(0,here);
 return tile;
endmodule
(* synthesize *)
module mkBlankTileBypass#(Location here)(BlankTile);
 let tile <- mkBlankTileWithPhase(1,here);
 return tile;
endmodule
endpackage
