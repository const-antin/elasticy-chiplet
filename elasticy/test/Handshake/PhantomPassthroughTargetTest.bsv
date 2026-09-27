package PhantomPassthroughTargetTest;
import HandshakeOutput::*;
import HandshakeTypes::*;
import HybridVCSourceEndpoint::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import CommitIfc::*;
import FIFOF::*;

// Models a passthrough PMU's configured ref target: no ref payload or End is
// produced. Actual production handshake and transport lifetime are exercised.
(* synthesize *)
module mkPhantomPassthroughTargetTest(Empty);
    Location here = Location{x:4,y:1};
    GlobalPortID target = GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_PMU},pid:0};
    OutputHandshake_IFC handshake <- mkOutputHandshake(here);
    HybridSourceEndpoint source <- mkHybridSourceEndpoint(here,1);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) requests <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(RequestType) request <- mkRegU;
    FIFOF#(RequestChannel) pending_control <- mkSizedFIFOF(1);
    FIFOF#(HybridControl) grants <- mkSizedFIFOF(2);

    rule configure (!configured);
`ifdef OMIT_PHANTOM_TARGET
        handshake.reconfigure(tagged Invalid);
`else
        handshake.reconfigure(tagged Valid TargetLoc{gpid:target,location:here});
`endif
        configured <= True;
    endrule
    rule drive_idle;
        handshake.transport_idle(source.idle);
        source.injection_drained(True);
    endrule
    (* descending_urgency = "return_readiness, capture_control" *)
    rule capture_control(handshake.has_next_request_to_scheduler);
        let control <- handshake.get_next_request_to_scheduler;
        pending_control.enq(control);
    endrule
    rule open_connection;
        let control=pending_control.first;
        pending_control.deq;
        if (control matches tagged Tag_Request .r) begin
            source.open(r.target_location,r.request_id,r.ctr,0);
            request <= r;
            requests <= requests+1;
        end
    endrule
    // Supply all setup/readiness/credit replies, ruling out an unresponsive
    // mock destination as the reason the source lifetime remains non-idle.
    rule setup;
        let c=source.setup_commands.first;
        source.setup_commands.deq;
        if (c.tag==HSetup) begin
            c.tag=HFallback;
            source.setup_events.enq(c);
        end
    endrule
    rule destination_control;
        let c=source.network_out.first;
        source.network_out.deq;
        if (c.tag==HEndpointRequest) begin
            c.tag=HEndpointResponse;
            source.network_in.enq(c);
            c.tag=HGrant; c.count=1;
            grants.enq(c);
        end
    endrule
    rule grant_credit;
        source.network_in.enq(grants.first);
        grants.deq;
    endrule
    rule return_readiness;
        ChannelMessage cm=unpack(source.response.dataout);
        source.response.ack;
        if (cm.body matches tagged Tag_Response .r)
            handshake.put_response(tagged Tag_Response Response{request:request,location:r.responder_location});
    endrule
    // Intentionally no handshake.rcv.datain and no source.put: the production
    // passthrough contract emits neither references nor a reference End token.
    rule tick; cycle<=cycle+1; endrule
    rule check(cycle==100);
        begin
`ifdef OMIT_PHANTOM_TARGET
            if(requests!=0 || !source.idle) $fatal(1,"omitted phantom target acquired transport");
            $display("PASS conditional-ref fix: eager transport retained, no phantom target, lifetime idle");
`elsif HYBRID_VC
            if(requests!=1 || source.idle || !source.can_put)
                $fatal(1,"unexpected eager state requests=%0d idle=%0d can_put=%0d",requests,source.idle,source.can_put);
            $display("PASS reproduced phantom ref target: configured/no payload, opened=1, fully ready, lifetime never idle");
`else
            if(requests!=0 || !source.idle)
                $fatal(1,"unexpected payload-triggered state");
            $display("PASS payload-triggered baseline: configured/no payload, opened=0, lifetime remains idle");
`endif
            $finish(0);
        end
    endrule
endmodule
endpackage
