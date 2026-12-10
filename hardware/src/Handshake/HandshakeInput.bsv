import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;

import Types::*;
import Parameters::*;
import ConfigReg::*;

import HandshakeTypes::*;


// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_HANDSHAKEINPUT 1
`define DEBUG_HANDSHAKEINPUT_DISPLAY(args) (`DEBUG_HANDSHAKEINPUT != 0 ? $display args : noAction)

interface InputHandshake_IFC;
    method Action set_location(Location new_location);
    method Action reconfigure(GlobalPortID global_port_id);
    method Bool can_reconfigure();

    method ActionValue#(ResponseChannel) get_response();
    method Bool has_response();

    method Bool ready_for_new_data();

    // Always-active mode: when set, this port accepts incoming data WITHOUT first
    // receiving a Tag_Request (no request/response round trip). Used by fixed border
    // "ingress" units that absorb credit-less cross-chip streams: the source-side
    // egress forwards data straight to the ingress's static location, so there is no
    // handshake response to wait on (which would otherwise be head-of-line blocked
    // behind the very data it is meant to unblock). Normal ports leave this False.
    method Action set_always_active(Bool b);
endinterface

typedef enum {
    Idle, Active
} InputState deriving (Bits, Eq, FShow);

module mkInputHandshake#(
    FIFOF#(ChannelMessageBits) input_data,
    FIFOF#(ChannelMessageBits) output_data,
    Location location
) (InputHandshake_IFC);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    PulseWire reconfigure_pulse <- mkPulseWire;

    Reg#(InputState) state <- mkReg(Idle);

    // When True, data is forwarded regardless of handshake state (no request needed).
    Reg#(Bool) always_active <- mkReg(False);

    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);

    FIFOF#(ResponseChannel) response_fifo <- mkPipelineFIFOF;

    Reg#(Maybe#(RequestType)) request_type <- mkReg(tagged Invalid);

    function Bool is_end_token_cm(ChannelMessage m);
        case (m.body) matches
            tagged Tag_EndToken: return True;
            default: return False;
        endcase
    endfunction

    rule handle_request (!reconfigure_pulse);
        if (isValid(request_type)) begin 
            if (current_config matches tagged Valid .cfg &&& cfg.sid == request_type.Valid.request_id.sid) begin 
                `DEBUG_HANDSHAKEINPUT_DISPLAY(("Replaying cached request, moving from Idle to Active. Request: ", fshow(request_type.Valid)));
                response_fifo.enq(tagged Tag_Response Response {
                    request: request_type.Valid,
                    location: active_location
                });
                state <= Active;
                request_type <= tagged Invalid;
            end
        end else if (input_data.notEmpty) begin 
            ChannelMessage data = unpack(input_data.first);
            case (data.body) matches
                tagged Tag_Request .rq: begin
                    if (state == Idle &&& isValid(current_config) &&& current_config.Valid.sid == data.id.sid) begin
                        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got request, moving from Idle to Active. Request details: ", fshow(rq)));
                        response_fifo.enq(tagged Tag_Response Response {
                            request: RequestType {request_id: data.id, location: rq.location, ctr: rq.ctr, requester_port: rq.requester_port, target_location: rq.target_location},
                            location: active_location
                        });
                        state <= Active;
                        input_data.deq();
                    end else if (state == Idle &&& (!isValid(current_config) || current_config.Valid.sid != data.id.sid)) begin 
                        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Caching this request", fshow(rq)));
                        input_data.deq();
                        request_type <= tagged Valid RequestType {request_id: data.id, location: rq.location, ctr: rq.ctr, requester_port: rq.requester_port, target_location: rq.target_location};
                    end
                end
                default: begin
                    if (state == Active || always_active) begin
                        if (output_data.notFull) begin
                            output_data.enq(pack(data));
                            input_data.deq();
                            // Retire ordinary handshakes even on passthrough ports.
                            // Otherwise a handshaked stream leaves state Active and
                            // permanently blocks the next configuration. Credit-less
                            // ingress still accepts data via always_active above.
                            if (is_end_token_cm(data)) begin
                                `DEBUG_HANDSHAKEINPUT_DISPLAY(("End token received, moving from Active to Idle"));
                                state <= Idle;
                            end
                        end
                    end
                end
            endcase 
        end 
    endrule

    method Bool has_response();
        return response_fifo.notEmpty();
    endmethod 

    method ActionValue#(ResponseChannel) get_response();
        response_fifo.deq();
        return response_fifo.first;
    endmethod

    method Action set_location(Location new_location)
        if (!location_locked && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
    endmethod

    method Action reconfigure(GlobalPortID incoming_global_port_id) if (state == Idle);
        location_locked <= True;
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Reconfiguring input handshake to ", fshow(incoming_global_port_id)));
        reconfigure_pulse.send();
        current_config <= tagged Valid incoming_global_port_id;
    endmethod

    method Bool ready_for_new_data();
        return state == Idle;
    endmethod

    method Action set_always_active(Bool b);
        always_active <= b;
    endmethod
endmodule
