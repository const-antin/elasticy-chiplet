import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;
import Parameters::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Types::*;
import InterconnectTypes::*;
import TestBase::*;

function ChannelMessageBody mk_scalar_inner_body(Scalar s);
    StopToken st = 0;
    InnerPosition pos = 0;
    EndToken et = 0;
    return tagged Tag_Inner tuple4(tagged Tag_Scalar s, st, pos, et);
endfunction

// ----------------------------------------------------------------
// Rewritten to follow the old (now removed) monolithic handshake test closely:
// - two reconfigurations
// - two scheduler responses (location x=1 and x=2, y=0)
// - one invalidate
// - four output tokens total (including divider tokens)
//
// We keep FIFO bridges because they reproduce the old FIFO-style enqueue/dequeue
// while correctly driving CommitIfc.
// ----------------------------------------------------------------
module mkOutputHandshakeTest (Test);
    Location my_loc = Location { x: 0, y: 0 };
    OutputHandshake_IFC dut <- mkOutputHandshake(my_loc);

    // Drive input "the old FIFO way": keep presenting datain until accept goes high.
    Reg#(Bool) sending <- mkReg(False);
    Reg#(DataWithVTarget) send_payload <- mkRegU;

    // Capture outgoing tokens in a FIFO (closest to the old test's output FIFO).
    // This also ensures we don't miss one-cycle "pulse" outputs (e.g., invalidate divider).
    FIFOF#(DataWithPTarget) out_fifo <- mkSizedFIFOF(8);
    rule capture_out if (out_fifo.notFull);
        let got = dut.snd.dataout;
        dut.snd.ack();
        out_fifo.enq(got);
    endrule

    rule drive_input if (sending);
        dut.rcv.datain(tuple2(send_payload, False));
    endrule

    rule stop_sending if (sending &&& dut.rcv.accept());
        sending <= False;
    endrule

    function Action expect_out(ChannelMessageBody expected_body, GlobalPortID expected_vt, Location expected_loc);
        return action
            if (!out_fifo.notEmpty) begin
                $display("ERROR: expected output but out_fifo is empty");
                test_failure();
            end
            let got = out_fifo.first;
            out_fifo.deq();
            if (got.data.body != expected_body || got.data.id != expected_vt || got.x != expected_loc.x || got.y != expected_loc.y) begin
                $display("ERROR: Output mismatch");
                $display("  got:      ", fshow(got));
                $display("  expected: DataWithPTarget { data: ChannelMessage { body: ",
                         fshow(expected_body), ", id: ", fshow(expected_vt),
                         " }, x: ", fshow(expected_loc.x), ", y: ", fshow(expected_loc.y), " }");
                test_failure();
            end
        endaction;
    endfunction

    GlobalPortID t0 = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID t1 = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 };

    Reg#(GlobalPortID) pending_request_id <- mkRegU;
    mkAutoFSM(
        seq
            $display("Starting simulation");
            dut.reconfigure(tagged Valid t0);
            $display("Reconfigured to 0");
            action
                send_payload <= ChannelMessage { body: mk_scalar_inner_body(0), id: t0, ctr: 0 };
                sending <= True;
            endaction
            $display("Data enqueued");

            // scheduler response 1 (x=1,y=0)
            while (!dut.has_next_request_to_scheduler()) noAction();
            action
                let rq <- dut.get_next_request_to_scheduler();
                pending_request_id <= rq.Tag_Request;
            endaction
            action
                dut.put_response(tagged Tag_Response Response { request_id: pending_request_id, location: Location { x: 1, y: 0 } });
                $display("Put response for request %d to location 1", pending_request_id);
            endaction

            // consume first output (old test printed it)
            $display("Output: (expect data 0)");
            while (!out_fifo.notEmpty) noAction();
            expect_out(mk_scalar_inner_body(0), t0, Location { x: 1, y: 0 });

            while (sending) noAction();
            $display("All data enqueued and used");

            dut.reconfigure(tagged Valid t1);
            $display("Reconfigured to 1");
            action
                send_payload <= ChannelMessage { body: mk_scalar_inner_body(1), id: t1, ctr: 0 };
                sending <= True;
            endaction
            $display("Data enqueued");

            // consume divider for reconfigure to 1 (this was implicitly present in old test's 4 outputs)
            $display("Output: (expect divider 1)");
            while (!out_fifo.notEmpty) noAction();
            expect_out(tagged Tag_Divider, t1, my_loc);

            // scheduler response 2 (x=2,y=0)
            while (!dut.has_next_request_to_scheduler()) noAction();
            action
                let rq <- dut.get_next_request_to_scheduler();
                pending_request_id <= rq.Tag_Request;
            endaction
            action
                dut.put_response(tagged Tag_Response Response { request_id: pending_request_id, location: Location { x: 2, y: 0 } });
                $display("Put response for request %d to location 2", pending_request_id);
            endaction

            // consume second data output (old test printed it)
            $display("Output: (expect data 1)");
            while (!out_fifo.notEmpty) noAction();
            expect_out(mk_scalar_inner_body(1), t1, Location { x: 2, y: 0 });

            while (sending) noAction();
            $display("All data enqueued and used");

            dut.put_response(tagged Tag_Invalidate t1);
            $display("Put invalidate for target 1");

            // consume invalidate divider (old test printed it)
            noAction();
            $display("Output: (expect invalidate divider 1)");
            while (!out_fifo.notEmpty) noAction();
            expect_out(tagged Tag_Divider, t1, Location { x: 2, y: 0 });

            $display("SUCCESS: OutputHandshake test passed");
            $finish(0);
        endseq
    );
endmodule

// ----------------------------------------------------------------
// Rewritten to follow the old (now removed) monolithic handshake test closely.
// ----------------------------------------------------------------
module mkPairCheck (Test);
    OutputHandshake_IFC source <- mkOutputHandshake(Location { x: 0, y: 0 });

    Reg#(Bool) sending <- mkReg(False);
    Reg#(DataWithVTarget) send_payload <- mkRegU;

    // Capture source output tokens in a FIFO (like old data_out_first FIFO).
    FIFOF#(DataWithPTarget) data_out_first <- mkSizedFIFOF(8);
    rule capture_src_out if (data_out_first.notFull);
        let got = source.snd.dataout;
        source.snd.ack();
        data_out_first.enq(got);
    endrule

    rule drive_src_input if (sending);
        source.rcv.datain(tuple2(send_payload, False));
    endrule

    rule stop_src_sending if (sending &&& source.rcv.accept());
        sending <= False;
    endrule

    FIFOF#(ChannelMessage) data_in_second <- mkFIFOF;
    FIFOF#(ChannelMessage) data_out_second <- mkFIFOF;

    // old test used "location = 0"
    InputHandshake_IFC drain <- mkInputHandshake(data_in_second, data_out_second, Location { x: 0, y: 0 });

    GlobalPortID tgt2 = GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID src1 = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID src4 = GlobalPortID { sid: StreamID { id: 4, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID src5 = GlobalPortID { sid: StreamID { id: 5, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID drain3 = GlobalPortID { sid: StreamID { id: 3, compute_type: ComputeType_MU }, pid: 0 };

    function ChannelMessage rq_to_data(RequestChannel rq);
        case (rq) matches
            tagged Tag_Request .rid: return ChannelMessage { body: tagged Tag_Request, id: rid, ctr: 0 };
            tagged Tag_Divider .rid: return ChannelMessage { body: tagged Tag_Divider, id: rid, ctr: 0 };
        endcase
    endfunction

    // Mirror old "rule put_data": forward tokens from source into drain input.
    rule put_data if (data_out_first.notEmpty &&& data_in_second.notFull);
        let o = data_out_first.first;
        data_out_first.deq();
        $display("Forwarding data from first to second: ", fshow(o));
        data_in_second.enq(o.data);
    endrule

    Reg#(RequestChannel) saved_rq <- mkRegU;

    mkAutoFSM(
        seq
            drain.reconfigure(tgt2);
            source.reconfigure(tagged Valid src1);

            action
                send_payload <= ChannelMessage { body: mk_scalar_inner_body(1), id: tgt2, ctr: 0 };
                sending <= True;
            endaction

            // Manually pause drain (old test: divider 1) then send request token from source
            data_in_second.enq(ChannelMessage { body: tagged Tag_Divider, id: src1, ctr: 0 });
            while (!source.has_next_request_to_scheduler()) noAction();
            action
                let rq <- source.get_next_request_to_scheduler();
                saved_rq <= rq;
            endaction
            action
                data_in_second.enq(rq_to_data(saved_rq));
            endaction

            action
                let r <- drain.get_response();
                $display("Response: ", fshow(r));
                source.put_response(r);
            endaction

            repeat(10) noAction();
            $display("Input data should be empty, which is %b", !sending);

            action
                source.reconfigure(tagged Valid src4);
            endaction

            action
                source.reconfigure(tagged Valid src1);
            endaction

            action
                send_payload <= ChannelMessage { body: mk_scalar_inner_body(2), id: tgt2, ctr: 0 };
                sending <= True;
            endaction

            // Divider should have been forwarded via put_data; only send request token.
            while (!source.has_next_request_to_scheduler()) noAction();
            action
                let rq <- source.get_next_request_to_scheduler();
                saved_rq <= rq;
            endaction
            action
                data_in_second.enq(rq_to_data(saved_rq));
            endaction

            action
                let r <- drain.get_response();
                source.put_response(r);
                $display("Put second response");
            endaction

            action
                drain.reconfigure(drain3);
                source.reconfigure(tagged Valid src5);
            endaction

            // Output checks (kept from old test)
            while (!data_out_second.notEmpty) noAction();
            action
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                ChannelMessageBody expected_body = mk_scalar_inner_body(1);
                if (data_out_second.first.body != expected_body) begin
                    $display("ERROR: Data out second body: ", fshow(data_out_second.first.body), " does not match expected: ", fshow(expected_body));
                    test_failure();
                end
            endaction

            while (!data_out_second.notEmpty) noAction();
            action
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                ChannelMessageBody expected_body = mk_scalar_inner_body(2);
                if (data_out_second.first.body != expected_body) begin
                    $display("ERROR: Data out second body: ", fshow(data_out_second.first.body), " does not match expected: ", fshow(expected_body));
                    test_failure();
                end
            endaction

            while (!data_out_second.notEmpty) noAction();
            action
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                Bool got_divider = case (data_out_second.first.body) matches
                    tagged Tag_Divider: True;
                    default: False;
                endcase;
                if (!got_divider || data_out_second.first.id != src5) begin
                    $display("ERROR: Expected divider for ", fshow(src5), " but got: ", fshow(data_out_second.first));
                    test_failure();
                end
            endaction

            $display("SUCCESS: Pair check passed");
            $finish(0);
        endseq
    );
endmodule



