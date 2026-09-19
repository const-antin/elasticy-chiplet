package HybridVCTransportNodeProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;

// Missing endpoint demultiplexing, a serialized port connection, or premature
// source reuse breaks this real-component lifecycle/rate scoreboard.
(* synthesize *)
module mkTransportProbeSetup#(Location here)(HybridSetupNode#(4));
    let s <- mkHybridSetupNode(here);
    return s;
endmodule

(* synthesize *)
module mkTransportProbeSource#(Location here, PortID port)(HybridSourceEndpoint);
    let s <- mkHybridSourceEndpoint(here,port);
    return s;
endmodule
(* synthesize *)
module mkTransportProbeDestination#(Location here, PortID port)(HybridDestinationEndpoint#(4));
    let d <- mkHybridDestinationEndpoint(here,port,14);
    return d;
endmodule

module mkHybridVCTransportNodeProbe(Empty);
    Location here=Location{x:1,y:1};
    let setup <- mkTransportProbeSetup(here);
    HybridVCNode#(4) fabric <- mkHybridVCNodeWithSetup(here,setup);
    Vector#(4,HybridSourceEndpoint) source=newVector;
    Vector#(4,HybridDestinationEndpoint#(4)) destination=newVector;
    for(Integer p=0;p<4;p=p+1) begin
        source[p] <- mkTransportProbeSource(here,fromInteger(p));
        destination[p] <- mkTransportProbeDestination(here,fromInteger(p));
    end
    HybridTransportNode#(4) node <- mkHybridTransportNodeWithEndpoints(fabric,source,destination);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) start_data <- mkReg(False);
    Vector#(4,Reg#(Bool)) opened <- replicateM(mkReg(False));
    Vector#(4,Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) first <- replicateM(mkReg(0));
    Vector#(4,Reg#(Bool)) answered <- replicateM(mkReg(False));
    Vector#(4,Reg#(Bool)) response_seen <- replicateM(mkReg(False));
    rule tick; cycle<=cycle+1; endrule
    rule timeout(cycle==1000); $display("FAIL transport node timeout"); $finish(1); endrule
    // Setup arbitration is not payload serialization: measure after all four
    // independently established streams are eligible.
    rule start(!start_data && node.sources[0].can_put && node.sources[1].can_put &&
               node.sources[2].can_put && node.sources[3].can_put);
        start_data<=True;
    endrule
    for(Integer p=0;p<4;p=p+1) begin
        // Rotate destination ports so source_port cannot double as eject_port.
        Integer destination=(p+1)%4;
        rule open(!opened[p]);
            node.sources[p].open(here,GlobalPortID{sid:unpack(1),pid:fromInteger(destination)},7,0);
            opened[p]<=True;
        endrule
        rule respond(!answered[destination]);
            ChannelMessage request=unpack(node.destinations[destination].requests.dataout);
            if(request.body matches tagged Tag_Request .r) begin
                if(r.requester_port!=fromInteger(p) || r.ctr!=7 || request.id.pid!=fromInteger(destination)) begin
                    $display("FAIL original endpoint request identity"); $finish(1);
                end
                ChannelMessage response=ChannelMessage{id:request.id,body:tagged Tag_Response
                    ChannelMessageResponseType{responder_location:here,requester_port:r.requester_port}};
                node.destinations[destination].endpoint_response(r.location,pack(response));
            end else begin $display("FAIL unexpected scheduler control"); $finish(1); end
            node.destinations[destination].requests.ack;
            answered[destination]<=True;
        endrule
        rule response(!response_seen[p]);
            ChannelMessage cm=unpack(node.sources[p].response.dataout);
            if(cm.body matches tagged Tag_Response .r) begin
                if(r.requester_port!=fromInteger(p)) begin $display("FAIL source response port"); $finish(1); end
            end else begin $display("FAIL source response tag"); $finish(1); end
            node.sources[p].response.ack;
            response_seen[p]<=True;
        endrule
        rule inject(start_data && sent[p]<33);
            ChannelMessage cm=ChannelMessage{id:GlobalPortID{sid:unpack(1),pid:fromInteger(destination)},
                body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent[p]))),?,?)};
            if(sent[p]==32) cm.body=tagged Tag_EndToken;
            node.sources[p].put(pack(cm));
            sent[p]<=sent[p]+1;
        endrule
        rule consume(received[destination]<33);
            ChannelMessage cm=unpack(node.destinations[destination].data_out.dataout);
            if(received[destination]==32) begin
                if(cm.body!=tagged Tag_EndToken) begin $display("FAIL missing ordered end"); $finish(1); end
            end else if(cm.body matches tagged Tag_Data {.d, .unused_a, .unused_b}) begin
                if(d matches tagged Tag_Scalar .value) begin
                    if(pack(value)!=truncate(pack(received[destination]))) begin $display("FAIL transport payload order"); $finish(1); end
                end else begin $display("FAIL non-scalar payload"); $finish(1); end
            end else begin $display("FAIL early end"); $finish(1); end
            node.destinations[destination].data_out.ack;
            if(received[destination]==0) first[destination]<=cycle;
            else if(cycle-first[destination]!=received[destination]) begin
                $display("FAIL transport port=%0d throughput count=%0d span=%0d",destination,received[destination],cycle-first[destination]); $finish(1);
            end
            received[destination]<=received[destination]+1;
        endrule
    end
    rule finished(received[0]==33 && received[1]==33 && received[2]==33 && received[3]==33 && node.endpoints_idle);
        if(first[0]!=first[1] || first[0]!=first[2] || first[0]!=first[3]) begin
            $display("FAIL transport ports serialized"); $finish(1);
        end
        $display("TRANSPORT four parallel ports count=33 span=32; close and retirement complete");
        $display("PASS hybrid four-port transport node"); $finish(0);
    endrule
endmodule
endpackage
