package FreezeHostEndpoint;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Reconfigurable_Any::*;
import HybridVCTransportNode::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import CommitIfc::*;

import FreezeHostProtocol::*;

interface FreezeHostEndpoint;
    interface Put#(ChannelMessageBits) ingress;
    interface Get#(ChannelMessageBits) egress;
    interface Get#(FreezeHostCommand) commands;
    interface Put#(Bit#(16)) results;
endinterface

// Host and service occupy ports 1 and 0 of router (0,0). Both directions
// pass through ordinary source/destination NICs and router flow control.
module mkFreezeHostEndpoint#(HybridTransportNode#(slots) node, Bool initialized)(FreezeHostEndpoint);
    Location here = Location{x:0,y:0};
    GlobalPortID serviceID = GlobalPortID{sid: StreamID{id:0,compute_type:ComputeType_IO},pid:0};
    GlobalPortID hostID = GlobalPortID{sid: StreamID{id:0,compute_type:ComputeType_IO},pid:1};
    Reg#(Bool) opened <- mkReg(False);
    FIFOF#(FreezeHostCommand) commandsq <- mkFIFOF;
    FIFOF#(Bit#(16)) resultq <- mkSizedFIFOF(4);
    Reg#(Bit#(TMul#(MaxReconfigFragments,ReconfigFragmentBits))) assembly <- mkReg(0);
    Reg#(UInt#(8)) expected <- mkReg(0);
    rule open_connections (initialized && !opened);
        node.sources[1].open(here,serviceID,0,0,False);
        node.sources[0].open(here,hostID,0,0,False);
        opened <= True;
    endrule
    for (Integer p=0;p<2;p=p+1) begin
        rule accept_connection;
            ChannelMessage m = unpack(node.destinations[p].requests.dataout);
            if (m.body matches tagged Tag_Request .r)
                node.destinations[p].endpoint_response(r.location, pack(ChannelMessage{id:m.id,
                    body:tagged Tag_Response ChannelMessageResponseType{responder_location:here,requester_port:r.requester_port}}));
            node.destinations[p].requests.ack;
        endrule
        rule accept_response;
            node.sources[p].response.ack;
        endrule
    end
    rule receive_command;
        ChannelMessage m = unpack(node.destinations[0].data_out.dataout);
        case (m.body) matches
            tagged Tag_Reconfig_Fragment .f: begin
                if (f.total != fromInteger(valueOf(MaxReconfigFragments)) || f.idx != expected) begin
                    expected <= 0; assembly <= 0; commandsq.enq(tagged Reject 2);
                end else begin
                    UInt#(16) bitOffset = zeroExtend(f.idx)*fromInteger(valueOf(ReconfigFragmentBits));
                    let next = assembly | (zeroExtend(f.payload) << bitOffset);
                    if (f.idx + 1 == f.total) begin
                        if ((next >> valueOf(ReconfigurableAnyConfigBits)) != 0) commandsq.enq(tagged Reject 2);
                        else commandsq.enq(tagged Configure unpack(truncate(next)));
                        expected <= 0; assembly <= 0;
                    end else begin expected <= expected + 1; assembly <= next; end
                end
            end
            tagged Tag_Data {.d,.st,.lt}: begin
                if (d matches tagged Tag_Tile .t &&& t == 1 &&& expected == 0) commandsq.enq(tagged Start);
                else commandsq.enq(tagged Reject 2);
            end
            default: commandsq.enq(tagged Reject 2);
        endcase
        node.destinations[0].data_out.ack;
    endrule
    rule send_result;
        node.sources[0].put(pack(ChannelMessage{id:hostID,
            body:tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(resultq.first),0,0)}));
        resultq.deq;
    endrule
    interface Put ingress;
        method Action put(ChannelMessageBits bits);
            ChannelMessage m = unpack(bits);
            // End is not a host command: report it through the service without
            // allowing a malformed command to close the persistent NIC stream.
            if (m.body == tagged Tag_EndToken)
                m.body = tagged Tag_Data tuple3(tagged Tag_Tile 0,0,0);
            node.sources[1].put(pack(m));
        endmethod
    endinterface
    interface Get egress;
        method ActionValue#(ChannelMessageBits) get;
            let m = node.destinations[1].data_out.dataout;
            node.destinations[1].data_out.ack;
            return m;
        endmethod
    endinterface
    interface commands = toGet(commandsq);
    interface results = toPut(resultq);
endmodule
endpackage
