import Types::*;
import Parameters::*;
import HandshakeTypes::*;
import HandshakeOutput::*;
import InterconnectTypes::*;
import CommitIfc::*;
import FIFOF::*;

// Removing the transport guard permits the second configuration at cycle 30,
// after the real outer end has drained locally but before remote cleanup.
module mkOutputLifetimeCase#(Bool drive_lifetime)(Empty);
    let dut <- mkOutputHandshake(Location { x: 1, y: 2 });
    GlobalPortID target = GlobalPortID {
        sid: StreamID { id: 3, compute_type: ComputeType_CU }, pid: 2 };
    Location target_location = Location { x: 2, y: 3 };
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) end_sent <- mkReg(False);
    Reg#(Bool) reused <- mkReg(False);
    FIFOF#(ResponseChannel) replies <- mkFIFOF;

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule verdict (cycle == 90);
        if (!reused || !end_sent) begin
            $display("FAIL output lifetime did not progress");
            $finish(1);
        end
        if (drive_lifetime) $display("PASS mkHybridOutputLifetimeProbe");
        else $display("PASS mkHybridOutputLegacyProbe");
        $finish(0);
    endrule
`ifndef LIFETIME_BASELINE
    if (drive_lifetime) begin
        rule drive;
            dut.transport_idle(cycle < 5 || cycle >= 60);
        endrule
    end
`endif
    rule configure_first (!configured);
        dut.reconfigure(tagged Valid TargetLoc { gpid: target, location: target_location });
        configured <= True;
    endrule
    rule send_end (configured && cycle >= 5 && !end_sent);
        dut.rcv.datain(pack(ChannelMessage { id: target, body: tagged Tag_EndToken }));
    endrule
    rule answer;
        let rq <- dut.get_next_request_to_scheduler();
        case (rq) matches
            tagged Tag_Request .r: begin
                if (r.request_id != target || r.location != Location { x: 1, y: 2 }
                    || r.target_location != target_location) begin
                    $display("FAIL output request identity"); $finish(1);
                end
                replies.enq(tagged Tag_Response Response { request: r, location: target_location });
            end
            default: begin $display("FAIL unexpected request"); $finish(1); end
        endcase
    endrule
    rule deliver_reply;
        dut.put_response(replies.first);
        replies.deq;
    endrule
    rule accept_end (!end_sent);
        let d = dut.snd.dataout();
        if (d.data != pack(ChannelMessage { id: target, body: tagged Tag_EndToken })) begin
            $display("FAIL outer end changed"); $finish(1);
        end
        dut.snd.ack();
        end_sent <= True;
    endrule
    rule reuse (end_sent && cycle >= 30 && !reused);
        dut.reconfigure(tagged Invalid);
        reused <= True;
        if (drive_lifetime && cycle < 60) begin
            $display("FAIL output reconfigured before transport cleanup at cycle %0d", cycle);
            $finish(1);
        end
    endrule
endmodule

(* synthesize *)
module mkHybridOutputLifetimeProbe(Empty);
    mkOutputLifetimeCase(True);
endmodule

(* synthesize *)
module mkHybridOutputLegacyProbe(Empty);
    mkOutputLifetimeCase(False);
endmodule
