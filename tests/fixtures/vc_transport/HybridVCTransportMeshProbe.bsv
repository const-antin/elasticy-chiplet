package HybridVCTransportMeshProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;

(* synthesize *)
module mkMeshProbeSetup#(Location here)(HybridSetupNode#(8));
    let s <- mkHybridSetupNode(here); return s;
endmodule
(* synthesize *)
module mkMeshProbeSource#(Location here,PortID port)(HybridSourceEndpoint);
    let s <- mkHybridSourceEndpoint(here,port); return s;
endmodule
(* synthesize *)
module mkMeshProbeDestination#(Location here,PortID port)(HybridDestinationEndpoint#(8));
    let d <- mkHybridDestinationEndpoint(here,port,14); return d;
endmodule

// Four original requests compete for three real receiving private banks. Keep
// the private streams open until the fourth has actually delivered E2E data;
// releasing them must promote that persistent request without application retry.
module mkHybridVCTransportMeshProbe(Empty);
    Vector#(1,Vector#(2,HybridVCNode#(8))) routers=newVector;
    Vector#(2,HybridTransportNode#(8)) nodes=newVector;
    for(Integer n=0;n<2;n=n+1) begin
        Location loc=Location{x:fromInteger(n+1),y:1};
        let setup <- mkMeshProbeSetup(loc);
        routers[0][n] <- mkHybridVCNodeWithSetup(loc,setup);
        Vector#(4,HybridSourceEndpoint) sources=newVector;
        Vector#(4,HybridDestinationEndpoint#(8)) destinations=newVector;
        for(Integer p=0;p<4;p=p+1) begin
            sources[p] <- mkMeshProbeSource(loc,fromInteger(p));
            destinations[p] <- mkMeshProbeDestination(loc,fromInteger(p));
        end
        nodes[n] <- mkHybridTransportNodeWithEndpoints(routers[0][n],sources,destinations);
    end
    let edges <- mkHybridVCMeshConnections(routers);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(4,Reg#(Bool)) opened <- replicateM(mkReg(False));
    Vector#(4,Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(8))) requests <- replicateM(mkReg(0));
    Reg#(UInt#(32)) tail_first <- mkReg(0);
    Reg#(Bool) random_initialized <- mkReg(False);
    Reg#(Bool) random_stalls <- mkReg(False);
    Reg#(Bit#(32)) random_state <- mkReg(1);
    rule initialize_random(!random_initialized);
        let enabled <- $test$plusargs("random-stalls");
        let bit0 <- $test$plusargs("seed-bit0");
        let bit1 <- $test$plusargs("seed-bit1");
        let bit2 <- $test$plusargs("seed-bit2");
        Bit#(3) seed={pack(bit2),pack(bit1),pack(bit0)};
        random_state <= 32'hb79f3a21 ^ (zeroExtend(seed)*32'h10204081);
        random_stalls <= enabled;
        random_initialized <= True;
        if(enabled) $display("RANDOM_STALL_SEED %0d",seed);
    endrule
    rule advance_random(random_initialized);
        Bit#(32) x=random_state;
        x=x^(x<<13); x=x^(x>>17); x=x^(x<<5);
        random_state<=x;
    endrule
    rule tick; cycle<=cycle+1; endrule
    rule timeout(cycle==4000);
        $display("FAIL routed transport timeout received=%0d,%0d,%0d,%0d",received[0],received[1],received[2],received[3]); $finish(1);
    endrule
    for(Integer p=0;p<4;p=p+1) begin
        Integer target=(p+1)%4;
        Integer count=p==3 ? 257 : 9;
        rule open(!opened[p]);
            nodes[0].sources[p].open(Location{x:2,y:1},GlobalPortID{sid:unpack(1),pid:fromInteger(target)},7,fromInteger(p));
            opened[p]<=True;
        endrule
        rule respond;
            ChannelMessage cm=unpack(nodes[1].destinations[target].requests.dataout);
            if(requests[target]!=0) begin $display("FAIL promotion repeated original request"); $finish(1); end
            if(cm.body matches tagged Tag_Request .r) begin
                if(r.requester_port!=fromInteger(p) || r.location!=Location{x:1,y:1} || r.ctr!=7) begin
                    $display("FAIL routed original request identity"); $finish(1);
                end
                let response=ChannelMessage{id:cm.id,body:tagged Tag_Response ChannelMessageResponseType{
                    responder_location:Location{x:2,y:1},requester_port:r.requester_port}};
                nodes[1].destinations[target].endpoint_response(r.location,pack(response));
            end else begin $display("FAIL routed request tag"); $finish(1); end
            requests[target]<=requests[target]+1;
            nodes[1].destinations[target].requests.ack;
        endrule
        rule readiness;
            ChannelMessage cm=unpack(nodes[0].sources[p].response.dataout);
            if(cm.body matches tagged Tag_Response .r) begin
                if(r.requester_port!=fromInteger(p)) begin $display("FAIL routed response port"); $finish(1); end
            end else begin $display("FAIL routed response tag"); $finish(1); end
            nodes[0].sources[p].response.ack;
        endrule
        rule inject(opened[p] && sent[p]<fromInteger(count) &&
                    (p==3 || sent[p]<8 || nodes[1].delivered(0).e2e_tokens>=8));
            ChannelMessage cm=ChannelMessage{id:GlobalPortID{sid:unpack(1),pid:fromInteger(target)},
                body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent[p]))),?,?)};
            if(sent[p]==fromInteger(count-1)) cm.body=tagged Tag_EndToken;
            nodes[0].sources[p].put(pack(cm)); sent[p]<=sent[p]+1;
        endrule
        // Pause the fallback consumer after some arrivals. Fence/close depend
        // on ordered arrival, not immediate application consumption.
        // Seeded stalls vary arrival/retirement/fence overlap. Remove offered
        // backpressure before the measured private tail, whose exact rate is
        // still checked independently of this stimulus generator.
        rule consume(received[target]<fromInteger(count) && !(p==3 && cycle>=90 && cycle<120) &&
            !(random_stalls && received[target]<220 && random_state[p]==1));
            ChannelMessage cm=unpack(nodes[1].destinations[target].data_out.dataout);
            if(received[target]==fromInteger(count-1)) begin
                if(cm.body!=tagged Tag_EndToken) begin $display("FAIL routed end order"); $finish(1); end
            end else if(cm.body matches tagged Tag_Data {.d,.a,.b}) begin
                if(d matches tagged Tag_Scalar .v) begin
                    if(pack(v)!=truncate(pack(received[target]))) begin $display("FAIL routed payload order"); $finish(1); end
                end else begin $display("FAIL routed scalar tag"); $finish(1); end
            end else begin $display("FAIL routed early end"); $finish(1); end
            if(p==3 && received[target]==225) tail_first<=cycle;
            if(p==3 && received[target]>225 && cycle-tail_first!=received[target]-225) begin
                $display("FAIL promoted steady-state gap count=%0d span=%0d",received[target],cycle-tail_first); $finish(1);
            end
            nodes[1].destinations[target].data_out.ack;
            received[target]<=received[target]+1;
        endrule
    end
    rule finish(received[0]==257 && received[1]==9 && received[2]==9 && received[3]==9 && nodes[0].endpoints_idle && nodes[1].endpoints_idle);
        let stats=nodes[1].delivered(0);
        if(stats.e2e_tokens<8 || stats.private_tokens==0 || stats.e2e_tokens+stats.private_tokens!=257) begin
            $display("FAIL missing real E2E to private promotion"); $finish(1);
        end
        $display("ROUTED promotion E2E=%0d private=%0d tail_count=32 tail_span=31",stats.e2e_tokens,stats.private_tokens);
        $display("PASS hybrid routed fallback promotion and close"); $finish(0);
    endrule
endmodule
endpackage
