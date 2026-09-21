package HybridVCSourceEndpointProbe;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCSourceEndpoint::*;

function Action check(Bool ok, String message);
    action if (!ok) begin $display("FAIL source endpoint: %s", message); $finish(1); end endaction
endfunction

// Inlining hid a ready/grant scheduling cycle. Exercise the public method
// contract through the same synthesis boundary used by real transport nodes.
(* synthesize *)
module mkSynthesizedSourceEndpoint#(Location here,PortID port)(HybridSourceEndpoint);
    let endpoint <- mkHybridSourceEndpoint(here,port);
    return endpoint;
endmodule

module mkHybridVCSourceEndpointProbe(Empty);
    Location here = Location {x:1,y:1};
    Location there = Location {x:4,y:3};
    GlobalPortID target = GlobalPortID {sid:unpack(1),pid:2};
    HybridSourceEndpoint dut <- mkSynthesizedSourceEndpoint(here, 3);
    Reg#(HybridControl) opening <- mkRegU;
    Reg#(Bool) drained <- mkReg(False);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick; cycle <= cycle + 1; if (cycle == 400) begin $display("FAIL source endpoint timeout"); $finish(1); end endrule
    rule drain_status; dut.injection_drained(drained); endrule
    Stmt test = seq
        dut.open(there, target, 7, 20);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            opening <= c;
            check(c.tag == HSetup && c.key.source_port == 3 && c.key.target_port.pid == 2 &&
                  c.key.generation == 1 && c.setup_id == 1 && c.age == 20, "initial setup identity");
        endaction
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HEndpointRequest && c.request_ctr == 7 && c.target == there, "original request missing");
        endaction
        action
            let c = opening; c.tag = HGrant; c.count = 2;
            dut.network_in.enq(c);
        endaction
        action
            let c = opening; c.tag = HEndpointResponse;
            dut.network_in.enq(c);
        endaction
        action
            let c = opening; c.tag = HFallback; c.waiter = there;
            dut.setup_events.enq(c);
        endaction
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HInitialMode && !c.private_possible, "initial E2E mode");
        endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(c.tag == HArm && c.waiter == there, "rollback must arm blocker");
        endaction
        action
            ChannelMessage c = unpack(dut.response.dataout); dut.response.ack;
            case (c.body) matches
                tagged Tag_Response .r: check(r.requester_port == 3, "response port confused with VC");
                default: check(False, "original endpoint response missing");
            endcase
        endaction
        dut.put(pack(ChannelMessage {id:target, body:tagged Tag_Data tuple3(tagged Tag_Scalar 1, ?, ?)}));
        action
            let f = dut.data_out.dataout; dut.data_out.ack;
            check(!f.private_mode && f.sequence_number == 0 && f.vc == 3, "fallback admission");
        endaction
        action let c = opening; c.tag = HRetry; dut.setup_events.enq(c); endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(c.tag == HSetup && c.setup_id == 2 && c.upgrade && c.age == 20, "internal retry identity/age");
            c.tag = HCommit; c.vc = 1; c.allocation_epoch = 9;
            dut.setup_events.enq(c);
        endaction
        delay(5);
        // The synthesized pipeline exposes an ordered relationship between
        // admission readiness and output-queue status. Drain remains False
        // throughout both checks, so freeze and fence suppression must persist.
        check(!dut.can_put, "promotion must freeze admission");
        check(!dut.network_out.notEmpty, "promotion must await source drain");
        drained <= True;
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HFenceRequest && c.count == 1 && c.mode_epoch == 0, "arrival fence boundary");
            c.tag = HFenceResponse; dut.network_in.enq(c);
        endaction
        dut.put(pack(ChannelMessage {id:target, body:tagged Tag_EndToken}));
        action
            let f = dut.data_out.dataout; dut.data_out.ack;
            check(f.private_mode && f.sequence_number == 1 && f.mode_epoch == 1 &&
                  f.vc == 1 && f.allocation_epoch == 9, "promotion reordered or wrong first-hop mapping");
        endaction
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HCloseRequest && c.count == 2 && c.mode_epoch == 1, "ordered end close");
            c.tag = HCloseResponse; dut.network_in.enq(c);
        endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(c.tag == HCancel && !dut.idle, "reuse before cleanup");
            c.tag = HCancelAck; dut.setup_events.enq(c);
        endaction
        await(dut.idle);
        dut.open(there, target, 8, 30);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(c.key.generation == 2, "generation reused");
        endaction
        action
            let c = opening; c.tag = HRetry; dut.setup_events.enq(c);
        endaction
        delay(4);
        check(!dut.setup_commands.notEmpty && !dut.can_put, "stale retry altered reused source");
        action $display("PASS hybrid source endpoint lifecycle"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule

// Catches admission before endpoint readiness, serialized payload throughput,
// and cleanup racing a still outstanding opportunistic setup attempt.
module mkHybridVCSourceEndpointRaceProbe(Empty);
    Location here = Location {x:1,y:1};
    Location there = Location {x:4,y:3};
    GlobalPortID target = GlobalPortID {sid:unpack(1),pid:2};
    HybridSourceEndpoint dut <- mkSynthesizedSourceEndpoint(here, 3);
    Reg#(HybridControl) opening <- mkRegU;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) streaming <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout (cycle == 500); $display("FAIL source race timeout sent=%0d received=%0d streaming=%0d idle=%0d", sent, received, streaming, dut.idle); $finish(1); endrule
    rule drain_status; dut.injection_drained(True); endrule
    rule produce (streaming && sent < 33);
        ChannelMessage c = ChannelMessage {id:target, body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent))), ?, ?)};
        if (sent == 32) c.body = tagged Tag_EndToken;
        dut.put(pack(c)); sent <= sent + 1;
    endrule
    rule consume (streaming && received < 33);
        let f = dut.data_out.dataout; dut.data_out.ack;
        check(f.private_mode && f.vc == 0 && f.sequence_number == zeroExtend(received), "private stream ordering");
        if (received == 0) first <= cycle;
        if (received == 32) check(cycle - first == 32, "source NIC lost one-token/cycle throughput");
        received <= received + 1;
    endrule
    Stmt test = seq
        dut.open(there, target, 7, 20);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq; opening <= c;
            c.tag = HCommit; c.vc = 0; c.allocation_epoch = 8; dut.setup_events.enq(c);
        endaction
        dut.network_out.deq;
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HInitialMode && c.private_possible, "initial private notification");
        endaction
        delay(3);
        check(!dut.can_put, "path readiness bypassed original endpoint policy");
        action let c = opening; c.tag = HEndpointResponse; c.key.source_port = 0; dut.network_in.enq(c); endaction
        delay(3);
        check(!dut.can_put, "wrong owner made endpoint ready");
        action let c = opening; c.tag = HEndpointResponse; dut.network_in.enq(c); endaction
        action
            ChannelMessage c = unpack(dut.response.dataout); dut.response.ack;
            check(c.id == target, "first endpoint response target");
        endaction
        streaming <= True;
        await(received == 33);
        $display("SOURCE private stream drained");
        streaming <= False;
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HCloseRequest && c.count == 33, "private close count");
            c.tag = HCloseResponse; dut.network_in.enq(c);
        endaction
        action let c = dut.setup_commands.first; dut.setup_commands.deq; c.tag = HCancelAck; dut.setup_events.enq(c); endaction
        await(dut.idle);
        $display("SOURCE first close complete");
        dut.open(there, target, 8, 30);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq; opening <= c;
            c.tag = HFallback; c.waiter = there; dut.setup_events.enq(c);
        endaction
        dut.network_out.deq;
        dut.network_out.deq;
        dut.setup_commands.deq;
        action let c = opening; c.tag = HEndpointResponse; dut.network_in.enq(c); endaction
        action
            ChannelMessage c = unpack(dut.response.dataout); dut.response.ack;
            check(c.id == target, "second endpoint response target");
        endaction
        action let c = opening; c.tag = HGrant; c.count = 1; dut.network_in.enq(c); endaction
        action let c = opening; c.tag = HRetry; dut.setup_events.enq(c); endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq; opening <= c;
            check(c.tag == HSetup && c.setup_id == 2, "race attempt missing");
        endaction
        dut.put(pack(ChannelMessage {id:target,body:tagged Tag_EndToken}));
        action let f = dut.data_out.dataout; dut.data_out.ack; check(!f.private_mode, "end mode changed early"); endaction
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HCloseRequest, "end raced into fence");
            c.tag = HCloseResponse; dut.network_in.enq(c);
        endaction
        delay(5);
        check(!dut.idle && !dut.setup_commands.notEmpty, "cleanup raced active attempt");
        $display("SOURCE close waiting for attempt as required");
        action let c = opening; c.tag = HCommit; c.vc = 1; c.allocation_epoch = 7; dut.setup_events.enq(c); endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(c.tag == HCancel && c.setup_id == 2, "prepared path not cleaned on closing");
            c.tag = HCancelAck; dut.setup_events.enq(c);
        endaction
        await(dut.idle);
        check(!dut.network_out.notEmpty, "closing emitted promotion fence");
        action $display("PASS mkHybridVCSourceEndpointRaceProbe"); $display("SOURCE private count=33 span=32"); $finish(0); endaction
    endseq;
    mkAutoFSM(test);
endmodule

// Continuous payload eligibility must not starve the local upgrade result.
module mkHybridVCSourceEndpointBusyProbe(Empty);
    Location here = Location {x:1,y:1};
    Location there = Location {x:4,y:3};
    GlobalPortID target = GlobalPortID {sid:unpack(1),pid:2};
    HybridSourceEndpoint dut <- mkSynthesizedSourceEndpoint(here, 3);
    Reg#(HybridControl) opening <- mkRegU;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) streaming <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) got <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout(cycle == 400); $display("FAIL busy source timeout"); $finish(1); endrule
    rule drain_status; dut.injection_drained(True); endrule
    rule produce(streaming && sent < 64);
        dut.put(pack(ChannelMessage {id:target,body:tagged Tag_Data tuple3(tagged Tag_Scalar 1,?,?)}));
        sent <= sent + 1;
    endrule
    rule consume(streaming);
        let f = dut.data_out.dataout; dut.data_out.ack;
        check(f.sequence_number == zeroExtend(got), "busy source ordering"); got <= got + 1;
    endrule
    mkAutoFSM(seq
        dut.open(there,target,0,0);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq; opening <= c;
            c.tag = HFallback; c.waiter = there; dut.setup_events.enq(c);
        endaction
        dut.network_out.deq;
        dut.network_out.deq;
        dut.setup_commands.deq;
        action let c = opening; c.tag = HEndpointResponse; dut.network_in.enq(c); endaction
        action
            ChannelMessage c = unpack(dut.response.dataout); dut.response.ack;
            check(c.id == target, "busy response");
        endaction
        action let c = opening; c.tag = HGrant; c.count = 100; dut.network_in.enq(c); endaction
        streaming <= True;
        await(sent >= 4);
        action let c = opening; c.tag = HRetry; dut.setup_events.enq(c); endaction
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq;
            check(sent < 24 && c.tag == HSetup, "continuous data starved internal retry");
            c.tag = HCommit; c.vc = 1; c.allocation_epoch = 5; dut.setup_events.enq(c);
        endaction
        action
            let c = dut.network_out.first; dut.network_out.deq;
            check(c.tag == HFenceRequest && c.count < 32, "continuous data starved promotion fence");
            c.tag = HFenceResponse; dut.network_in.enq(c);
        endaction
        await(got == 64);
        action $display("PASS mkHybridVCSourceEndpointBusyProbe"); $finish(0); endaction
    endseq);
endmodule

// Returning cumulative grants and admitting data must execute concurrently.
module mkHybridVCSourceEndpointGrantProbe(Empty);
    Location here = Location {x:1,y:1};
    Location there = Location {x:4,y:3};
    GlobalPortID target = GlobalPortID {sid:unpack(1),pid:2};
    HybridSourceEndpoint dut <- mkSynthesizedSourceEndpoint(here, 3);
    Reg#(HybridControl) opening <- mkRegU;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) streaming <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) got <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout(cycle == 300); $display("FAIL grant source timeout"); $finish(1); endrule
    rule grants(streaming);
        let c = opening; c.tag = HGrant; c.count = zeroExtend(got) + 8;
        dut.network_in.enq(c);
    endrule
    rule produce(streaming && sent < 32);
        dut.put(pack(ChannelMessage {id:target,body:tagged Tag_Data tuple3(tagged Tag_Scalar 1,?,?)}));
        sent <= sent + 1;
    endrule
    rule consume(streaming);
        let f = dut.data_out.dataout; dut.data_out.ack;
        check(f.sequence_number == zeroExtend(got), "grant source ordering"); got <= got + 1;
        if (got == 0) first <= cycle;
        if (got == 31) begin
            check(cycle - first == 31, "grant reception serialized payload admission");
            $display("PASS mkHybridVCSourceEndpointGrantProbe"); $finish(0);
        end
    endrule
    mkAutoFSM(seq
        dut.open(there,target,0,0);
        action
            let c = dut.setup_commands.first; dut.setup_commands.deq; opening <= c;
            c.tag = HFallback; c.waiter = there; dut.setup_events.enq(c);
        endaction
        dut.network_out.deq; dut.network_out.deq; dut.setup_commands.deq;
        action let c = opening; c.tag = HEndpointResponse; dut.network_in.enq(c); endaction
        action
            ChannelMessage c = unpack(dut.response.dataout); dut.response.ack;
            check(c.id == target, "grant response");
        endaction
        streaming <= True;
        await(got == 32);
    endseq);
endmodule
endpackage
