import Types::*;
import TestBase::*;
import Parameters::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import FIFOF::*;
import StmtFSM::*;

// Generic passthrough buffers also receive ordinary handshaked streams. End
// must retire that handshake even when credit-less ingress is enabled.
(* synthesize *)
module mkHandshakePassthroughReconfigureTest(Empty);
    FIFOF#(ChannelMessageBits) incoming <- mkFIFOF;
    FIFOF#(ChannelMessageBits) outgoing <- mkFIFOF;
    Location loc = Location {x: 0, y: 0};
    let input_port <- mkInputHandshake(incoming, outgoing, loc);
    GlobalPortID first_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    GlobalPortID next_id = GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles == 200) begin
            $display("FAIL: passthrough input could not retire and reconfigure");
            test_failure();
        end
    endrule
    mkAutoFSM(seq
        action
            input_port.reconfigure(first_id);
            input_port.set_always_active(True);
        endaction
        incoming.enq(pack(ChannelMessage {id: first_id, body: tagged Tag_Request
            ChannelMessageRequestType {location: loc, ctr: 0, requester_port: 0, target_location: loc}}));
        action let response <- input_port.get_response(); endaction
        incoming.enq(pack(ChannelMessage {id: first_id, body: tagged Tag_EndToken}));
        action
            ChannelMessage msg = unpack(outgoing.first);
            outgoing.deq;
            if (msg.body != tagged Tag_EndToken) begin $display("FAIL: missing End"); test_failure(); end
        endaction
        // Always-active ports must still accept another unsolicited stream.
        incoming.enq(pack(ChannelMessage {id: first_id, body: tagged Tag_Data tuple3(tagged Tag_Tile 42, 2, 0)}));
        action
            ChannelMessage msg = unpack(outgoing.first);
            outgoing.deq;
            if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile 42, 2, 0)) begin
                $display("FAIL: unsolicited data after End"); test_failure();
            end
        endaction
        incoming.enq(pack(ChannelMessage {id: first_id, body: tagged Tag_EndToken}));
        outgoing.deq;
        action
            input_port.reconfigure(next_id);
            input_port.set_always_active(False);
        endaction
        incoming.enq(pack(ChannelMessage {id: next_id, body: tagged Tag_Request
            ChannelMessageRequestType {location: loc, ctr: 1, requester_port: 0, target_location: loc}}));
        action
            let response <- input_port.get_response();
            case (response) matches
                tagged Tag_Response .r: if (r.request.request_id != next_id) begin
                    $display("FAIL: response used old configuration"); test_failure();
                end
                default: begin $display("FAIL: expected response"); test_failure(); end
            endcase
            $display("PASS: passthrough End retires handshake, preserves unsolicited ingress, and permits reconfiguration");
        endaction
    endseq);
endmodule
