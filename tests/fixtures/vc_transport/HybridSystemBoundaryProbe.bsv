package HybridSystemBoundaryProbe;
import Vector::*;
import BuildVector::*;
import FIFOF::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import HybridVCTypes::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import HybridChipletLinks::*;
import ChipletBandwidth::*;

(* synthesize *)
module mkBoundaryProbeSetup#(Location here)(HybridSetupNode#(16));
    let s <- mkHybridSetupNode(here); return s;
endmodule
(* synthesize *)
module mkBoundaryProbeSource#(Location here,PortID port)(HybridSourceEndpoint);
    let s <- mkHybridSourceEndpoint(here,port); return s;
endmodule
(* synthesize *)
module mkBoundaryProbeDestination#(Location here,PortID port)(HybridDestinationEndpoint#(16));
    let d <- mkHybridDestinationEndpoint(here,port,14); return d;
endmodule

// Both directions of horizontal and vertical production chiplet link helpers.
// Construct at different coordinates, then relocate all synthesized components
// before setup. Four independent streams carry original readiness and end/close.
module mkHybridSystemBoundaryProbe(Empty);
    Vector#(4,HybridTransportNode#(16)) nodes=newVector;
    Vector#(4,HybridMeshEdges#(1,1)) edges=newVector;
    Vector#(4,Location) positions = vec(Location{x:8,y:12},Location{x:9,y:12},
                                     Location{x:20,y:24},Location{x:20,y:25});
    for(Integer n=0;n<4;n=n+1) begin
        Location initial_location=Location{x:fromInteger(n),y:0};
        let setup <- mkBoundaryProbeSetup(initial_location);
        HybridVCNode#(16) router <- mkHybridVCNodeWithSetup(initial_location,setup);
        Vector#(4,HybridSourceEndpoint) sources=newVector;
        Vector#(4,HybridDestinationEndpoint#(16)) destinations=newVector;
        for(Integer p=0;p<4;p=p+1) begin
            sources[p] <- mkBoundaryProbeSource(initial_location,fromInteger(p));
            destinations[p] <- mkBoundaryProbeDestination(initial_location,fromInteger(p));
        end
        nodes[n] <- mkHybridTransportNodeWithEndpoints(router,sources,destinations);
        Vector#(1,Vector#(1,HybridVCNode#(16))) mesh=replicate(replicate(router));
        edges[n] <- mkHybridVCMeshConnections(mesh);
    end
    Vector#(4,HybridMeshEdge) outgoing=vec(edges[0].right[0],edges[1].left[0],
                                         edges[2].bottom[0],edges[3].top[0]);
    Vector#(4,HybridMeshEdge) incoming=vec(edges[1].left[0],edges[0].right[0],
                                         edges[3].top[0],edges[2].bottom[0]);
    for(Integer n=0;n<4;n=n+1) begin
`ifdef HYBRID_BUDGETED
        ChipletBandwidth#(1) egress <- mkChipletBandwidth(1,4,False);
        ChipletBandwidth#(1) ingress <- mkChipletBandwidth(1,3,False);
        mkHybridBudgetedLane(outgoing[n],incoming[n],egress.ports[0],ingress.ports[0]);
`else
        mkHybridUnlimitedLane(outgoing[n],incoming[n]);
`endif
    end
    Reg#(Bool) relocated <- mkReg(False);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(4,Reg#(Bool)) opened <- replicateM(mkReg(False));
    Vector#(4,Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) first <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) last <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(8))) requests <- replicateM(mkReg(0));
    rule tick; cycle<=cycle+1; endrule
    rule timeout(cycle==3000); $display("FAIL boundary system timeout"); $finish(1); endrule
    rule relocate(!relocated);
        for(Integer n=0;n<4;n=n+1) nodes[n].set_location(positions[n]);
        relocated<=True;
    endrule
    for(Integer n=0;n<4;n=n+1) begin
        Integer target=n%2==0 ? n+1 : n-1;
        GlobalPortID id=GlobalPortID{sid:unpack(fromInteger(n+1)),pid:2};
        rule open(relocated && !opened[n]);
            nodes[n].sources[3].open(positions[target],id,7,fromInteger(n));
            opened[n]<=True;
        endrule
        rule readiness;
            ChannelMessage cm=unpack(nodes[n].sources[3].response.dataout);
            if(cm.body matches tagged Tag_Response .r) begin
                if(r.responder_location!=positions[target] || r.requester_port!=3 || cm.id!=id)
                    begin $display("FAIL relocated readiness identity"); $finish(1); end
            end else begin $display("FAIL readiness tag"); $finish(1); end
            nodes[n].sources[3].response.ack;
        endrule
        rule respond;
            ChannelMessage cm=unpack(nodes[target].destinations[2].requests.dataout);
            if(cm.body matches tagged Tag_Request .r) begin
                if(r.location!=positions[n] || r.target_location!=positions[target] ||
                   r.requester_port!=3 || r.ctr!=7 || cm.id!=id || requests[n]!=0)
                    begin $display("FAIL relocated request identity"); $finish(1); end
                let response=ChannelMessage{id:cm.id,body:tagged Tag_Response
                    ChannelMessageResponseType{responder_location:positions[target],requester_port:3}};
                nodes[target].destinations[2].endpoint_response(r.location,pack(response));
            end else begin $display("FAIL request tag"); $finish(1); end
            requests[n]<=requests[n]+1;
            nodes[target].destinations[2].requests.ack;
        endrule
        rule inject(opened[n] && sent[n]<65);
            ChannelMessage cm=ChannelMessage{id:id,body:tagged Tag_Data
                tuple3(tagged Tag_Scalar unpack(truncate(pack(sent[n]))),?,?)};
            if(sent[n]==64) cm.body=tagged Tag_EndToken;
            nodes[n].sources[3].put(pack(cm)); sent[n]<=sent[n]+1;
        endrule
        rule consume(received[n]<65);
            ChannelMessage cm=unpack(nodes[target].destinations[2].data_out.dataout);
            if(cm.id!=id) begin $display("FAIL payload identity"); $finish(1); end
            if(received[n]==64) begin
                if(cm.body!=tagged Tag_EndToken) begin $display("FAIL end order"); $finish(1); end
            end else if(cm.body matches tagged Tag_Data {.d,.a,.b}) begin
                if(d matches tagged Tag_Scalar .v) begin
                    if(pack(v)!=truncate(pack(received[n]))) begin $display("FAIL payload order"); $finish(1); end
                end else begin $display("FAIL scalar tag"); $finish(1); end
            end else begin $display("FAIL early end"); $finish(1); end
            if(received[n]==0) first[n]<=cycle;
            else begin
`ifdef HYBRID_BUDGETED
                if(cycle-last[n]<4) begin $display("FAIL budget ceiling"); $finish(1); end
`else
                if(cycle-first[n]!=received[n]) begin $display("FAIL unrestricted bandwidth"); $finish(1); end
`endif
            end
            last[n]<=cycle;
            received[n]<=received[n]+1;
            nodes[target].destinations[2].data_out.ack;
        endrule
    end
    rule finish(received[0]==65 && received[1]==65 && received[2]==65 && received[3]==65 &&
                nodes[0].endpoints_idle && nodes[1].endpoints_idle && nodes[2].endpoints_idle && nodes[3].endpoints_idle);
        $display("BOUNDARY horizontal+vertical bidirectional count=65 spans=%0d,%0d,%0d,%0d",
            last[0]-first[0],last[1]-first[1],last[2]-first[2],last[3]-first[3]);
        $display("PASS mkHybridSystemBoundaryProbe"); $finish(0);
    endrule
endmodule
endpackage
