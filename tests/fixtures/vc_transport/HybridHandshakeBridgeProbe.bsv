package HybridHandshakeBridgeProbe;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeOutput::*;
import HybridVCTypes::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;

(* synthesize *)
module mkBridgeProbeSetup#(Location here)(HybridSetupNode#(4));
    let s <- mkHybridSetupNode(here); return s;
endmodule
(* synthesize *)
module mkBridgeProbeSource#(Location here,PortID port)(HybridSourceEndpoint);
    let s <- mkHybridSourceEndpoint(here,port); return s;
endmodule
(* synthesize *)
module mkBridgeProbeDestination#(Location here,PortID port)(HybridDestinationEndpoint#(4));
    let d <- mkHybridDestinationEndpoint(here,port,14); return d;
endmodule

module mkBridgeCapture#(FIFOF#(ChannelMessageBits) sink)(RecvCommit#(ChannelMessageBits));
    RWire#(ChannelMessageBits) present <- mkRWire;
    rule capture(present.wget matches tagged Valid .value &&& sink.notFull);
        sink.enq(value);
    endrule
    method Action datain(ChannelMessageBits value); present.wset(value); endmethod
    method Bool accept = sink.notFull;
endmodule

// Real output handshake and real transport. The scheduler-facing boundary is a
// controlled queue: respond only to its original Request, never to promotion.
// Test raw Terminate before, during and after the transport generation. The
// outer end waits for the active-generation termination to reach the scheduler.
module mkHybridHandshakeBridgeProbe(Empty);
    Reg#(Bool) relocated <- mkReg(False);
    Location initial_location=Location{x:1,y:1};
    // Bluesim requires static synthesized module arguments. The endpoints are
    // already at the selected coordinate; bridge and handshake relocate to it
    // before traffic. Full runtime fabric relocation is a system-level test.
    Location here=Location{x:8,y:12};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    let setup <- mkBridgeProbeSetup(here);
    HybridVCNode#(4) fabric <- mkHybridVCNodeWithSetup(here,setup);
    Vector#(4,HybridSourceEndpoint) sources=newVector;
    Vector#(4,HybridDestinationEndpoint#(4)) destinations=newVector;
    Vector#(4,OutputHandshake_IFC) handshakes <- replicateM(mkOutputHandshake(initial_location));
    Vector#(4,FIFOF#(RequestChannel)) scheduler <- replicateM(mkSizedFIFOF(2));
    Vector#(4,FIFOF#(ResponseChannel)) responses <- replicateM(mkSizedFIFOF(2));
    Vector#(4,FIFOF#(ChannelMessageBits)) captured <- replicateM(mkSizedFIFOF(2));
    FIFOF#(RequestChannel) manual_control <- mkSizedFIFOF(2);
    Vector#(4,HybridHandshakeBridge) bridges=newVector;
    for(Integer p=0;p<4;p=p+1) begin
        sources[p] <- mkBridgeProbeSource(here,fromInteger(p));
        destinations[p] <- mkBridgeProbeDestination(here,fromInteger(p));
    end
    HybridTransportNode#(4) node <- mkHybridTransportNodeWithEndpoints(fabric,sources,destinations);
    for(Integer p=0;p<4;p=p+1) begin
        let recv <- mkBridgeCapture(captured[p]);
        PublicOutputHandshake output_view=interface PublicOutputHandshake;
            method Action put_response(ResponseChannel r);
                if(r matches tagged Tag_Response .value) begin
                    if(value.request.location!=here || value.location!=here ||
                       value.request.requester_port!=fromInteger(p) || value.request.request_id!=target) begin
                        $display("FAIL relocated original response identity"); $finish(1);
                    end
                end
                handshakes[p].put_response(r);
            endmethod
            method Bool has_next_request_to_scheduler;
                return (p==3 && manual_control.notEmpty) || handshakes[p].has_next_request_to_scheduler;
            endmethod
            method ActionValue#(RequestChannel) get_next_request_to_scheduler;
                RequestChannel result=?;
                if(p==3 && manual_control.notEmpty) begin result=manual_control.first; manual_control.deq; end
                else result <- handshakes[p].get_next_request_to_scheduler;
                return result;
            endmethod
        endinterface;
        GetPortResponse input_view=interface GetPortResponse;
            method Bool has_port_response=responses[p].notEmpty;
            method ActionValue#(ResponseChannel) get_port_response;
                let value=responses[p].first; responses[p].deq; return value;
            endmethod
        endinterface;
        bridges[p] <- mkHybridHandshakeFabricBridge(initial_location,p,handshakes[p].snd,recv,
            output_view,input_view,toPut(scheduler[p]),sources[p],destinations[p]);
        rule lifetime;
            handshakes[p].transport_idle(bridges[p].idle);
        endrule
    end
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(UInt#(8)) terminations <- mkReg(0);
    Reg#(UInt#(8)) requests <- mkReg(0);
    Reg#(Bool) active_termination_sent <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    Reg#(Bool) retired <- mkConfigReg(False);
    Reg#(Bool) saw_input_only <- mkReg(False);
    Reg#(Bool) saw_output_only <- mkReg(False);
    rule check_context_lifetimes;
        for (Integer p=0; p<4; p=p+1)
            if (bridges[p].idle != (bridges[p].input_idle && bridges[p].output_idle)) begin
                $display("FAIL split bridge idle disagrees with aggregate"); $finish(1);
            end
        if (!bridges[2].input_idle && bridges[2].output_idle) saw_input_only <= True;
        if (bridges[3].input_idle && !bridges[3].output_idle) saw_output_only <= True;
    endrule
    rule relocate(!relocated);
        Location moved=Location{x:8,y:12};
        for(Integer p=0;p<4;p=p+1) begin
            bridges[p].set_location(moved);
            handshakes[p].set_location(moved);
        end
        relocated<=True;
    endrule
    rule tick; cycle<=cycle+1; endrule
    rule timeout(cycle==1000); $display("FAIL hybrid bridge timeout phase=%0d sent=%0d recv=%0d requests=%0d terms=%0d",phase,sent,received,requests,terminations); $finish(1); endrule
    rule initial_terminate(phase==0 && relocated);
        manual_control.enq(tagged Tag_Terminate RequestType{request_id:target,location:Location{x:7,y:7},
            ctr:9,requester_port:0,target_location:here});
        phase<=1;
    endrule
    rule configure(phase==1 && terminations==1);
        handshakes[3].reconfigure(tagged Valid TargetLoc{gpid:target,location:here});
        phase<=2;
    endrule
    // Acceptance requires original readiness, hence an opened generation.
    // The end below cannot be accepted until this termination is delivered.
    rule active_terminate(phase==2 && sent>=1 && !active_termination_sent);
        manual_control.enq(tagged Tag_Terminate RequestType{request_id:target,location:Location{x:7,y:7},
            ctr:10,requester_port:0,target_location:here});
        active_termination_sent<=True;
    endrule
    rule schedule;
        let c=scheduler[2].first; scheduler[2].deq;
        case(c) matches
            tagged Tag_Request .r: begin
                if(requests!=0 || r.request_id!=target || r.location!=here || r.requester_port!=3 || r.ctr!=0 || r.target_location!=here) begin
                    $display("FAIL original request bridge identity/count"); $finish(1);
                end
                responses[2].enq(tagged Tag_Response Response{request:r,location:here});
                requests<=requests+1;
            end
            tagged Tag_Terminate .r: begin
                if(r.request_id!=target || r.location!=here || r.requester_port!=3 || r.ctr!=9+terminations || r.target_location!=here) begin
                    $display("FAIL original termination bridge identity"); $finish(1);
                end
                terminations<=terminations+1;
            end
        endcase
    endrule
    rule present(phase==2 && sent<33 && (sent<32 || terminations==2));
        ChannelMessage cm=ChannelMessage{id:target,body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent))),?,?)};
        if(sent==32) cm.body=tagged Tag_EndToken;
        handshakes[3].rcv.datain(pack(cm));
    endrule
    rule accepted(phase==2 && sent<33 && (sent<32 || terminations==2) && handshakes[3].rcv.accept);
        sent<=sent+1;
    endrule
    rule consume(received<33);
        ChannelMessage cm=unpack(captured[2].first); captured[2].deq;
        if(cm.id!=target) begin $display("FAIL bridge payload target"); $finish(1); end
        if(received==32) begin
            if(cm.body!=tagged Tag_EndToken) begin $display("FAIL bridge outer end order"); $finish(1); end
        end else if(cm.body matches tagged Tag_Data {.d,.a,.b}) begin
            if(d matches tagged Tag_Scalar .v) begin
                if(pack(v)!=truncate(pack(received))) begin $display("FAIL bridge payload order"); $finish(1); end
            end else begin $display("FAIL bridge scalar tag"); $finish(1); end
        end else begin $display("FAIL bridge early end"); $finish(1); end
        if(received==0) first<=cycle;
        else if(cycle-first!=received) begin $display("FAIL bridge throughput span=%0d count=%0d",cycle-first,received); $finish(1); end
        received<=received+1;
    endrule
    // Read/write conflict-free metadata keeps observing retirement separate
    // from enqueueing the next original control into the handshake adapter.
    rule observe_retirement(received==33 && bridges[3].idle && node.endpoints_idle);
        retired<=True;
    endrule
    rule final_terminate(phase==2 && retired);
        manual_control.enq(tagged Tag_Terminate RequestType{request_id:target,location:Location{x:7,y:7},
            ctr:11,requester_port:0,target_location:here});
        phase<=3;
    endrule
    rule finish(phase==3 && terminations==3 && node.endpoints_idle && bridges[2].idle && bridges[3].idle);
        if (!saw_input_only || !saw_output_only) begin
            $display("FAIL independent input/output lifetime not exercised"); $finish(1);
        end
        $display("BRIDGE original request=1 terminations=3 (before/during/after) payload count=33 span=32");
        $display("PASS hybrid original handshake bridge"); $finish(0);
    endrule
endmodule
endpackage
