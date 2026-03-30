import Types::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import OutputUnit::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import FShow::*;
import TestBase::*;

function ChannelMessage mk_data_msg(GlobalPortID target, Scalar s, EndToken et);
    return ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Scalar s, 0, et),
        id: target,
        ctr: 0
    };
endfunction

function ChannelMessage mk_inner_msg(GlobalPortID target, Scalar s, EndToken et);
    return ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Scalar s, 0, 0, et),
        id: target,
        ctr: 0
    };
endfunction

// End token via the Tag_EndToken Data variant (inside Tag_Data)
function ChannelMessage mk_end_token_msg(GlobalPortID target);
    return ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_EndToken, 0, 0),
        id: target,
        ctr: 0
    };
endfunction

// ==========================================================================
// Test 1: OutputUnit — reconfigure, send data with end token, verify
//         connection closes, reconfigure again
// ==========================================================================
module mkOutputUnitEndTokenTest (Test);
    OutputUnit_IFC ou <- mkOutputUnit;

    Reg#(Bool) sending <- mkReg(False);
    Reg#(Tuple2#(ChannelMessageBits, Bool)) send_data <- mkRegU;

    rule drive_data if (sending);
        ou.recv.datain(send_data);
    endrule

    rule stop_send if (sending && ou.recv.accept());
        sending <= False;
    endrule

    GlobalPortID t0 = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID t1 = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 };
    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_MU };
    StreamID sid1 = StreamID { id: 1, compute_type: ComputeType_MU };

    mkAutoFSM(seq
        $display("=== OutputUnit End Token Test ===");

        // 1. Reconfigure with valid target — connection should be open
        ou.reconfigure(sid0, tagged Valid t0);
        $display("Configured to target t0, has_open=%b (expect 1)", ou.has_open_connection());

        // 2. Send regular data (no end token)
        action
            send_data <= tuple2(pack(mk_inner_msg(t0, 42, 0)), False);
            sending <= True;
        endaction
        // Ack the output
        action
            let d = ou.send.dataout;
            ou.send.ack();
            $display("Got regular data from OU: ", fshow(d));
        endaction
        while (sending) noAction;
        $display("After regular data: has_open=%b (expect 1)", ou.has_open_connection());

        // 3. Send data with end token
        action
            send_data <= tuple2(pack(mk_inner_msg(t0, 99, 1)), False);
            sending <= True;
        endaction
        action
            let d = ou.send.dataout;
            ou.send.ack();
            $display("Got end-token data from OU: ", fshow(d));
        endaction
        while (sending) noAction;
        noAction;
        $display("After end token: has_open=%b (expect 0)", ou.has_open_connection());
        action
            if (ou.has_open_connection()) begin
                $display("FAIL: connection should be closed after end token");
                test_failure();
            end
        endaction

        // 4. Reconfigure to a new target — should succeed since connection is closed
        ou.reconfigure(sid1, tagged Valid t1);
        $display("Reconfigured to target t1, has_open=%b (expect 1)", ou.has_open_connection());
        action
            if (!ou.has_open_connection()) begin
                $display("FAIL: connection should be open after reconfigure with valid target");
                test_failure();
            end
        endaction

        // 5. Test Tag_EndToken Data variant — close via Tag_Data(Tag_EndToken, ...)
        action
            send_data <= tuple2(pack(mk_end_token_msg(t1)), False);
            sending <= True;
            $display("Sending Tag_EndToken data variant");
        endaction
        action
            let d = ou.send.dataout;
            ou.send.ack();
            $display("Got Tag_EndToken from OU: ", fshow(d));
        endaction
        while (sending) noAction;
        noAction;
        $display("After Tag_EndToken: has_open=%b (expect 0)", ou.has_open_connection());
        action
            if (ou.has_open_connection()) begin
                $display("FAIL: connection should be closed after Tag_EndToken");
                test_failure();
            end
        endaction

        // 6. Reconfigure to Invalid (no target) after reopening
        ou.reconfigure(sid1, tagged Valid t1);
        action
            send_data <= tuple2(pack(mk_inner_msg(t1, 77, 1)), False);
            sending <= True;
        endaction
        action
            let d = ou.send.dataout;
            ou.send.ack();
        endaction
        while (sending) noAction;
        noAction;
        ou.reconfigure(sid1, tagged Invalid);
        $display("Reconfigured to Invalid, has_open=%b (expect 0)", ou.has_open_connection());

        $display("=== OutputUnit End Token Test PASSED ===");
        test_success();
    endseq);
endmodule

// ==========================================================================
// Test 2: Full handshake pair — OutputHandshake <-> InputHandshake
//         connected via manual bridging, end token closes both sides
// ==========================================================================
module mkHandshakeEndTokenPairTest (Test);
    Location src_loc = Location { x: 0, y: 0 };
    Location sink_loc = Location { x: 1, y: 0 };

    // --- Source (output) side ---
    OutputHandshake_IFC source <- mkOutputHandshake(src_loc);

    Reg#(Bool) src_sending <- mkReg(False);
    Reg#(Tuple2#(DataWithVTarget, Bool)) src_payload <- mkRegU;

    rule drive_source if (src_sending);
        source.rcv.datain(src_payload);
    endrule
    rule stop_source if (src_sending && source.rcv.accept());
        src_sending <= False;
    endrule

    FIFOF#(DataWithPTarget) src_out <- mkSizedFIFOF(8);
    rule capture_src_out;
        if (source.snd_maybe.dataout matches tagged Valid .d) begin
            source.snd_maybe.ack();
            src_out.enq(d);
        end
    endrule

    // --- Sink (input) side ---
    FIFOF#(ChannelMessageBits) sink_from_ic <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) sink_to_compute <- mkSizedFIFOF(8);
    InputHandshake_IFC sink <- mkInputHandshake(sink_from_ic, sink_to_compute, sink_loc);

    // --- Identities ---
    GlobalPortID target_id = GlobalPortID { sid: StreamID { id: 10, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID sink_port = GlobalPortID { sid: StreamID { id: 10, compute_type: ComputeType_MU }, pid: 0 };

    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    rule count_cycles;
        cycle_count <= cycle_count + 1;
        if (cycle_count > 500) begin
            $display("FAIL: test timed out at cycle %0d", cycle_count);
            test_failure();
        end
    endrule

    // Forward source output into sink input (simulating interconnect)
    rule bridge_src_to_sink if (src_out.notEmpty && sink_from_ic.notFull);
        let pkt = src_out.first;
        src_out.deq();
        sink_from_ic.enq(pkt.data);
        $display("[CC %0d] Bridge: forwarded packet to sink", cycle_count);
    endrule

    // Forward sink responses back to source
    rule bridge_sink_response if (sink.has_response());
        let resp <- sink.get_response();
        source.put_response(resp);
        $display("[CC %0d] Bridge: forwarded response to source: ", cycle_count, fshow(resp));
    endrule

    Reg#(UInt#(8)) phase <- mkReg(0);

    mkAutoFSM(seq
        $display("=== Handshake End Token Pair Test ===");

        // --- Phase 1: Configure both sides ---
        source.reconfigure(tagged Valid target_id);
        sink.reconfigure(sink_port);
        $display("[CC %0d] Phase 1: Both sides configured", cycle_count);
        $display("  source can_reconfigure (expect: wait) — sink can_reconfigure=%b, ready_for_new_data=%b",
                 sink.can_reconfigure(), sink.ready_for_new_data());

        // --- Phase 2: Send first data token (triggers connection setup) ---
        action
            src_payload <= tuple2(pack(mk_inner_msg(target_id, 1, 0)), False);
            src_sending <= True;
            $display("[CC %0d] Phase 2: Enqueuing data token 1 (no end)", cycle_count);
        endaction
        while (src_sending) noAction;

        // Wait for request to be generated, forwarded, responded to
        while (!source.has_next_request_to_scheduler()) noAction;
        action
            let rq <- source.get_next_request_to_scheduler();
            $display("[CC %0d] Source generated request to scheduler: ", cycle_count, fshow(rq));
            case (rq) matches
                tagged Tag_Request .rt: begin
                    source.put_response(tagged Tag_Response Response {
                        request: rt,
                        location: sink_loc
                    });
                    $display("[CC %0d] Injected scheduler response -> sink_loc", cycle_count);
                end
                default: begin
                    $display("FAIL: expected Tag_Request, got: ", fshow(rq));
                    test_failure();
                end
            endcase
        endaction

        // Wait for data to arrive at sink
        while (!sink_to_compute.notEmpty) noAction;
        action
            let raw = sink_to_compute.first;
            sink_to_compute.deq();
            ChannelMessage cm = unpack(raw);
            $display("[CC %0d] Sink received data 1: ", cycle_count, fshow(cm));
            if (cm.body matches tagged Tag_Inner .t) begin
                if (tpl_4(t) != 0) begin
                    $display("FAIL: unexpected end token on data 1");
                    test_failure();
                end
            end else begin
                $display("FAIL: expected Tag_Inner, got: ", fshow(cm.body));
                test_failure();
            end
        endaction
        $display("[CC %0d] Sink can_reconfigure=%b (expect 0, connection is active)", cycle_count, sink.can_reconfigure());

        // --- Phase 3: Send second data token (no end) ---
        action
            src_payload <= tuple2(pack(mk_inner_msg(target_id, 2, 0)), False);
            src_sending <= True;
        endaction
        while (src_sending) noAction;
        while (!sink_to_compute.notEmpty) noAction;
        action
            sink_to_compute.deq();
            $display("[CC %0d] Sink received data 2", cycle_count);
        endaction

        // --- Phase 4: Send data with END TOKEN ---
        action
            src_payload <= tuple2(pack(mk_inner_msg(target_id, 3, 1)), False);
            src_sending <= True;
            $display("[CC %0d] Phase 4: Sending data 3 WITH end token", cycle_count);
        endaction
        while (src_sending) noAction;

        // Wait for end token to reach sink
        while (!sink_to_compute.notEmpty) noAction;
        action
            let raw = sink_to_compute.first;
            sink_to_compute.deq();
            ChannelMessage cm = unpack(raw);
            $display("[CC %0d] Sink received data 3 (end token): ", cycle_count, fshow(cm));
            if (cm.body matches tagged Tag_Inner .t) begin
                if (tpl_4(t) != 1) begin
                    $display("FAIL: expected end token == 1");
                    test_failure();
                end
            end
        endaction

        // Give a few cycles for the close handshake (Terminate) to propagate
        repeat(10) noAction;

        // --- Phase 5: Verify sink is back to Idle ---
        $display("[CC %0d] Phase 5: sink can_reconfigure=%b (expect 1)", cycle_count, sink.can_reconfigure());
        $display("[CC %0d]          sink ready_for_new_data=%b (expect 1)", cycle_count, sink.ready_for_new_data());
        action
            if (!sink.can_reconfigure()) begin
                $display("FAIL: sink should be reconfigurable after end token");
                test_failure();
            end
        endaction

        // --- Phase 6: Drain any Terminate that arrived at sink and verify ---
        // The source sends a Terminate after end token; it flows through the bridge.
        // The sink should absorb it and stay Idle.
        repeat(5) noAction;
        $display("[CC %0d] Phase 6: sink still can_reconfigure=%b (expect 1)", cycle_count, sink.can_reconfigure());

        // --- Phase 7: Reconfigure both sides to a new stream ---
        action
            GlobalPortID new_target = GlobalPortID { sid: StreamID { id: 20, compute_type: ComputeType_MU }, pid: 0 };
            source.reconfigure(tagged Valid new_target);
            sink.reconfigure(new_target);
            $display("[CC %0d] Phase 7: Reconfigured both sides to stream 20", cycle_count);
        endaction

        // --- Phase 8: Send one data + end token on new stream to verify re-use ---
        action
            GlobalPortID new_target = GlobalPortID { sid: StreamID { id: 20, compute_type: ComputeType_MU }, pid: 0 };
            src_payload <= tuple2(pack(mk_inner_msg(new_target, 100, 1)), False);
            src_sending <= True;
            $display("[CC %0d] Phase 8: Sending data 100 with end token on new stream", cycle_count);
        endaction
        while (src_sending) noAction;

        // Handle second connection's request/response
        while (!source.has_next_request_to_scheduler()) noAction;
        action
            let rq <- source.get_next_request_to_scheduler();
            case (rq) matches
                tagged Tag_Request .rt: begin
                    source.put_response(tagged Tag_Response Response {
                        request: rt,
                        location: sink_loc
                    });
                end
            endcase
        endaction

        while (!sink_to_compute.notEmpty) noAction;
        action
            let raw = sink_to_compute.first;
            sink_to_compute.deq();
            ChannelMessage cm = unpack(raw);
            $display("[CC %0d] Sink received data 100 on new stream: ", cycle_count, fshow(cm));
            if (cm.body matches tagged Tag_Inner .t) begin
                if (tpl_4(t) != 1) begin
                    $display("FAIL: expected end token on new stream");
                    test_failure();
                end
            end
        endaction

        repeat(10) noAction;
        $display("[CC %0d] Final: sink can_reconfigure=%b (expect 1)", cycle_count, sink.can_reconfigure());
        action
            if (!sink.can_reconfigure()) begin
                $display("FAIL: sink should be reconfigurable after second end token");
                test_failure();
            end
        endaction

        $display("=== Handshake End Token Pair Test PASSED ===");
        test_success();
    endseq);
endmodule
