package HandshakeFabricBridgeTest;

// Unit test for mkHandshakeFabricBridge (defined in ModernHeteroSystem.bsv).
//
// The bridge sits between one (unit, port) and its fabric router port and is the
// core of "handshakes over the interconnect". It must:
//   Leg A  : turn an output handshake's scheduler request into a Tag_Request packet
//            addressed directly to the target's own location, stamped with this unit's
//            location and output-port index.
//   Leg C  : turn an input handshake's location response into a Tag_Response packet
//            addressed to the requester, and on egress intercept incoming Tag_Response
//            packets and deliver them to the matching output handshake (by requester_port).
//   Data   : pass normal data through transparently in both directions.
//
// We drive the bridge with mock handshake/fabric endpoints and assert on each behavior.

import Types::*;
import Parameters::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import HandshakeFabricBridge::*;   // mkHandshakeFabricBridge
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import CommitIfc::*;
import Vector::*;
import FShow::*;

// SendCommit backed by a FIFOF (a controllable source of outgoing items).
function SendCommit#(t) fifoSource(FIFOF#(t) f);
    return interface SendCommit;
        method t dataout() if (f.notEmpty);
            return f.first;
        endmethod
        method Action ack();
            f.deq;
        endmethod
    endinterface;
endfunction

// RecvCommit that captures everything presented to it into a FIFOF.
module mkCaptureRecv#(FIFOF#(t) cap)(RecvCommit#(t)) provisos (Bits#(t, n));
    RWire#(t) w <- mkRWire;
    rule do_capture (w.wget matches tagged Valid .d &&& cap.notFull);
        cap.enq(d);
    endrule
    method Action datain(t d);
        w.wset(d);
    endmethod
    method Bool accept();
        return cap.notFull;
    endmethod
endmodule

(* synthesize *)
module mkHandshakeFabricBridgeTest(Empty);

    Location my_loc          = Location { x: 3, y: 5 };  // the unit hosting this bridge
    Location requester_loc   = Location { x: 7, y: 1 };  // some other unit
    Location target_phys_loc = Location { x: 9, y: 4 };  // Leg A target; distinct from requester_loc
    PortID   bridge_port     = 2;                        // this bridge's port index

    GlobalPortID target = GlobalPortID {
        sid: StreamID { id: 10, compute_type: ComputeType_CU }, pid: 3
    };

    // ---- Mock output handshakes (one per port) ----
    Vector#(NUM_PORTS, FIFOF#(RequestChannel))  req_src  <- replicateM(mkFIFOF); // requests the OH wants to send
    Vector#(NUM_PORTS, FIFOF#(ResponseChannel)) resp_cap <- replicateM(mkFIFOF); // responses delivered to the OH

    function PublicOutputHandshake mkPoh(Integer i);
        return interface PublicOutputHandshake;
            method Action put_response(ResponseChannel response);
                resp_cap[i].enq(response);
            endmethod
            method ActionValue#(RequestChannel) get_next_request_to_scheduler();
                req_src[i].deq;
                return req_src[i].first;
            endmethod
            method Bool has_next_request_to_scheduler();
                return req_src[i].notEmpty;
            endmethod
        endinterface;
    endfunction
    Vector#(NUM_PORTS, PublicOutputHandshake) all_poh = genWith(mkPoh);

    // ---- Mock input handshake (this port's) producing location responses ----
    FIFOF#(ResponseChannel) gpr_src <- mkFIFOF;
    GetPortResponse gpr = interface GetPortResponse;
        method ActionValue#(ResponseChannel) get_port_response();
            gpr_src.deq;
            return gpr_src.first;
        endmethod
        method Bool has_port_response();
            return gpr_src.notEmpty;
        endmethod
    endinterface;

    // ---- Mock unit data out / in ----
    FIFOF#(DataWithPTarget)    unit_send_src <- mkBypassFIFOF;   // unit -> fabric data
    FIFOF#(ChannelMessageBits) unit_recv_cap <- mkSizedFIFOF(8); // fabric -> unit data (captured)
    SendCommit#(DataWithPTarget)    unit_send = fifoSource(unit_send_src);
    RecvCommit#(ChannelMessageBits) unit_recv <- mkCaptureRecv(unit_recv_cap);

    // ---- Mock fabric ports ----
    FIFOF#(DataWithTarget)     fabric_in_cap  <- mkSizedFIFOF(8); // packets injected by the bridge (captured)
    FIFOF#(ChannelMessageBits) fabric_out_src <- mkSizedFIFOF(8); // data packets the fabric delivers to the bridge
    FIFOF#(ChannelMessageBits) fabric_ctrl_out_src <- mkSizedFIFOF(8); // privileged (Tag_Response) egress lane
    RecvCommit#(DataWithTarget)     fabric_recv     <- mkCaptureRecv(fabric_in_cap);
    SendCommit#(ChannelMessageBits) fabric_get      = fifoSource(fabric_out_src);
    SendCommit#(ChannelMessageBits) fabric_get_ctrl = fifoSource(fabric_ctrl_out_src);

    // ---- Device under test ----
    Empty bridge <- mkHandshakeFabricBridge(
        my_loc, 2,
        unit_send, unit_recv,
        all_poh, gpr,
        fabric_recv, fabric_get, fabric_get_ctrl);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout if (cc > 500);
        $display("FAIL: timeout at cycle %0d", cc);
        $finish(1);
    endrule

    function Action fail(String msg);
        return action
            $display("FAIL: %s (cc=%0d)", msg, cc);
            $finish(1);
        endaction;
    endfunction

    mkAutoFSM(seq
        $display("=== Handshake Fabric Bridge Test ===");

        // ---------- Leg A: output handshake request -> Tag_Request to the target ----------
        action
            req_src[2].enq(tagged Tag_Request RequestType {
                request_id: target, location: requester_loc, ctr: 5, requester_port: 0,
                target_location: target_phys_loc });
        endaction
        while (!fabric_in_cap.notEmpty) noAction;
        action
            let dwt = fabric_in_cap.first; fabric_in_cap.deq;
            ChannelMessage cm = unpack(dwt.data);
            $display("[%0d] Leg A injected: dest=(%0d,%0d) ", cc, dwt.x, dwt.y, fshow(cm));
            if (dwt.x != target_phys_loc.x || dwt.y != target_phys_loc.y) fail("Leg A: request not addressed to the target's location");
            if (cm.id != target) fail("Leg A: wrong target id");
            if (cm.body matches tagged Tag_Request .rq) begin
                if (rq.location != my_loc)       fail("Leg A: requester location not stamped");
                if (rq.requester_port != 2)      fail("Leg A: requester_port not stamped to bridge port");
                if (rq.ctr != 5)                 fail("Leg A: ctr not preserved");
            end else
                fail("Leg A: body is not Tag_Request");
            $display("[%0d] PASS Leg A: request injected directly to the target", cc);
        endaction

        // ---------- Leg C egress: input handshake response -> Tag_Response to requester ----------
        action
            gpr_src.enq(tagged Tag_Response Response {
                request: RequestType { request_id: target, location: requester_loc, ctr: 7, requester_port: 2 },
                location: my_loc });
        endaction
        while (!fabric_in_cap.notEmpty) noAction;
        action
            let dwt = fabric_in_cap.first; fabric_in_cap.deq;
            ChannelMessage cm = unpack(dwt.data);
            $display("[%0d] Leg C injected: dest=(%0d,%0d) ", cc, dwt.x, dwt.y, fshow(cm));
            if (dwt.x != requester_loc.x || dwt.y != requester_loc.y) fail("Leg C: response not addressed to requester");
            if (cm.id != target) fail("Leg C: wrong id");
            if (cm.body matches tagged Tag_Response .rsp) begin
                if (rsp.responder_location != my_loc) fail("Leg C: responder_location wrong");
                if (rsp.requester_port != 2)          fail("Leg C: requester_port wrong");
            end else
                fail("Leg C: body is not Tag_Response");
            $display("[%0d] PASS Leg C: response injected to requester", cc);
        endaction

        // ---------- Egress dispatch: incoming Tag_Response -> matching output handshake ----------
        // Responses now arrive on the dedicated privileged lane (fabric_get_ctrl).
        action
            ChannelMessage rcm = ChannelMessage {
                body: tagged Tag_Response ChannelMessageResponseType {
                    responder_location: Location { x: 9, y: 9 }, requester_port: 1 },
                id: target };
            fabric_ctrl_out_src.enq(pack(rcm));
        endaction
        while (!resp_cap[1].notEmpty) noAction;
        action
            let r = resp_cap[1].first; resp_cap[1].deq;
            $display("[%0d] dispatched response to OH[1]: ", cc, fshow(r));
            if (r matches tagged Tag_Response .resp) begin
                if (resp.request.request_id != target)            fail("dispatch: wrong request_id");
                if (resp.location != Location { x: 9, y: 9 })      fail("dispatch: wrong responder location");
            end else
                fail("dispatch: not a Tag_Response");
            if (resp_cap[0].notEmpty || resp_cap[2].notEmpty || resp_cap[3].notEmpty)
                fail("dispatch: response delivered to the wrong output handshake");
            $display("[%0d] PASS egress dispatch: response routed by requester_port", cc);
        endaction

        // ---------- Data passthrough OUT: unit -> fabric ----------
        action
            ChannelMessage dcm = ChannelMessage {
                body: tagged Tag_Data tuple4(tagged Tag_Scalar 42, 0, 0, 0), id: target };
            unit_send_src.enq(DataWithTarget { x: requester_loc.x, y: requester_loc.y, data: pack(dcm) });
        endaction
        while (!fabric_in_cap.notEmpty) noAction;
        action
            let dwt = fabric_in_cap.first; fabric_in_cap.deq;
            ChannelMessage cm = unpack(dwt.data);
            if (dwt.x != requester_loc.x || dwt.y != requester_loc.y) fail("data out: wrong dest");
            if (cm.body matches tagged Tag_Data .d) begin
                if (tpl_1(d) != tagged Tag_Scalar 42) fail("data out: payload corrupted");
            end else
                fail("data out: not Tag_Data");
            $display("[%0d] PASS data passthrough out", cc);
        endaction

        // ---------- Data passthrough IN: fabric -> unit ----------
        action
            ChannelMessage dcm = ChannelMessage {
                body: tagged Tag_Data tuple4(tagged Tag_Scalar 77, 0, 1, 0), id: target };
            fabric_out_src.enq(pack(dcm));
        endaction
        while (!unit_recv_cap.notEmpty) noAction;
        action
            let raw = unit_recv_cap.first; unit_recv_cap.deq;
            ChannelMessage cm = unpack(raw);
            if (cm.body matches tagged Tag_Data .d) begin
                if (tpl_1(d) != tagged Tag_Scalar 77) fail("data in: payload corrupted");
                if (tpl_3(d) != 1)                    fail("data in: end token lost");
            end else
                fail("data in: not Tag_Data");
            $display("[%0d] PASS data passthrough in", cc);
        endaction

        // ---------- Head-of-line regression: response bypasses stuck data ----------
        // Backpressure the unit so a data flit on fabric_get cannot drain, then confirm a
        // Tag_Response on the privileged lane (fabric_get_ctrl) is still delivered. Before
        // the dedicated lane existed, the response shared the fabric egress FIFO with data
        // and would be stuck behind the jammed data flit.
        action $display("[%0d] HoL: backpressuring unit_recv (filling capture FIFO)", cc); endaction
        while (unit_recv_cap.notFull)
            unit_recv_cap.enq(?);
        action
            // Data flit on the data lane: jams at the head of fabric_out_src because
            // unit_recv can no longer accept (capture FIFO is full).
            ChannelMessage dcm = ChannelMessage {
                body: tagged Tag_Data tuple4(tagged Tag_Scalar 5, 0, 0, 0), id: target };
            fabric_out_src.enq(pack(dcm));
        endaction
        delay(3);  // give the bridge cycles to (fail to) drain the jammed data flit
        if (!fabric_out_src.notEmpty) fail("HoL: data flit drained despite backpressure");
        action
            ChannelMessage rcm = ChannelMessage {
                body: tagged Tag_Response ChannelMessageResponseType {
                    responder_location: Location { x: 4, y: 4 }, requester_port: 3 },
                id: target };
            fabric_ctrl_out_src.enq(pack(rcm));
        endaction
        while (!resp_cap[3].notEmpty) noAction;
        action
            let r = resp_cap[3].first; resp_cap[3].deq;
            if (!fabric_out_src.notEmpty) fail("HoL: data flit drained while proving bypass");
            if (r matches tagged Tag_Response .resp) begin
                if (resp.location != Location { x: 4, y: 4 }) fail("HoL: wrong responder location");
            end else
                fail("HoL: not a Tag_Response");
            $display("[%0d] PASS HoL: response delivered while data is head-of-line blocked", cc);
        endaction

        $display("[%0d] === ALL TESTS PASSED ===", cc);
        $finish(0);
    endseq);
endmodule

endpackage
