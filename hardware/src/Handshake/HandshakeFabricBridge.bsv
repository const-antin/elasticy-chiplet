package HandshakeFabricBridge;

// Bridge between one (unit, port) and its fabric router port. It carries normal data
// transparently, and additionally moves the handshake request/response control traffic
// over the interconnect:
//   - Leg A: injects each output handshake's scheduler request as a Tag_Request packet
//            addressed directly to the target's own physical location (from the
//            requester's config target), stamping this unit's location and output-port
//            index (so the eventual response can be dispatched directly). The target's
//            own embedded scheduler intercepts it from its normal fabric ingress.
//   - Leg C: injects each input handshake's location response as a Tag_Response packet
//            addressed to the requester, and on egress takes Tag_Response packets off a
//            dedicated privileged fabric lane (fabric_get_ctrl) and delivers them to the
//            matching output handshake (by requester_port).
// Control packets (Tag_Request/Tag_Response) are credit-exempt in the interconnect.
// Tag_Response additionally rides a dedicated privileged lane (fabric_get_ctrl) out of
// the fabric output unit so it is never head-of-line blocked behind a stalled data flit
// on fabric_get; Tag_Request has no such lane and rides fabric_get like ordinary data
// (see vc_data_is_privileged in VCInterconnect.bsv) -- the receiving group's own
// per-port ingress rule demuxes it from data by inspecting the message tag.

import Types::*;
import Parameters::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import ConfigReg::*;

interface HandshakeFabricBridge;
    method Action set_location(Location location);
endinterface

module mkHandshakeFabricBridge#(
    Location initial_location,
    Integer p_int,
    SendCommit#(DataWithPTarget) unit_send,
    RecvCommit#(ChannelMessageBits) unit_recv,
    Vector#(NUM_PORTS, PublicOutputHandshake) all_poh,
    GetPortResponse gpr,
    RecvCommit#(DataWithTarget) fabric_recv,
    SendCommit#(ChannelMessageBits) fabric_get,
    // Dedicated privileged egress lane out of the fabric output unit, carrying only
    // Tag_Response so it bypasses head-of-line blocking behind data on fabric_get.
    SendCommit#(ChannelMessageBits) fabric_get_ctrl
) (HandshakeFabricBridge);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Location loc = fromMaybe(initial_location, relocated_location);
    Reg#(Bool) location_set <- mkReg(False);

    PortID p = fromInteger(p_int);
    PublicOutputHandshake poh = all_poh[p_int];

    // Outgoing control packets (requests + responses) waiting to be injected.
    FIFOF#(DataWithTarget) ctrl_out <- mkPipelineFIFOF;
    // Decouples the unit's combinational data SendCommit from the injection arbiter.
    FIFOF#(DataWithTarget) send_buf <- mkBypassFIFOF;

    rule drain_send (send_buf.notFull);
        send_buf.enq(unit_send.dataout());
        unit_send.ack();
    endrule

    // Leg A: requester output handshake -> target unit directly. The target's own
    // embedded scheduler (see Reconfigurable_IO_3META.bsv et al.) intercepts this from
    // its normal per-port fabric ingress before it reaches that port's handshake.
    rule gen_request (poh.has_next_request_to_scheduler());
        let rc <- poh.get_next_request_to_scheduler();
        GlobalPortID tgt = ?;
        UInt#(8) c = 0;
        Bool terminate = False;
        Location tloc = Location { x: 0, y: 0 };
        Bool ryx = False;
        case (rc) matches
            tagged Tag_Request .r:   begin tgt = r.request_id; c = r.ctr; tloc = r.target_location; ryx = r.route_yx; end
            tagged Tag_Terminate .r: begin tgt = r.request_id; c = r.ctr; terminate = True; tloc = r.target_location; ryx = r.route_yx; end
        endcase
        ChannelMessageRequestType crt = ChannelMessageRequestType { location: loc, ctr: c, requester_port: p, target_location: tloc };
        ChannelMessage cm = ChannelMessage {
            body: terminate ? tagged Tag_Terminate crt : tagged Tag_Request crt,
            id: tgt };
        ctrl_out.enq(DataWithTarget { x: tloc.x, y: tloc.y, route_yx: ryx, data: pack(cm) });
    endrule

    // Leg C (egress): target input handshake -> requester.
    rule gen_response (gpr.has_port_response());
        let resp <- gpr.get_port_response();
        if (resp matches tagged Tag_Response .r) begin
            ChannelMessageResponseType crt = ChannelMessageResponseType {
                responder_location: r.location,
                requester_port: r.request.requester_port };
            ChannelMessage cm = ChannelMessage { body: tagged Tag_Response crt, id: r.request.request_id };
            ctrl_out.enq(DataWithTarget { x: r.request.location.x, y: r.request.location.y, route_yx: !r.request.route_yx, data: pack(cm) });
        end
    endrule

    // Injection: control packets take priority over data. datain and accept must live in
    // separate rules (the interconnect input port schedules them apart).
    rule inject_present (ctrl_out.notEmpty || send_buf.notEmpty);
        if (ctrl_out.notEmpty) fabric_recv.datain(ctrl_out.first);
        else                   fabric_recv.datain(send_buf.first);
    endrule
    rule inject_ack ((ctrl_out.notEmpty || send_buf.notEmpty) && fabric_recv.accept());
        if (ctrl_out.notEmpty) ctrl_out.deq;
        else                   send_buf.deq;
    endrule

    // Egress control: Tag_Response arrives on the dedicated privileged lane, so it is
    // delivered to the matching output handshake regardless of any data backpressure on
    // fabric_get (the implicit guard on dataout() only fires when a response is present).
    rule egress_response;
        ChannelMessage cm = unpack(fabric_get_ctrl.dataout());
        if (cm.body matches tagged Tag_Response .rsp)
            all_poh[rsp.requester_port].put_response(tagged Tag_Response Response {
                request: RequestType { request_id: cm.id, location: loc, ctr: 0, requester_port: rsp.requester_port, target_location: loc, route_yx: False },
                location: rsp.responder_location });
        fabric_get_ctrl.ack();
    endrule
    // Egress data: fabric_get now carries only data (responses are demuxed off in the
    // fabric output unit), so forward it straight to the unit.
    rule egress_data_present;
        unit_recv.datain(fabric_get.dataout());
    endrule
    rule egress_data_ack (unit_recv.accept());
        fabric_get.ack();
    endrule
    method Action set_location(Location location) if (!location_set);
        relocated_location <= tagged Valid location;
        location_set <= True;
    endmethod
endmodule

endpackage
