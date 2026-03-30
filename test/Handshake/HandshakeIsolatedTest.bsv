package HandshakeIsolatedTest;

import Types::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Parameters::*;
import InterconnectTypes::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;

function ChannelMessageBits mk_data_msg(GlobalPortID target, Scalar s, EndToken et);
    return pack(ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Scalar s, 0, et),
        id: target,
        ctr: 0
    });
endfunction

(* synthesize *)
module mkHandshakeIsolatedTest(Empty);
    Location src_loc  = Location { x: 0, y: 0 };
    Location sink_loc = Location { x: 1, y: 0 };

    GlobalPortID target_id = GlobalPortID {
        sid: StreamID { id: 10, compute_type: ComputeType_MU }, pid: 0
    };

    // ---- Source (output handshake) ----
    OutputHandshake_IFC source <- mkOutputHandshake(src_loc);

    // ---- Sink (input handshake) ----
    FIFOF#(ChannelMessageBits) sink_from_ic    <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) sink_to_compute <- mkSizedFIFOF(8);
    InputHandshake_IFC sink <- mkInputHandshake(sink_from_ic, sink_to_compute, sink_loc);

    // ---- Drive data into source (simulates group attach_out) ----
    Reg#(Bool) src_sending <- mkReg(False);
    Reg#(DataWithVTarget) src_payload <- mkRegU;

    rule drive_source if (src_sending);
        source.rcv.datain(src_payload);
    endrule

    rule stop_source if (src_sending && source.rcv.accept);
        src_sending <= False;
    endrule

    // ---- Bridge: source output -> sink input (simulates interconnect) ----
    rule capture_and_forward;
        let d = source.snd.dataout;
        source.snd.ack;
        sink_from_ic.enq(d.data);
    endrule

    // ---- Route requests: source -> scheduler -> sink (simulates scheduler) ----
    rule route_request if (source.has_next_request_to_scheduler);
        let rq <- source.get_next_request_to_scheduler;
        $display("  [sched] request: ", fshow(rq));
        case (rq) matches
            tagged Tag_Request .rt: begin
                ChannelMessage req_cm = ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType {
                        location: rt.location, ctr: rt.ctr
                    },
                    id: rt.request_id,
                    ctr: 0
                };
                sink_from_ic.enq(pack(req_cm));
            end
        endcase
    endrule

    // ---- Route responses: sink -> source ----
    rule route_response if (sink.has_response);
        let resp <- sink.get_response;
        source.put_response(resp);
        $display("  [sched] response: ", fshow(resp));
    endrule

    // ---- Cycle counter + timeout ----
    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule

    rule timeout if (cc > 300);
        $display("FAIL: timeout at cycle %0d", cc);
        $finish(1);
    endrule

    // ================================================================
    mkAutoFSM(seq
        $display("=== Handshake Isolated Test ===");

        // ---- Phase 1: Configure both sides ----
        action
            source.reconfigure(tagged Valid target_id);
            sink.reconfigure(target_id);
            $display("[%0d] configured source + sink", cc);
        endaction

        // ---- Phase 2: Send data (et=0) — triggers Idle->WaitForResp->Configured ----
        action
            src_payload <= mk_data_msg(target_id, 42, 0);
            src_sending <= True;
        endaction
        while (!sink_to_compute.notEmpty) noAction;
        action
            sink_to_compute.deq;
            $display("[%0d] sink got data 1 (et=0)", cc);
        endaction
        while (src_sending) noAction;

        // ---- Phase 3: Send another data (et=0) ----
        action
            src_payload <= mk_data_msg(target_id, 99, 0);
            src_sending <= True;
        endaction
        while (!sink_to_compute.notEmpty) noAction;
        action
            sink_to_compute.deq;
            $display("[%0d] sink got data 2 (et=0)", cc);
        endaction
        while (src_sending) noAction;

        // ---- Phase 4: Send data WITH end_token ----
        action
            src_payload <= mk_data_msg(target_id, 77, 1);
            src_sending <= True;
            $display("[%0d] sending end_token data", cc);
        endaction
        while (!sink_to_compute.notEmpty) noAction;
        action
            let raw = sink_to_compute.first;
            sink_to_compute.deq;
            ChannelMessage cm = unpack(raw);
            $display("[%0d] sink got end_token data: ", cc, fshow(cm));
            if (cm.body matches tagged Tag_Data .d) begin
                if (tpl_3(d) != 1) begin
                    $display("FAIL: expected et=1");
                    $finish(1);
                end
            end
        endaction
        while (src_sending) noAction;

        // Let apply_idle_on_drain fire (source needs input_wire Invalid for one cycle)
        repeat(5) noAction;

        // ---- Phase 5: Verify the completed flag ----
        // Present NEW data on the source input — should be IGNORED because completed=True
        action
            src_payload <= mk_data_msg(target_id, 999, 0);
            src_sending <= True;
            $display("[%0d] presenting new data after end_token (should be ignored)", cc);
        endaction
        repeat(10) noAction;
        action
            if (source.has_next_request_to_scheduler) begin
                $display("FAIL: source generated a spurious request after end_token!");
                $finish(1);
            end
            $display("[%0d] PASS: no spurious request after end_token", cc);
        endaction
        action
            src_sending <= False;
        endaction

        // ---- Phase 6: Verify sink is back to Idle ----
        action
            if (!sink.can_reconfigure) begin
                $display("FAIL: sink should be reconfigurable after end_token");
                $finish(1);
            end
            $display("[%0d] PASS: sink is reconfigurable", cc);
        endaction

        // ---- Phase 7: Reconfigure for second context ----
        action
            GlobalPortID target2 = GlobalPortID {
                sid: StreamID { id: 20, compute_type: ComputeType_MU }, pid: 0
            };
            source.reconfigure(tagged Valid target2);
            sink.reconfigure(target2);
            $display("[%0d] reconfigured for second context (stream 20)", cc);
        endaction

        // ---- Phase 8: Send data on second context ----
        action
            GlobalPortID target2 = GlobalPortID {
                sid: StreamID { id: 20, compute_type: ComputeType_MU }, pid: 0
            };
            src_payload <= mk_data_msg(target2, 200, 0);
            src_sending <= True;
            $display("[%0d] sending data on second context", cc);
        endaction
        while (!sink_to_compute.notEmpty) noAction;
        action
            sink_to_compute.deq;
            $display("[%0d] sink got data on second context (et=0)", cc);
        endaction
        while (src_sending) noAction;

        // Send end_token on second context
        action
            GlobalPortID target2 = GlobalPortID {
                sid: StreamID { id: 20, compute_type: ComputeType_MU }, pid: 0
            };
            src_payload <= mk_data_msg(target2, 201, 1);
            src_sending <= True;
        endaction
        while (!sink_to_compute.notEmpty) noAction;
        action
            sink_to_compute.deq;
            $display("[%0d] sink got end_token on second context", cc);
        endaction
        while (src_sending) noAction;
        repeat(5) noAction;

        // Verify no spurious request after second end_token
        action
            src_payload <= mk_data_msg(target_id, 888, 0);
            src_sending <= True;
        endaction
        repeat(10) noAction;
        action
            if (source.has_next_request_to_scheduler) begin
                $display("FAIL: spurious request after second end_token!");
                $finish(1);
            end
            $display("[%0d] PASS: no spurious request after second end_token", cc);
            src_sending <= False;
        endaction

        $display("[%0d] === ALL TESTS PASSED ===", cc);
        $finish(0);
    endseq);
endmodule

endpackage
