package HybridVCDestinationEndpointProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCDestinationEndpoint::*;

function Action check(Bool ok,String why);
    action if(!ok) begin $display("FAIL destination endpoint: %s",why); $finish(1); end endaction
endfunction

(* synthesize *)
module mkSynthesizedDestinationEndpoint(HybridDestinationEndpoint#(4));
    let endpoint <- mkHybridDestinationEndpoint(Location{x:4,y:3},2,14);
    return endpoint;
endmodule

module mkHybridVCDestinationEndpointProbe(Empty);
    Location source=Location{x:1,y:1};
    Location here=Location{x:4,y:3};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    HybridDestinationEndpoint#(4) dut <- mkSynthesizedDestinationEndpoint;
    HybridConnectionKey key=HybridConnectionKey{source:source,source_port:3,target:here,target_port:target,generation:1};
    HybridControl mode=HybridControl{tag:HInitialMode,key:key,setup_id:1,mode_epoch:0,count:0,age:0,
        allocation_epoch:0,vc:3,target:here,waiter:source,request_ctr:7,
        private_possible:False,upgrade:False,reverse_path:False};
    ChannelMessageBits response=pack(ChannelMessage{id:target,body:tagged Tag_Response
        ChannelMessageResponseType{responder_location:here,requester_port:3}});
    function HybridDataFlit flit(HybridCounter generation,HybridCounter n,Bool p,Bool last);
        HybridConnectionKey k=key; k.generation=generation;
        ChannelMessage cm=ChannelMessage{id:target,body:tagged Tag_Data tuple3(tagged Tag_Scalar 1,?,?)};
        if(last) cm.body=tagged Tag_EndToken;
        return HybridDataFlit{key:k,mode_epoch:generation==1 && p ? 1:0,sequence_number:n,
            allocation_epoch:p?9:0,vc:p?1:3,private_mode:p,payload:pack(cm)};
    endfunction
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) reject_extra_requests <- mkReg(False);
    rule tick; cycle<=cycle+1; endrule
    rule extra_request (reject_extra_requests);
        let r=dut.requests.dataout;
        $display("FAIL destination duplicate original request %h",r);$finish(1);
    endrule
    rule timeout(cycle==500); $display("FAIL destination endpoint timeout"); $finish(1); endrule
    mkAutoFSM(seq
        dut.network_in[2].enq(mode);
        delay(4);
        check(!dut.ready && !dut.network_out.notEmpty,"mode alone granted data");
        action let c=mode; c.tag=HEndpointRequest; dut.network_in[0].enq(c); endaction
        action let c=mode; c.tag=HEndpointRequest; dut.network_in[0].enq(c); endaction
        action
            ChannelMessage cm=unpack(dut.requests.dataout); dut.requests.ack;
            case(cm.body) matches
                tagged Tag_Request .r: check(r.ctr==7 && r.requester_port==3 && r.location==source && cm.id==target,"original request fields");
                default: check(False,"original request lost");
            endcase
        endaction
        dut.endpoint_response(source,response);
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HEndpointResponse && c.key==key,"original response key"); endaction
        dut.endpoint_response(source,response);
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HGrant && c.count==14 && c.mode_epoch==0,"initial bounded cumulative grant"); endaction
        dut.put(flit(1,0,False,False));
        action let c=mode; c.tag=HFenceRequest; c.count=1; dut.network_in[2].enq(c); endaction
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HFenceResponse && c.count==1 && c.mode_epoch==0,"arrival fence waited for consumer"); endaction
        dut.put(flit(1,1,True,True));
        action let c=mode; c.tag=HCloseRequest; c.count=2; c.mode_epoch=1; dut.network_in[2].enq(c); endaction
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HCloseResponse && c.count==2 && c.mode_epoch==1,"arrival close boundary"); endaction
        check(!dut.idle && !dut.ready,"arrival close discarded unretired payload");
        action let c=mode; c.key.generation=2; c.private_possible=True; dut.network_in[2].enq(c); endaction
        action let c=mode; c.tag=HEndpointRequest; c.key.generation=2; dut.network_in[0].enq(c); endaction
        action ChannelMessage cm=unpack(dut.requests.dataout); dut.requests.ack; check(cm.id==target,"next request"); endaction
        dut.endpoint_response(source,response);
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HEndpointResponse && c.key.generation==2,"next response"); endaction
        delay(3);
        check(!dut.ready,"new generation overbooked old queue");
        action
            ChannelMessage cm=unpack(dut.data_out.dataout); dut.data_out.ack;
            case(cm.body) matches tagged Tag_Data .d: noAction; default: check(False,"old E2E payload reordered"); endcase
        endaction
        action
            ChannelMessage cm=unpack(dut.data_out.dataout); dut.data_out.ack;
            case(cm.body) matches tagged Tag_EndToken: noAction; default: check(False,"ordered outer end missing"); endcase
        endaction
        await(dut.ready);
        action let c=mode; c.tag=HCloseRequest; c.count=2; c.mode_epoch=1; dut.network_in[2].enq(c); endaction
        delay(3);
        dut.put(flit(2,0,True,True));
        action let c=mode; c.tag=HCloseRequest; c.key.generation=2; c.count=1; dut.network_in[2].enq(c); endaction
        action let c=dut.network_out.first; dut.network_out.deq; check(c.tag==HCloseResponse && c.key.generation==2,"stale close poisoned new context"); endaction
        action
            ChannelMessage cm=unpack(dut.data_out.dataout); dut.data_out.ack;
            case(cm.body) matches tagged Tag_EndToken: noAction; default: check(False,"new generation end"); endcase
        endaction
        await(dut.idle);
        action let c=mode;c.tag=HEndpointTerminate;c.key.generation=2;c.request_ctr=9;dut.network_in[0].enq(c);endaction
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Terminate .r:check(r.ctr==9,"closed-context terminate changed");default:check(False,"closed-context terminate lost");endcase
        endaction
        action let c=mode;c.tag=HEndpointRequest;c.key.generation=2;dut.network_in[0].enq(c);endaction
        reject_extra_requests<=True;
        delay(5);
        check(dut.idle && !dut.ready && !dut.network_out.notEmpty,"completed request reopened context");
        action $display("PASS hybrid destination endpoint lifecycle"); $finish(0); endaction
    endseq);
endmodule
// Catches response-order selection, pre-open fence loss, extra payload storage,
// consumption-based close ACKs, and head-of-line blocking behind scheduler work.
module mkHybridVCDestinationCornerProbe(Empty);
    HybridDestinationEndpoint#(4) dut <- mkSynthesizedDestinationEndpoint;
    Location here=Location{x:4,y:3};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    function HybridConnectionKey key(Integer s);
        return HybridConnectionKey{source:Location{x:fromInteger(s),y:1},source_port:3,
            target:here,target_port:target,generation:1};
    endfunction
    function HybridControl control(Integer s,HybridControlTag tag,Bool p,HybridCounter n);
        let k=key(s);
        return HybridControl{tag:tag,key:k,setup_id:1,mode_epoch:0,count:n,age:0,
            allocation_epoch:0,vc:0,target:here,waiter:k.source,request_ctr:7,
            private_possible:p,upgrade:False,reverse_path:False};
    endfunction
    function ChannelMessageBits response;
        return pack(ChannelMessage{id:target,body:tagged Tag_Response
            ChannelMessageResponseType{responder_location:here,requester_port:3}});
    endfunction
    function HybridDataFlit flit(Integer s,HybridCounter n,Bool last);
        return HybridDataFlit{key:key(s),mode_epoch:s==1?1:0,sequence_number:n,
            allocation_epoch:1,vc:0,private_mode:True,payload:pack(ChannelMessage{id:target,
                body:last?tagged Tag_EndToken:tagged Tag_Data tuple3(tagged Tag_Scalar 1,?,?)})};
    endfunction
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(HybridCounter) n<-mkReg(0);
    rule tick;cycle<=cycle+1;endrule
    rule timeout(cycle==1000);$display("FAIL corner timeout");$finish(1);endrule
    mkAutoFSM(seq
        // Source 1 is requested first, but source 2 is selected by the unit.
        dut.network_in[2].enq(control(1,HInitialMode,False,0));
        dut.network_in[2].enq(control(1,HFenceRequest,False,0));
        dut.network_in[0].enq(control(1,HEndpointRequest,False,0));
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Request .r:check(r.location==key(1).source,"first request owner");default:check(False,"first request missing");endcase
        endaction
        dut.network_in[0].enq(control(2,HEndpointRequest,True,0));
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Request .r:check(r.location==key(2).source,"second request owner");default:check(False,"second request missing");endcase
        endaction
        dut.endpoint_response(key(2).source,response);
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HEndpointResponse && c.key==key(2),"scheduler selection changed");endaction
        delay(3);
        check(!dut.ready,"response without initial mode opened data");
        dut.endpoint_response(key(1).source,response);
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HEndpointResponse && c.key==key(1),"queued original response missing");endaction
        delay(3);
        check(!dut.ready,"later ready context bypassed earliest response");
        dut.network_in[2].enq(control(2,HInitialMode,True,0));
        await(dut.ready);
        n<=0;
        while(n<24) action dut.put(flit(2,n,False));n<=n+1;endaction
        check(!dut.ready,"destination provided a 25th payload slot");
        // Scheduler request FIFO is now stalled; class 2 must still progress.
        dut.network_in[0].enq(control(3,HEndpointRequest,False,0));
        dut.network_in[0].enq(control(4,HEndpointRequest,False,0));
        dut.network_in[0].enq(control(3,HEndpointRequest,False,0));
        dut.network_in[0].enq(control(3,HEndpointTerminate,False,0));
        dut.network_in[0].enq(control(3,HEndpointTerminate,False,0));
        dut.network_in[0].enq(control(3,HEndpointTerminate,False,0));
        dut.network_in[0].enq(control(3,HEndpointTerminate,False,0));
        dut.network_in[2].enq(control(2,HCloseRequest,True,25));
        delay(5);
        check(!dut.network_out.notEmpty && !dut.idle,"close ACK preceded final arrival");
        action
            ChannelMessage cm=unpack(dut.data_out.dataout);dut.data_out.ack;
            case(cm.body) matches tagged Tag_Data .d:noAction;default:check(False,"first payload missing");endcase
        endaction
        dut.put(flit(2,24,True));
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HCloseResponse && c.count==25,"full stalled queue blocked close management");endaction
        check(!dut.ready && !dut.idle,"closed full queue reused too soon");
        n<=1;
        while(n<25) action
            ChannelMessage cm=unpack(dut.data_out.dataout);dut.data_out.ack;
            case(cm.body) matches
                tagged Tag_EndToken:check(n==24,"end reordered");
                tagged Tag_Data .d:check(n<24,"final end swallowed");
                default:check(False,"bad payload");
            endcase
            n<=n+1;
        endaction
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HFenceResponse && c.count==0 && c.key==key(1),"zero-credit early fence lost or emitted a grant");endaction
        // Duplicate/stale same-generation management cannot revert promotion.
        dut.network_in[2].enq(control(1,HFenceRequest,False,0));
        dut.put(flit(1,0,True));
        action let c=control(1,HCloseRequest,True,1);c.mode_epoch=1;dut.network_in[2].enq(c);endaction
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HCloseResponse && c.mode_epoch==1,"early-fenced context close");endaction
        action
            ChannelMessage cm=unpack(dut.data_out.dataout);dut.data_out.ack;
            case(cm.body) matches tagged Tag_EndToken:noAction;default:check(False,"fenced context end missing");endcase
        endaction
        await(dut.idle);
        // Deferred, unselected scheduler requests do not keep context live.
        dut.network_in[2].enq(control(1,HInitialMode,False,0));
        delay(5);
        check(dut.idle && !dut.ready && !dut.network_out.notEmpty,"completed readiness reopened context");
        action $display("PASS mkHybridVCDestinationCornerProbe");$finish(0);endaction
    endseq);
endmodule
// Independent producer/consumer and grant receiver rules must sustain a token
// each cycle through the synthesized boundary, using the original window 14.
module mkHybridVCDestinationThroughputProbe(Empty);
    HybridDestinationEndpoint#(4) dut<-mkSynthesizedDestinationEndpoint;
    Location here=Location{x:4,y:3};
    Location source=Location{x:1,y:1};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    HybridConnectionKey key=HybridConnectionKey{source:source,source_port:3,target:here,target_port:target,generation:1};
    HybridControl base=HybridControl{tag:HEndpointRequest,key:key,setup_id:1,mode_epoch:0,count:0,
        age:0,allocation_epoch:0,vc:3,target:here,waiter:source,request_ctr:7,
        private_possible:False,upgrade:False,reverse_path:False};
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(32)) last_put<-mkReg(0);
    Reg#(UInt#(32)) last_get<-mkReg(0);
    Reg#(HybridCounter) sent<-mkReg(0);
    Reg#(HybridCounter) retired<-mkReg(0);
    Reg#(HybridCounter) grants<-mkReg(0);
    Reg#(Bool) running<-mkReg(False);
    Reg#(Bool) close_seen<-mkReg(False);
    Reg#(Bool) pause_control<-mkReg(False);
    Reg#(Bool) coalesced<-mkReg(False);
    Reg#(Bool) invalid_owner<-mkReg(False);
    rule tick;cycle<=cycle+1;endrule
    rule timeout(cycle==1000);$display("FAIL throughput timeout");$finish(1);endrule
    rule producer(running && sent<70 && sent<grants);
        let k=key;
        if(invalid_owner) k.source_port=1;
        ChannelMessage cm=ChannelMessage{id:target,body:tagged Tag_Data tuple3(tagged Tag_Scalar 1,?,?)};
        if(sent==69)cm.body=tagged Tag_EndToken;
        dut.put(HybridDataFlit{key:k,mode_epoch:0,sequence_number:sent,allocation_epoch:0,
            vc:3,private_mode:False,payload:pack(cm)});
        if(sent>0)check(cycle==last_put+1,"arrival lost a throughput cycle");
        last_put<=cycle;sent<=sent+1;
    endrule
    rule consumer(running && sent>=4 && retired<70);
        ChannelMessage cm=unpack(dut.data_out.dataout);dut.data_out.ack;
        if(retired>0)check(cycle==last_get+1,"retirement lost a throughput cycle");
        case(cm.body) matches
            tagged Tag_EndToken:check(retired==69,"outer end out of order");
            tagged Tag_Data .d:check(retired<69,"outer end lost");
            default:check(False,"control in payload queue");
        endcase
        retired<=retired+1;last_get<=cycle;
    endrule
    rule control_receiver(running && !pause_control);
        let c=dut.network_out.first;dut.network_out.deq;
        case(c.tag)
            HGrant:begin
                check(c.count>grants,"grant not cumulative");
                if(c.count>grants+1)coalesced<=True;
                grants<=c.count;
            end
            HCloseResponse:begin check(c.count==70,"close lost arrival boundary");close_seen<=True;end
            default:check(False,"duplicate original response");
        endcase
    endrule
    mkAutoFSM(seq
        action let bad<-$test$plusargs("invalid-owner");invalid_owner<=bad;endaction
        dut.network_in[0].enq(base);
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Request .r:check(r.location==source && r.requester_port==3,"throughput original request");default:check(False,"throughput request missing");endcase
        endaction
        action let c=base;c.tag=HInitialMode;dut.network_in[2].enq(c);endaction
        dut.endpoint_response(source,pack(ChannelMessage{id:target,body:tagged Tag_Response
            ChannelMessageResponseType{responder_location:here,requester_port:3}}));
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HEndpointResponse,"original response missing");endaction
        action let c=dut.network_out.first;dut.network_out.deq;check(c.tag==HGrant && c.count==14,"window changed");grants<=c.count;endaction
        running<=True;
        await(sent==20);
        // Short reverse-path stall is absorbed by cumulative grant coalescing.
        pause_control<=True;
        delay(3);
        pause_control<=False;
        await(sent==70);
        action let c=base;c.tag=HCloseRequest;c.count=70;dut.network_in[2].enq(c);endaction
        await(close_seen && retired==70 && dut.idle);
        check(coalesced,"output stall did not coalesce cumulative grants");
        action $display("PASS mkHybridVCDestinationThroughputProbe");$finish(0);endaction
    endseq);
endmodule
module mkHybridVCDestinationRequestsProbe(Empty);
    HybridDestinationEndpoint#(4) dut<-mkSynthesizedDestinationEndpoint;
    Location here=Location{x:4,y:3};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    function HybridControl request(Integer s,HybridControlTag tag,UInt#(8) ctr);
        HybridConnectionKey k=HybridConnectionKey{source:Location{x:fromInteger(s),y:1},source_port:3,
            target:here,target_port:target,generation:1};
        return HybridControl{tag:tag,key:k,setup_id:1,mode_epoch:0,count:0,age:0,
            allocation_epoch:0,vc:0,target:here,waiter:k.source,request_ctr:ctr,
            private_possible:False,upgrade:False,reverse_path:False};
    endfunction
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(8)) n<-mkReg(1);
    Reg#(Bool) capacity_case<-mkReg(False);
    rule tick;cycle<=cycle+1;endrule
    rule timeout(cycle==300);$display("FAIL requests timeout");$finish(1);endrule
    mkAutoFSM(seq
        action let bad<-$test$plusargs("invalid-capacity");capacity_case<=bad;endaction
        action let c=request(1,HEndpointTerminate,5);c.key.generation=0;dut.network_in[0].enq(c);endaction
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Terminate .r:check(r.ctr==5,"standalone terminate fields");default:check(False,"standalone terminate lost");endcase
        endaction
        dut.network_in[0].enq(request(1,HEndpointRequest,11));
        dut.network_in[0].enq(request(2,HEndpointRequest,12));
        dut.network_in[0].enq(request(3,HEndpointRequest,13));
        dut.network_in[0].enq(request(3,HEndpointTerminate,19));
        dut.network_in[0].enq(request(4,HEndpointRequest,14));
        delay(8);
        if(capacity_case) seq
            dut.network_in[2].enq(request(5,HInitialMode,15));
            delay(10);
            check(False,"invalid metadata capacity accepted");
        endseq
        while(n<4) action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches
                tagged Tag_Request .r:check(r.ctr==10+n && r.location.x==truncate(n) && r.requester_port==3 && cm.id==target,"original request changed or skipped");
                default:check(False,"terminate overtook pending request");
            endcase
            n<=n+1;
        endaction
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches
                tagged Tag_Terminate .r:check(r.ctr==19 && r.location.x==3 && r.requester_port==3 && cm.id==target,"terminate fields changed");
                default:check(False,"terminate lost");
            endcase
        endaction
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches tagged Tag_Request .r:check(r.ctr==14,"request order changed");default:check(False,"fourth request lost");endcase
        endaction
        delay(5);
        check(dut.idle && !dut.ready,"pending scheduler request counted as transport");
        action
            $display("destination metadata entry bits=%0d key bits=%0d control bits=%0d payload bits=%0d",
                valueOf(SizeOf#(HybridDestinationEntry)),valueOf(SizeOf#(HybridConnectionKey)),
                valueOf(SizeOf#(HybridControl)),valueOf(SizeOf#(ChannelMessageBits)));
            $display("PASS mkHybridVCDestinationRequestsProbe");$finish(0);
        endaction
    endseq);
endmodule
// The requester, requester port, and logical target all match a real accepted
// request. Only the response's physical responder is wrong: accepting it would
// authorize this destination's transport using another destination's readiness.
module mkHybridVCDestinationResponderIdentityProbe(Empty);
    HybridDestinationEndpoint#(4) dut<-mkSynthesizedDestinationEndpoint;
    Location here=Location{x:4,y:3};
    Location source=Location{x:1,y:1};
    GlobalPortID target=GlobalPortID{sid:unpack(1),pid:2};
    HybridConnectionKey key=HybridConnectionKey{source:source,source_port:3,
        target:here,target_port:target,generation:1};
    HybridControl request=HybridControl{tag:HEndpointRequest,key:key,setup_id:1,
        mode_epoch:0,count:0,age:0,allocation_epoch:0,vc:3,target:here,waiter:source,
        request_ctr:7,private_possible:False,upgrade:False,reverse_path:False};
    Reg#(UInt#(32)) cycle<-mkReg(0);
    rule tick;cycle<=cycle+1;endrule
    rule timeout(cycle==100);$display("FAIL responder identity timeout");$finish(1);endrule
    mkAutoFSM(seq
        dut.network_in[0].enq(request);
        action
            ChannelMessage cm=unpack(dut.requests.dataout);dut.requests.ack;
            case(cm.body) matches
                tagged Tag_Request .r:check(cm.id==target && r.location==source &&
                    r.requester_port==3 && r.target_location==here && r.ctr==7,
                    "responder identity fixture request mismatch");
                default:check(False,"responder identity fixture request missing");
            endcase
        endaction
        action let c=request;c.tag=HInitialMode;dut.network_in[2].enq(c);endaction
        dut.endpoint_response(source,pack(ChannelMessage{id:target,body:tagged Tag_Response
            ChannelMessageResponseType{responder_location:Location{x:5,y:3},requester_port:3}}));
        delay(8);
        check(False,"wrong physical responder accepted for matching request");
    endseq);
endmodule
// The advertised topology bound remains larger than the configurable metadata
// pool. A third distinct source must be rejected with a limit of two, even
// though the topology itself supports four sources. This is a checked workload
// limit, not transparent backpressure/reclamation of completed tombstones.
`ifndef LIMIT_PROBE_SOURCES
`define LIMIT_PROBE_SOURCES 4
`endif
`ifndef LIMIT_PROBE_RECORDS
`define LIMIT_PROBE_RECORDS 3
`endif
module mkHybridDestinationConnectionLimitProbe(Empty);
    Location here = Location{x:1,y:1};
    HybridDestinationEndpoint#(`LIMIT_PROBE_SOURCES) dut <- mkHybridDestinationEndpoint(here,0,14);
    Reg#(UInt#(32)) offered <- mkReg(0);
    Reg#(Bool) overflow <- mkReg(False);
    rule offer(offered < fromInteger(`LIMIT_PROBE_RECORDS) + (overflow ? 1 : 0));
        HybridControl c = unpack(0);
        c.tag = HInitialMode;
        c.key.source = Location{x:truncate(offered+2),y:0};
        c.key.target = here; c.key.generation = 1;
        c.key.target_port.pid = 0;
        c.target = here;
        c.private_possible = unpack(pack(offered)[0]);
        dut.network_in[2].enq(c);
        offered <= offered+1;
    endrule
    mkAutoFSM(seq
        action let extra <- $test$plusargs("overflow"); overflow <= extra; endaction
        await(offered == fromInteger(`LIMIT_PROBE_RECORDS) + (overflow ? 1 : 0));
        repeat(8) noAction;
        $display("PASS mkHybridDestinationConnectionLimitProbe admitted=%0d",offered);
        $finish(0);
    endseq);
endmodule
endpackage
