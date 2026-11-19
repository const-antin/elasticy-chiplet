package HybridHandshakeFabricBridge;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ConfigReg::*;
import RWire::*;
import FShow::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HybridVCProtocol::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;

`include "DebugFlagsShared.bsv"
`include "DebugCommon.bsv"

interface HybridHandshakeBridge;
    // Call once before traffic, matching both endpoints' active coordinates.
    // Endpoint coordinates are supplied by the enclosing relocated fabric.
    method Action set_location(Location location);
    // Configuration-safe data lifetime, including the registered payload stage.
    // Pending original readiness/termination control is deliberately excluded:
    // it must remain deliverable while the scheduler activates its first group.
    method Bool idle;
    // Independent lifetimes for groups whose input and output contexts can
    // advance separately. Keep idle unchanged for all existing users.
    method Bool input_idle;
    method Bool output_idle;
endinterface

// Compiler and public handshake types are unchanged. Requests reach the same
// group scheduler through its existing control arbiter, outside payload FIFOs.
// Exactly one bypass data stage preserves the legacy bridge's payload budget.
module mkHybridHandshakeFabricBridge#(Location initial_location,Integer port,
    SendCommit#(DataWithPTarget) unit_send,RecvCommit#(ChannelMessageBits) unit_recv,
    PublicOutputHandshake output_handshake,GetPortResponse input_handshake,
    Put#(RequestChannel) scheduler_requests,HybridSourceEndpoint source,
    HybridDestinationEndpoint#(source_slots) destination)(HybridHandshakeBridge);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_set <- mkReg(False);
    Location here=fromMaybe(initial_location,relocated);
    PortID pid=fromInteger(port);
    Reg#(HybridCounter) age <- mkReg(0);
    FIFOF#(DataWithPTarget) send_buffer <- mkBypassFIFOF;
    // The legacy bridge also had one metadata-only original-control stage.
    // Register the tag before dispatch so BSC does not conjoin the implicit
    // readiness of source.open and source.forward_termination in one rule.
    FIFOF#(RequestChannel) pending_control <- mkSizedFIFOF(1);
    // Lifetime observes registered occupancy, not the bypass FIFO's post-enq
    // notEmpty: feeding the latter into producer reconfiguration is a cycle.
    // This bit is metadata only; simultaneous bypass enqueue/dequeue leaves it
    // unchanged. A current-cycle payload already belongs to an active source.
    Reg#(Bool) buffered <- mkReg(False);
    PulseWire staged <- mkPulseWire;
    PulseWire admitted <- mkPulseWire;
    (* fire_when_enabled, no_implicit_conditions *)
    rule account_buffer;
        if (staged != admitted) buffered <= staged;
    endrule
    rule tick(age!=maxBound); age<=age+1; endrule
    // The original handshake bypasses responses into its request-producing
    // rule. Drain a response before considering a new open on the same source;
    // the reverse urgency creates a combinational scheduling cycle.
    (* descending_urgency = "forward_response, capture_control" *)
    rule capture_control(output_handshake.has_next_request_to_scheduler);
        let control <- output_handshake.get_next_request_to_scheduler;
        pending_control.enq(control);
    endrule
    rule dispatch_request(pending_control.first matches tagged Tag_Request .r);
        if(age==maxBound) begin $display("FATAL hybrid request age overflow"); $finish(1); end
        source.open(r.target_location,r.request_id,r.ctr,age);
        pending_control.deq;
    endrule
    rule dispatch_termination(pending_control.first matches tagged Tag_Terminate .r);
        source.forward_termination(r.target_location,r.request_id,r.ctr);
        pending_control.deq;
    endrule
    rule forward_request;
        ChannelMessage cm=unpack(destination.requests.dataout);
        case(cm.body) matches
            tagged Tag_Request .r:
                scheduler_requests.put(tagged Tag_Request RequestType{
                    request_id:cm.id,location:r.location,ctr:r.ctr,
                    requester_port:r.requester_port,target_location:r.target_location});
            tagged Tag_Terminate .r:
                scheduler_requests.put(tagged Tag_Terminate RequestType{
                    request_id:cm.id,location:r.location,ctr:r.ctr,
                    requester_port:r.requester_port,target_location:r.target_location});
            default: begin $display("FATAL hybrid bridge invalid scheduler control"); $finish(1); end
        endcase
        destination.requests.ack;
    endrule
    rule response(input_handshake.has_port_response);
        let control <- input_handshake.get_port_response;
        if(control matches tagged Tag_Response .r) begin
            let cm=ChannelMessage{id:r.request.request_id,
                body:tagged Tag_Response ChannelMessageResponseType{
                    responder_location:r.location,requester_port:r.request.requester_port}};
            destination.endpoint_response(r.request.location,pack(cm));
        end
    endrule
    rule forward_response;
        ChannelMessage cm=unpack(source.response.dataout);
        if(cm.body matches tagged Tag_Response .r) begin
            if(r.requester_port!=pid) begin $display("FATAL hybrid bridge response port mismatch"); $finish(1); end
            output_handshake.put_response(tagged Tag_Response Response{
                request:RequestType{request_id:cm.id,location:here,ctr:0,
                    requester_port:pid,target_location:r.responder_location},
                location:r.responder_location});
        end else begin $display("FATAL hybrid bridge invalid readiness response"); $finish(1); end
        source.response.ack;
    endrule
    rule stage_payload;
        send_buffer.enq(unit_send.dataout);
        staged.send;
        unit_send.ack;
    endrule
    rule admit_payload;
        source.put(send_buffer.first.data);
        send_buffer.deq;
        admitted.send;
    endrule
    // RecvCommit presentation and acknowledgement remain separate, preserving
    // the group's existing combinational acceptance contract.
    rule present_payload; unit_recv.datain(destination.data_out.dataout); endrule
    // The legacy VC interconnect's delivery trace (log_ic_to_cu), which
    // benchmarks read to capture what each unit port was given. The source is
    // not tracked here, so it prints as (-1, -1).
    rule acknowledge_payload(unit_recv.accept);
        destination.data_out.ack;
        if (`DEBUG_INTERCONNECT != 0) begin
            let cc <- get_time;
            ChannelMessage cm = unpack(destination.data_out.dataout);
            $display("[CC: %d] VC Interconnect -> CU [Port %d] (%0d, %0d) to (%0d, %0d): Flit: ",
                     cc, pid, -1, -1, here.x, here.y, fshow(cm));
        end
    endrule

    method Action set_location(Location location) if(!location_set);
        relocated<=tagged Valid location; location_set<=True;
    endmethod
    method Bool idle = source.idle && destination.idle && !buffered;
    method Bool input_idle = destination.idle;
    method Bool output_idle = source.idle && !buffered;
endmodule
endpackage
