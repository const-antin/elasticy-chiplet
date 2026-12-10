package HybridLocalPendingTest;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import CommitIfc::*;
import TestBase::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCAllocation::*;
import HybridVCSetupPending::*;
import HybridVCSetup::*;
import HybridVCSourceEndpoint::*;

function HybridControl request(HybridCounter generation, HybridControlTag tag);
    Location source = Location{x:0,y:0};
    Location target = Location{x:2,y:0};
    return HybridControl {tag:tag,
        key:HybridConnectionKey{source:source,source_port:0,target:target,
            target_port:GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_CU},pid:0},
            generation:generation},
        setup_id:1,mode_epoch:0,count:0,age:generation,allocation_epoch:0,vc:0,
        target:Location{x:1,y:0},waiter:Location{x:1,y:0},request_ctr:0,
        private_possible:False,upgrade:False,reverse_path:False};
endfunction

// Four private slots, one waiter, then overflow. Cleanup must pass overflow,
// the queued waiter must wake, and cancelled waiters must never resurrect.
module mkHybridLocalPendingTest(Test);
    HybridSetupNode#(1) node <- mkHybridSetupNode(Location{x:1,y:0});
    FIFOF#(HybridControl) fallback <- mkSizedFIFOF(8);
    FIFOF#(HybridControl) retry <- mkSizedFIFOF(8);
    rule drain_forward; node.network_out[0].deq; endrule
    rule drain_reverse;
        fallback.enq(node.network_out[1].first); node.network_out[1].deq;
    endrule
    rule drain_retry;
        retry.enq(node.network_out[2].first); node.network_out[2].deq;
    endrule
    rule apply_binding;
        let update = node.binding_update.dataout; node.binding_update.ack;
    endrule
    mkAutoFSM(seq
        action node.network_in[0].enq(request(1,HSetup)); endaction
        action node.network_in[0].enq(request(2,HSetup)); endaction
        action node.network_in[0].enq(request(3,HSetup)); endaction
        action node.network_in[0].enq(request(4,HSetup)); endaction
        action node.network_in[0].enq(request(5,HSetup)); endaction
        action node.network_in[0].enq(request(6,HSetup)); endaction
        delay(10);
        action
            let c=fallback.first;
            if(c.tag!=HFallback || c.key.generation!=5 || c.waiter!=Location{x:1,y:0}) begin
                $display("ERROR expected queued fallback"); test_failure();
            end
            fallback.deq;
        endaction
        action
            let c=fallback.first;
            if(c.tag!=HFallback || c.key.generation!=6 || c.waiter!=c.key.source) begin
                $display("ERROR expected unqueued overflow fallback"); test_failure();
            end
            fallback.deq;
            node.network_in[2].enq(request(5,HArm));
        endaction
        action node.network_in[0].enq(request(1,HCancel)); endaction
        delay(12);
        action
            let c=retry.first;
            if(c.tag!=HRetry || c.key.generation!=5) begin
                $display("ERROR queued waiter did not retry after cleanup"); test_failure();
            end
            retry.deq;
        endaction
        // Fill the released private slot, then create and cancel a waiter.
        action node.network_in[0].enq(request(7,HSetup)); endaction
        action node.network_in[0].enq(request(8,HSetup)); endaction
        delay(8);
        action
            if(fallback.first.key.generation!=8) begin test_failure(); end
            fallback.deq;
            node.network_in[0].enq(request(8,HCancel));
        endaction
        delay(8);
        action node.network_in[2].enq(request(8,HArm)); endaction
        action node.network_in[0].enq(request(7,HCancel)); endaction
        delay(12);
        action
            if(retry.notEmpty || fallback.notEmpty) begin
                $display("ERROR cancelled waiter resurrected"); test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule

module mkHybridOverflowSourceRetryTest(Test);
    HybridSourceEndpoint source <- mkHybridSourceEndpoint(Location{x:0,y:0},0);
    FIFOF#(HybridControl) commands <- mkSizedFIFOF(8);
    rule capture;
        commands.enq(source.setup_commands.first); source.setup_commands.deq;
    endrule
    rule drain_network; source.network_out.deq; endrule
    mkAutoFSM(seq
        action
            let c=request(1,HSetup);
            source.open(c.key.target,c.key.target_port,0,1);
        endaction
        action
            if(commands.first.tag!=HSetup || commands.first.setup_id!=1) begin test_failure(); end
            commands.deq;
            let c=request(1,HFallback); c.waiter=c.key.source;
            source.setup_events.enq(c);
        endaction
        delay(32);
        action
            if(commands.notEmpty) begin
                $display("ERROR source retry ignored backoff or armed an absent waiter"); test_failure();
            end
        endaction
        delay(40);
        action
            let c=commands.first;
            if(c.tag!=HSetup || c.setup_id!=2 || !c.upgrade || c.key.generation!=1) begin
                $display("ERROR overflow fallback failed to retry same connection"); test_failure();
            end
            commands.deq;
        endaction
        test_success();
    endseq);
endmodule
// Exercise the exact production bank count, including duplicate admission
// when full and reuse after cancellation across leaf boundaries.
(* synthesize *)
module mkTestBankedPending(HybridSetupPending#(80));
    let queue <- mkHybridSetupPending;
    return queue;
endmodule
module mkHybridBankedAdmissionTest(Test);
    HybridSetupPending#(80) pending <- mkTestBankedPending;
    Reg#(UInt#(8)) i <- mkReg(1);
    function HybridPending entry(HybridCounter generation);
        let c=request(generation,HSetup);
        return HybridPending{key:c.key,setup_id:1,age:generation,
            incoming:HWest,armed:False,control:c};
    endfunction
    mkAutoFSM(seq
        for(i<=1;i<=80;i<=i+1) action
            pending.enq(entry(zeroExtend(i)));
        endaction
        action
            if(pending.can_enq(request(81,HSetup).key)) begin
                $display("ERROR banked full admission"); test_failure();
            end
        endaction
        action
            if(!pending.can_enq(request(1,HSetup).key)) begin
                $display("ERROR banked duplicate admission"); test_failure();
            end
            pending.enq(entry(1));
        endaction
        action pending.cancel_through(request(33,HSetup).key,1); endaction
        action
            if(!pending.can_enq(request(81,HSetup).key)) begin test_failure(); end
            pending.enq(entry(81));
        endaction
        action
            if(pending.can_enq(request(82,HSetup).key)) begin test_failure(); end
        endaction
        test_success();
    endseq);
endmodule
// Complete a payload stream while a source-managed retry is delayed. The
// close/cancel handshake must finish without issuing another setup attempt.
module mkHybridOverflowCloseTest(Test);
    HybridSourceEndpoint source <- mkHybridSourceEndpoint(Location{x:0,y:0},0);
    FIFOF#(HybridControl) commands <- mkSizedFIFOF(8);
    FIFOF#(HybridControl) closes <- mkSizedFIFOF(2);
    rule capture_commands;
        commands.enq(source.setup_commands.first); source.setup_commands.deq;
    endrule
    rule capture_network;
        let c=source.network_out.first;
        if(c.tag==HCloseRequest) closes.enq(c);
        source.network_out.deq;
    endrule
    rule drain_response;
        let msg=source.response.dataout; source.response.ack;
    endrule
    rule drain_data;
        let flit=source.data_out.dataout; source.data_out.ack;
    endrule
    rule drained; source.injection_drained(True); endrule
    mkAutoFSM(seq
        action
            let c=request(1,HSetup);
            source.open(c.key.target,c.key.target_port,0,1);
        endaction
        action commands.deq; endaction
        action
            let c=request(1,HFallback); c.waiter=c.key.source;
            source.setup_events.enq(c);
        endaction
        action source.network_in.enq(request(1,HEndpointResponse)); endaction
        action
            let c=request(1,HGrant); c.count=1;
            source.network_in.enq(c);
        endaction
        action
            let c=request(1,HSetup);
            source.put(pack(ChannelMessage{body:tagged Tag_EndToken,id:c.key.target_port}));
        endaction
        action
            let c=closes.first;
            if(c.count!=1) begin test_failure(); end
            c.tag=HCloseResponse; source.network_in.enq(c); closes.deq;
        endaction
        action
            let c=commands.first;
            if(c.tag!=HCancel || c.setup_id!=1) begin
                $display("ERROR overflow close issued retry instead of cleanup"); test_failure();
            end
            c.tag=HCancelAck; source.setup_events.enq(c); commands.deq;
        endaction
        delay(80);
        action
            if(!source.idle || commands.notEmpty) begin
                $display("ERROR delayed retry survived connection close"); test_failure();
            end
        endaction
        test_success();
    endseq);
endmodule
endpackage
