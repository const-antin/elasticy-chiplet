package LongWireProgram;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Reconfigurable_Any::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import SerDesInstruction::*;
`ifdef HYBRID_VC
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
(* synthesize *)
module mkLongWireSetup#(Location here)(HybridSetupNode#(8));
    let n <- mkHybridSetupNode(here); return n;
endmodule
(* synthesize *)
module mkLongWireSource#(Location here,PortID port)(HybridSourceEndpoint);
    let n <- mkHybridSourceEndpoint(here,port); return n;
endmodule
(* synthesize *)
module mkLongWireDestination#(Location here,PortID port)(HybridDestinationEndpoint#(8));
    let n <- mkHybridDestinationEndpoint(here,port,14); return n;
endmodule
`else
import VCInterconnect::*;
import HandshakeFabricBridge::*;
`endif

// Isolated 9x2 mesh populated by two real groups. Same geometry and payload
// capacities for both backends, including NICs at unpopulated coordinates.
// Destination (0,1) is NOT the legacy credit-exempt corner (0,0).
(* synthesize *)
module mkLongWireProgram(Empty);
`ifdef LONG_WIRE_SHORT
    Integer sx=2;
`else
    Integer sx=8;
`endif
    Location source=Location{x:fromInteger(sx),y:1};
    Location target=Location{x:0,y:1};
    let producer <- mkReconfigurablePMU_3META_COMPUTE(source,Location{x:0,y:0},0);
    let consumer <- mkReconfigurableIO_3META(target);
    InstructionDecoder#(AnyGroupConfig,4) decoder <- mkInstructionDecoder;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick; cycle<=cycle+1; endrule
    rule timeout(cycle==20000); $display("FAIL long wire program timeout"); $finish(1); endrule
    rule memory_permissions;
        producer.offchip_read_credit_grant(True);
        producer.offchip_write_credit_grant(True);
        consumer.offchip_read_credit_grant(True);
        consumer.offchip_write_credit_grant(True);
    endrule
`ifdef HYBRID_VC
    Vector#(2,Vector#(9,HybridVCNode#(8))) routers=newVector;
    Vector#(2,Vector#(9,HybridTransportNode#(8))) nodes=newVector;
    for(Integer y=0;y<2;y=y+1) begin
        routers[y]=newVector; nodes[y]=newVector;
        for(Integer x=0;x<9;x=x+1) begin
            Location here=Location{x:fromInteger(x),y:fromInteger(y)};
            let setup <- mkLongWireSetup(here);
            routers[y][x] <- mkHybridVCNodeWithSetup(here,setup);
            Vector#(4,HybridSourceEndpoint) sources=newVector;
            Vector#(4,HybridDestinationEndpoint#(8)) destinations=newVector;
            for(Integer p=0;p<4;p=p+1) begin
                sources[p] <- mkLongWireSource(here,fromInteger(p));
                destinations[p] <- mkLongWireDestination(here,fromInteger(p));
            end
            nodes[y][x] <- mkHybridTransportNodeWithEndpoints(routers[y][x],sources,destinations);
        end
    end
    let edges <- mkHybridVCMeshConnections(routers);
    Vector#(4,HybridHandshakeBridge) pb=newVector;
    Vector#(4,HybridHandshakeBridge) cb=newVector;
    for(Integer p=0;p<4;p=p+1) begin
        pb[p] <- mkHybridHandshakeFabricBridge(source,p,producer.sends[p],producer.recvs[p],
            producer.public_output_handshakes[p],producer.get_port_responses[p],
            producer.scheduler_requests[p],nodes[1][sx].sources[p],nodes[1][sx].destinations[p]);
        cb[p] <- mkHybridHandshakeFabricBridge(target,p,consumer.sends[p],consumer.recvs[p],
            consumer.public_output_handshakes[p],consumer.get_port_responses[p],
            consumer.scheduler_requests[p],nodes[1][0].sources[p],nodes[1][0].destinations[p]);
    end
    rule lifetime;
        Bool pi=True; Bool ci=True;
        for(Integer p=0;p<4;p=p+1) begin pi=pi&&pb[p].idle; ci=ci&&cb[p].idle; end
        producer.transport_idle(pi); consumer.transport_idle(ci);
    endrule
`else
    VCInterconnectIfc#(9,2,4) fabric <- mkVCInterconnect(14,0,0);
    // Source port0 emits one credit-exempt original request, then numbered data.
    // This observes actual NIC accepts without changing the bridge/datapath.
    Reg#(UInt#(32)) injection_serial <- mkReg(0);
    rule observe_injection(fabric.recv[1][sx][0].accept);
        $display("BASELINE_NIC_ACCEPT serial=%0d cycle=%0d",injection_serial,cycle);
        injection_serial<=injection_serial+1;
    endrule
    for(Integer p=0;p<4;p=p+1) begin
        let pb <- mkHandshakeFabricBridge(source,p,producer.sends[p],producer.recvs[p],
            producer.public_output_handshakes,producer.get_port_responses[p],
            fabric.recv[1][sx][p],fabric.get[1][sx][p],fabric.get_ctrl[1][sx][p]);
        let cb <- mkHandshakeFabricBridge(target,p,consumer.sends[p],consumer.recvs[p],
            consumer.public_output_handshakes,consumer.get_port_responses[p],
            fabric.recv[1][0][p],fabric.get[1][0][p],fabric.get_ctrl[1][0][p]);
    end
`endif
    mkAutoFSM(seq
        while(decoder.hasMore) action
            let cfg <- decoder.readInstruction;
            case(cfg) matches
                tagged Tag_PMU_3META_COMPUTE .c: producer.write_config(c,c.ready);
                tagged Tag_IO_3META .c: consumer.write_config(c,c.ready);
                default: begin $display("FAIL unexpected long wire instruction"); $finish(1); end
            endcase
        endaction
        action producer.start; consumer.start; $display("PROGRAM start cycle=%0d distance=%0d",cycle,sx); endaction
        await(producer.is_finished && consumer.is_finished);
        action
`ifdef HYBRID_VC
            let stats=nodes[1][0].delivered(0);
            if(stats.private_tokens!=513 || stats.e2e_tokens!=0) begin
                $display("FAIL long wire private delivery private=%0d e2e=%0d",stats.private_tokens,stats.e2e_tokens); $finish(1);
            end
            $display("PROGRAM private=%0d e2e=%0d",stats.private_tokens,stats.e2e_tokens);
`endif
            $display("Chiplet test complete (isolated long-wire program) cycle=%0d",cycle);
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
