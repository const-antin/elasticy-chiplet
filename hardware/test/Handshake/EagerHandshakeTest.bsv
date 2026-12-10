package EagerHandshakeTest;
import HandshakeOutput::*;
import HandshakeTypes::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import StmtFSM::*;
import CommitIfc::*;
import FIFOF::*;

(* synthesize *)
module mkEagerHandshakeTest(Empty);
    Location here = Location{x:0,y:0};
    Location there = Location{x:3,y:2};
    GlobalPortID a = GlobalPortID{sid:StreamID{id:7,compute_type:ComputeType_CU},pid:1};
    GlobalPortID b = GlobalPortID{sid:StreamID{id:8,compute_type:ComputeType_CU},pid:2};
    OutputHandshake_IFC h <- mkOutputHandshake(here);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(8)) requests <- mkReg(0);
    Reg#(RequestType) request <- mkRegU;
    FIFOF#(ChannelMessageBits) outgoing <- mkSizedFIFOF(2);
    Reg#(Bool) drain <- mkReg(False);

    Reg#(UInt#(8)) received <- mkReg(0);
    Reg#(Bool) transport_free <- mkReg(True);
    Reg#(Bool) try_next_config <- mkReg(False);
    Reg#(Bool) next_config_done <- mkReg(False);
    rule drive_transport; h.transport_idle(transport_free); endrule
    rule try_reconfigure(try_next_config && !next_config_done);
        h.reconfigure(tagged Valid TargetLoc{gpid:b,location:there});
        next_config_done <= True;
    endrule
    rule tick;
        cycle <= cycle + 1;
        if(cycle==200) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule capture_request;
        let r <- h.get_next_request_to_scheduler;
        case(r) matches
            tagged Tag_Request .q: begin request <= q; requests <= requests + 1; end
            default: begin $display("FAIL unexpected control"); $finish(1); end
        endcase
    endrule
    rule drive; h.rcv.datain(outgoing.first); endrule
    rule sent(outgoing.notEmpty && h.rcv.accept); outgoing.deq; endrule
    rule consume(drain);
        let d=h.snd.dataout;
        if(d.data != outgoing.first || d.x != there.x || d.y != there.y) begin
            $display("FAIL corrupted payload or route"); $finish(1);
        end
        h.snd.ack;
        received <= received+1;
    endrule
    mkAutoFSM(seq
        h.reconfigure(tagged Invalid);
        delay(8);
        action
            if(requests!=0) begin $display("FAIL invalid target opened"); $finish(1); end
        endaction
        h.reconfigure(tagged Valid TargetLoc{gpid:a,location:there});
        delay(8);
        action
            if(requests!=1 || request.request_id!=a || request.target_location!=there) begin
                $display("FAIL expected request before first payload, requests=%0d",requests); $finish(1);
            end
        endaction
        action
            RequestType wrong=request; wrong.request_id=b;
            h.put_response(tagged Tag_Response Response{request:wrong,location:there});
        endaction
        action
            outgoing.enq(pack(ChannelMessage{id:a,body:tagged Tag_Data tuple3(tagged Tag_Scalar 3, unpack(0), unpack(0))})); drain <= True;
        endaction
        outgoing.enq(pack(ChannelMessage{id:a,body:tagged Tag_EndToken}));
        delay(5);
        action
            if(received!=0) begin $display("FAIL sent before matching readiness"); $finish(1); end
            drain <= False;
        endaction
        h.put_response(tagged Tag_Response Response{request:request,location:there});
        delay(5);
        action
            if(!outgoing.notEmpty || received!=0) begin $display("FAIL ignored backpressure"); $finish(1); end
            drain <= True;
        endaction
        await(received==2);
        delay(5);
        action
            if(requests!=1) begin $display("FAIL reopened completed stream"); $finish(1); end
        endaction
        action transport_free <= False; try_next_config <= True; endaction
        delay(5);
        action
            if(next_config_done || requests!=1) begin $display("FAIL reconfigured before remote transport drained"); $finish(1); end
            transport_free <= True;
        endaction
        await(next_config_done);
        try_next_config <= False;
        delay(8);
        action
            if(requests!=2 || request.request_id!=b) begin $display("FAIL next target not opened"); $finish(1); end
        endaction
        h.put_response(tagged Tag_Response Response{request:request,location:there});
        delay(5);
        action
            if(received!=2 || requests!=2) begin $display("FAIL early response fabricated output or reopened"); $finish(1); end
            outgoing.enq(pack(ChannelMessage{id:b,body:tagged Tag_EndToken}));
        endaction
        await(received==3);
        delay(5);
        h.reconfigure(tagged Invalid);
        delay(5);
        action
            if(requests!=2) begin $display("FAIL spurious reopen"); $finish(1); end
            $display("PASS eager request, invalid target, matching response, data, backpressure, End and transport-guarded reconfiguration");
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
