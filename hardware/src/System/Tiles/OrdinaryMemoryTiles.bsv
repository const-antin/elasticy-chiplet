package OrdinaryMemoryTiles;
import Vector::*;
import RWire::*;
import GetPut::*;
import Parameters::*;
import Types::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import PMUSpillPort::*;
import HybridVCTypes::*;
import HybridVCMesh::*;
import HybridVCRouter::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridSystemFabric::*;
import HybridHandshakeFabricBridge::*;
import OrdinaryHybridVCNode::*;
import OrdinaryHybridVCControl::*;
import OrdinaryHybridVCRouter::*;
import OrdinaryHybridVCTransportNode::*;
import OrdinaryTile::*;
import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;

interface OrdinaryIOTile;
 method Bool traffic_active;
 interface HybridMeshEdge north;
 interface HybridMeshEdge south;
 interface HybridMeshEdge west;
 interface HybridMeshEdge east;
 interface PMUSpillEndpoint spill_port;
 interface Get#(AddressRequest) memory_requests;
 interface Put#(Tile) memory_responses;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
 method Action start;
 method Bool is_finished;
 method Bool reconfig_applied;
 method Bool offchip_read_credit_wanted;
`ifdef DAM_PHASED_READS
 method Bit#(8) offchip_read_phase;
 method Action offchip_read_grant_phase(Bit#(8) phase);
`endif
 method Bool offchip_write_credit_wanted;
 method Action offchip_read_credit_grant(Bool grant);
 method Action offchip_write_credit_grant(Bool grant);
endinterface
module mkOrdinaryIOTileWithPhase#(Integer phase, Location here, Location memory_location, Bit#(4) flags)(OrdinaryIOTile);
 let transport <- (phase%2==0) ? mkOrdinaryTransport(here) : mkOrdinaryTransportBypass(here);
 let unit <- mkReconfigurableIO_3META_PMU(here,memory_location,flags);
 Vector#(4,HybridHandshakeBridge) bridges=newVector;
 for(Integer p=0;p<4;p=p+1)
  bridges[p] <- mkHybridHandshakeFabricBridge(here,p,unit.sends[p],unit.recvs[p],unit.public_output_handshakes[p],unit.get_port_responses[p],unit.scheduler_requests[p],transport.sources[p],transport.destinations[p]);
 rule transport_idle;
  Bool input_idle=True;
  Bool output_idle=True;
  for(Integer p=0;p<4;p=p+1) begin
   input_idle=input_idle && bridges[p].input_idle;
   output_idle=output_idle && bridges[p].output_idle;
  end
  unit.context_transport_idle(input_idle,output_idle);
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
 interface spill_port=unit.spill_port;
 interface memory_requests=unit.memory_requests;
 interface memory_responses=unit.memory_responses;
 method write_config=unit.write_config;
 method start=unit.start;
 method is_finished=unit.is_finished;
 method reconfig_applied=unit.reconfig_applied;
 method offchip_read_credit_wanted=unit.offchip_read_credit_wanted;
`ifdef DAM_PHASED_READS
 method offchip_read_phase=unit.offchip_read_phase;
 method offchip_read_grant_phase=unit.offchip_read_grant_phase;
`endif
 method offchip_write_credit_wanted=unit.offchip_write_credit_wanted;
 method offchip_read_credit_grant=unit.offchip_read_credit_grant;
 method offchip_write_credit_grant=unit.offchip_write_credit_grant;
endmodule
(* synthesize *)
module mkOrdinaryIOTile#(Location here, Location memory_location, Bit#(4) flags)(OrdinaryIOTile);
 let tile <- mkOrdinaryIOTileWithPhase(0,here,memory_location,flags);
 return tile;
endmodule
(* synthesize *)
module mkOrdinaryIOTileBypass#(Location here, Location memory_location, Bit#(4) flags)(OrdinaryIOTile);
 let tile <- mkOrdinaryIOTileWithPhase(1,here,memory_location,flags);
 return tile;
endmodule

interface OrdinaryPMUTile;
 method Bool traffic_active;
 interface HybridMeshEdge north;
 interface HybridMeshEdge south;
 interface HybridMeshEdge west;
 interface HybridMeshEdge east;
 interface PMUSpillEndpoint spill_port;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready);
 method Action start;
 method Bool is_finished;
 method Bool reconfig_applied;
 method Bool offchip_read_credit_wanted;
 method Bool offchip_write_credit_wanted;
 method Action offchip_read_credit_grant(Bool grant);
 method Action offchip_write_credit_grant(Bool grant);
endinterface
module mkOrdinaryPMUTileWithPhase#(Integer phase, Location here, Location memory_location, Bit#(4) flags)(OrdinaryPMUTile);
 let transport <- (phase%2==0) ? mkOrdinaryTransport(here) : mkOrdinaryTransportBypass(here);
 let unit <- mkReconfigurablePMU_3META_COMPUTE(here,memory_location,flags);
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
 interface spill_port=unit.spill_port;
 method write_config=unit.write_config;
 method start=unit.start;
 method is_finished=unit.is_finished;
 method reconfig_applied=unit.reconfig_applied;
 method offchip_read_credit_wanted=unit.offchip_read_credit_wanted;
 method offchip_write_credit_wanted=unit.offchip_write_credit_wanted;
 method offchip_read_credit_grant=unit.offchip_read_credit_grant;
 method offchip_write_credit_grant=unit.offchip_write_credit_grant;
endmodule
(* synthesize *)
module mkOrdinaryPMUTile#(Location here, Location memory_location, Bit#(4) flags)(OrdinaryPMUTile);
 let tile <- mkOrdinaryPMUTileWithPhase(0,here,memory_location,flags);
 return tile;
endmodule
(* synthesize *)
module mkOrdinaryPMUTileBypass#(Location here, Location memory_location, Bit#(4) flags)(OrdinaryPMUTile);
 let tile <- mkOrdinaryPMUTileWithPhase(1,here,memory_location,flags);
 return tile;
endmodule

interface OrdinaryMatmulTile;
 method Bool traffic_active;
 interface HybridMeshEdge north;
 interface HybridMeshEdge south;
 interface HybridMeshEdge west;
 interface HybridMeshEdge east;
 interface PMUSpillEndpoint memory0;
 interface PMUSpillEndpoint memory1;
 interface PMUSpillEndpoint memory2;
 method Action set_location(Location loc);
 method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
 method Action write_config(ReconfigurableMATMUL_2BUF_1BUF_Config cfg, Bool ready);
 method Action start;
 method Bool is_finished;
 method Bool reconfig_applied;
endinterface
module mkOrdinaryMatmulTileWithPhase#(Integer phase, Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) flags)(OrdinaryMatmulTile);
 let transport <- (phase%2==0) ? mkOrdinaryTransport(here) : mkOrdinaryTransportBypass(here);
 let unit <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(here,memory_locations,flags);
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
 interface memory0=unit.spill_ports[0];
 interface memory1=unit.spill_ports[1];
 interface memory2=unit.spill_ports[2];
 method write_config=unit.write_config;
 method start=unit.start;
 method is_finished=unit.is_finished;
 method reconfig_applied=unit.reconfig_applied;
endmodule
(* synthesize *)
module mkOrdinaryMatmulTile#(Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) flags)(OrdinaryMatmulTile);
 let tile <- mkOrdinaryMatmulTileWithPhase(0,here,memory_locations,flags);
 return tile;
endmodule
(* synthesize *)
module mkOrdinaryMatmulTileBypass#(Location here, Vector#(3,Location) memory_locations, Vector#(3,Bit#(4)) flags)(OrdinaryMatmulTile);
 let tile <- mkOrdinaryMatmulTileWithPhase(1,here,memory_locations,flags);
 return tile;
endmodule
endpackage
