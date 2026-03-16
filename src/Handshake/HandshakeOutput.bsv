import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;

import Types::*;
import InterconnectTypes::*;
import Parameters::*;

import HandshakeTypes::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_HANDSHAKEOUTPUT
    `define DEBUG_HANDSHAKEOUTPUT_DISPLAY(args) $display args
`else
    `define DEBUG_HANDSHAKEOUTPUT_DISPLAY(args) if (False) $display args
`endif

function ChannelMessage as_channel_message(DataWithVTarget data);
    return unpack(data);
endfunction

interface OutputHandshake_IFC;

    // Important: This one has to be called with the ID of the TARGET, not with the ID of the unit itself.
    method Action reconfigure(Maybe#(GlobalPortID) new_id);
    method Action put_response(ResponseChannel response);

    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();

    interface SendCommit#(DataWithPTarget) snd;
    interface SendCommit#(Maybe#(DataWithPTarget)) snd_maybe;
    interface RecvCommit#(Tuple2#(DataWithVTarget, Bool)) rcv;
endinterface

typedef union tagged {
    void Idle;
    RequestCtrType WaitingForResponse;
    Tuple2#(RequestCtrType, Location) Configured;
} OutputUnitState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkOutputHandshake#(Location location) (OutputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;

    PulseWire deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_reconfigure <- mkPulseWireOR;

    FIFOF#(ResponseChannel) response_fifo <- mkBypassFIFOF;
    FIFOF#(RequestChannel) request_to_scheduler <- mkBypassFIFOF;

    Reg#(UInt#(8)) request_ctr <- mkReg(0);

    Reg#(OutputUnitState) state[2] <- mkCReg(2, Idle);
    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);

    Reg#(Maybe#(Tuple2#(GlobalPortID, Location))) pending_reconfigure[2] <- mkCReg(2, tagged Invalid);

    Wire#(Maybe#(Tuple2#(DataWithVTarget, Bool))) input_wire <- mkDWire(tagged Invalid);
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Maybe#(DataWithPTarget)) output_wire <- mkDWire(tagged Invalid);

    rule forward_output if (!reconfigure_pulse);
        Bool should_deq_from_response_fifo = False;
    
        if (pending_reconfigure[0] matches tagged Valid {.cfg, .target}) begin
            may_deq_from_reconfigure.send();
            let new_output_wire = tagged Valid DataWithPTarget { data: pack(ChannelMessage { body: tagged Tag_Terminate ChannelMessageRequestType {location: target, ctr: request_ctr - 1}, id: cfg}), x: target.x, y: target.y };
            output_wire <= new_output_wire;
            `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Attached from pending reconfigure: ", fshow(new_output_wire)));
            if (input_wire matches tagged Valid .in &&& tpl_2(in))
                `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("WARNING: pending_reconfigure is blocking credit-free input (e.g. Unblock) from OutputUnit: ", fshow(tpl_1(in))));
        end else if (input_wire matches tagged Valid .in &&& tpl_2(in)) begin
            let new_output_wire = tagged Valid DataWithPTarget { data: pack(tpl_1(in)), x: 0, y: 0 };
            output_wire <= new_output_wire;
            `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Attached from input wire: ", fshow(new_output_wire)));
        end else begin
            case (state[0]) matches
                tagged Idle: begin
                    if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Reject .invalidate) begin
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Dropping a response for invalidate since we are idle"));
                        should_deq_from_response_fifo = True;
                    end
                    if (input_wire matches tagged Valid .in) begin
                        state[0] <= tagged WaitingForResponse request_ctr;
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: Idle -> WaitingForResponse"));
                        current_config <= tagged Valid as_channel_message(tpl_1(in)).id;
                        request_to_scheduler.enq(tagged Tag_Request RequestType { request_id: as_channel_message(tpl_1(in)).id, location: location, ctr: request_ctr });
                        request_ctr <= request_ctr + 1;
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Enqueued request for target %d", as_channel_message(tpl_1(in)).id));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("New state is WaitingForResponse"));
                    end
                end
                tagged WaitingForResponse .ctr: begin
                    if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Response .resp &&&
                        resp.request.request_id == current_config.Valid &&&
                        resp.request.ctr == ctr) begin
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Processing response for request %d to location %d", resp.request.request_id, resp.request.location));
                        state[0] <= tagged Configured tuple2(ctr, resp.location);
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: WaitingForResponse -> Configured"));
                        if (input_wire matches tagged Valid .in) begin
                            output_wire <= tagged Valid DataWithPTarget { data: pack(tpl_1(in)), x: resp.location.x, y: resp.location.y };
                        end
                        should_deq_from_response_fifo = True;
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("New state is Configured"));
                    end else if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Reject .invalidate &&&
                        invalidate == current_config.Valid) begin
                        state[0] <= Idle;
                        should_deq_from_response_fifo = True;
                        request_to_scheduler.enq(tagged Tag_Terminate RequestType {request_id: current_config.Valid, location: location, ctr: ctr});
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Request was invalidated before connection was established. Trying again."));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: WaitingForResponse -> Idle"));
                    end
                end
                tagged Configured {.ctr, .location}: begin
                    if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Reject .invalidate &&&
                        current_config matches tagged Valid .cfg &&&
                        invalidate == cfg) begin
                        output_wire <= tagged Valid DataWithPTarget { data: pack(ChannelMessage { body: tagged Tag_Terminate ChannelMessageRequestType {location: location, ctr: ctr}, id: current_config.Valid}), x: location.x, y: location.y };
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Received invalidate, setting output wire to Cancel for target", fshow(current_config.Valid)));
                        // TODO: If the output is blocked here, we cannot enqueue the Divider. This might be a problem!
                        may_deq_from_response_fifo.send();

                    end else if (input_wire matches tagged Valid .in &&& !tpl_2(in)) begin
                        output_wire <= tagged Valid DataWithPTarget { data: pack(tpl_1(in)), x: location.x, y: location.y };
                        // `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Enqueued data for target %d", as_channel_message(tpl_1(in)).id));
                    end
                end
            endcase
            if (response_fifo.notEmpty) begin
                if (response_fifo.first matches tagged Tag_Response .resp &&& resp.request.request_id == current_config.Valid &&& resp.request.ctr == request_ctr - 1) begin
                    end else if (response_fifo.first matches tagged Tag_Reject .invalidate &&& current_config matches tagged Valid .cfg) begin end else
                    begin
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Element in response FIFO that is not for this unit. This should not happen. The element is: ", fshow(response_fifo.first)));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Current config: ", fshow(current_config)));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("My location: ", fshow(location)));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Request ctr: ", fshow(request_ctr)));
                        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("I assume this belongs to a stale request and we can just dequeue it. I assume it was invalidated by the scheduler and the output port is already closed."));
                        
                        should_deq_from_response_fifo = True;
                end
            end

            if (should_deq_from_response_fifo) begin
                deq_from_response_fifo.send();
            end
        end
    endrule

    (* fire_when_enabled *)
    rule apply_response_fifo_decision if (deq_from_response_fifo);
        response_fifo.deq();
    endrule

    // rule display_response_fifo_first;
    //     $display("First element in response FIFO: ", fshow(response_fifo.first));
    //     $display("Current config: ", fshow(current_config));
    //     $display("Current state: ", fshow(state[0]));
    // endrule 

    method Action reconfigure(Maybe#(GlobalPortID) new_id);
        // Send a request to close the output connection if it had been
        // requested to be opened before.
        current_config <= new_id;
        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("State transition: ", fshow(state[0]), " -> Idle"));
        state[0] <= Idle;
        case (state[0]) matches
            tagged WaitingForResponse .ctr: begin
                request_to_scheduler.enq(tagged Tag_Terminate RequestType {request_id: current_config.Valid, location: location, ctr: ctr});
            end
            tagged Configured {.ctr, .location}: begin
                pending_reconfigure[0] <= tagged Valid tuple2(current_config.Valid, location);
            end
        endcase
    endmethod

    method Action put_response(ResponseChannel response);
        if (state[0] matches tagged WaitingForResponse .ctr &&& response matches tagged Tag_Response .resp &&& current_config matches tagged Valid .cfg &&& resp.request.request_id == cfg &&& resp.request.ctr == ctr) begin
            response_fifo.enq(response);
        end else if (response matches tagged Tag_Reject .invalidate &&& current_config matches tagged Valid .cfg &&& invalidate == cfg) begin
            response_fifo.enq(response);
        end else begin
            `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Dropping response: ", fshow(response)));
        end
    endmethod

    interface RecvCommit rcv;
        method Action datain(Tuple2#(DataWithVTarget, Bool) data);
            input_wire <= tagged Valid data;
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface SendCommit snd_maybe;
        method Action ack();
            if (output_wire matches tagged Valid .data) begin
                // `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Acking output."));
                if (may_deq_from_response_fifo) begin
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("De-queuing from response FIFO."));
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: Configured -> Idle"));
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Current data on output wire: ", fshow(data)));
                    state[1] <= Idle;
                    deq_from_response_fifo.send();
                end else if (may_deq_from_reconfigure) begin
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Ack consumed by pending_reconfigure (accept_wire NOT propagated to OutputUnit)"));
                    pending_reconfigure[1] <= tagged Invalid;
                end else begin
                    accept_wire <= True;
                end
            end
        endmethod

        method Maybe#(DataWithPTarget) dataout();
            Maybe#(DataWithPTarget) result = tagged Invalid;
            if (output_wire matches tagged Valid .data) begin
                result = tagged Valid data;
            end
            return result;
        endmethod
    endinterface 

    interface SendCommit snd;
        method Action ack();
            if (output_wire matches tagged Valid .data) begin
                // `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Acking output."));
                if (may_deq_from_response_fifo) begin
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("De-queuing from response FIFO."));
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: Configured -> Idle"));
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Current data on output wire: ", fshow(data)));
                    state[1] <= Idle;
                    deq_from_response_fifo.send();
                end else if (may_deq_from_reconfigure) begin
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Ack consumed by pending_reconfigure (accept_wire NOT propagated to OutputUnit)"));
                    pending_reconfigure[1] <= tagged Invalid;
                end else begin
                    accept_wire <= True;
                end
            end
        endmethod

        method DataWithPTarget dataout() if (output_wire matches tagged Valid .data);
            return data;
        endmethod
    endinterface

    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
        request_to_scheduler.deq();
        return request_to_scheduler.first();
    endmethod

    method Bool has_next_request_to_scheduler();
        return request_to_scheduler.notEmpty();
    endmethod
endmodule


