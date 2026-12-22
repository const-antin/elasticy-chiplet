import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;

import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ConfigReg::*;

import HandshakeTypes::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_HANDSHAKEOUTPUT 0
`define DEBUG_HANDSHAKEOUTPUT_DISPLAY(args) (`DEBUG_HANDSHAKEOUTPUT != 0 ? $display args : noAction)

function ChannelMessage as_channel_message(DataWithVTarget data);
    return unpack(data);
endfunction

function Bool is_end_token_msg(ChannelMessageBits bits);
    ChannelMessage cm = unpack(bits);
    case (cm.body) matches
        tagged Tag_EndToken: return True;
        default: return False;
    endcase
endfunction

interface OutputHandshake_IFC;
    method Action set_location(Location new_location);
    method Action transport_idle(Bool idle);

    // Important: This one has to be called with the TARGET (gpid + location), not with the unit itself.
    method Action reconfigure(Maybe#(TargetLoc) new_target);
    method Action put_response(ResponseChannel response);

    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();

    interface SendCommit#(DataWithPTarget) snd;
    interface RecvCommit#(DataWithVTarget) rcv;
endinterface

typedef union tagged {
    void Idle;
    void WaitingForResponse;
    Location Configured;
} OutputUnitState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkOutputHandshake#(Location location) (OutputHandshake_IFC);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    PulseWire reconfigure_pulse <- mkPulseWire;
    // Local drain precedes remote close; legacy callers have no extra lifetime.
    Wire#(Bool) transport_idle_wire <- mkDWire(True);

    PulseWire deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_reconfigure <- mkPulseWireOR;

    FIFOF#(ResponseChannel) response_fifo <- mkBypassFIFOF;
    FIFOF#(RequestChannel) request_to_scheduler <- mkBypassFIFOF;

    Reg#(OutputUnitState) state[2] <- mkCReg(2, Idle);
    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);
    // Physical location of the target, supplied at compile time via the config target.
    Reg#(Location) target_loc <- mkReg(Location { x: 0, y: 0 });
    Reg#(Bool) target_route_yx <- mkReg(False);
    Reg#(UInt#(5)) target_context_id <- mkReg(0);
    Reg#(Bool) saw_end_token <- mkReg(False);
    Reg#(Bool) completed <- mkReg(False);

    Wire#(Maybe#(DataWithVTarget)) input_wire <- mkDWire(tagged Invalid);
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Maybe#(DataWithPTarget)) output_wire <- mkDWire(tagged Invalid);

    rule forward_output if (!reconfigure_pulse);
        case (state[0]) matches
            tagged Idle: begin
`ifdef HYBRID_VC
                // Start the known connection on allocation, overlapping setup
                // with upstream work. No payload is accepted before readiness.
                if (!completed &&& current_config matches tagged Valid .target) begin
                    state[0] <= tagged WaitingForResponse;
                    request_to_scheduler.enq(tagged Tag_Request RequestType {
                        request_id: target, location: active_location,
                        ctr: zeroExtend(target_context_id),
                        requester_port: 0, target_location: target_loc,
                        route_yx: target_route_yx });
                end
`else
                if (!completed &&& input_wire matches tagged Valid .in) begin
                    state[0] <= tagged WaitingForResponse;
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: Idle -> WaitingForResponse"));
                    current_config <= tagged Valid as_channel_message(in).id;
                    // requester_port is stamped by the group-level control injector (which knows this handshake's port index).
                    // target_location comes from the config target so the scheduler can route without a stored sid->location table.
                    request_to_scheduler.enq(tagged Tag_Request RequestType { request_id: as_channel_message(in).id, location: active_location, ctr: zeroExtend(target_context_id), requester_port: 0, target_location: target_loc, route_yx: target_route_yx });
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Enqueued request for target %d", as_channel_message(in).id));
                end
`endif
            end
            tagged WaitingForResponse: begin
                if (response_fifo.notEmpty &&&
                    response_fifo.first matches tagged Tag_Response .resp &&&
                    resp.request.request_id == current_config.Valid) begin
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Processing response (readiness ack) for request %d", resp.request.request_id));
                    // The response is now only a readiness ack; route to the config-provided target location.
                    state[0] <= tagged Configured target_loc;
                    `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: WaitingForResponse -> Configured"));
                    if (input_wire matches tagged Valid .in) begin
                        output_wire <= tagged Valid DataWithPTarget { data: pack(in), x: target_loc.x, y: target_loc.y, route_yx: target_route_yx };
                    end
                    response_fifo.deq();
                end
            end
            tagged Configured .location: begin
                if (input_wire matches tagged Valid .in) begin
                    output_wire <= tagged Valid DataWithPTarget { data: pack(in), x: location.x, y: location.y, route_yx: target_route_yx };
                end
            end
        endcase
    endrule

    rule detect_end_token if (accept_wire &&& input_wire matches tagged Valid .data);
        if (is_end_token_msg(pack(data))) begin
            saw_end_token <= True;
            `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("End token detected, will transition to Idle when output drains"));
        end
    endrule

    rule apply_idle_on_drain if (saw_end_token &&& !isValid(input_wire));
        state[1] <= tagged Idle;
        saw_end_token <= False;
        completed <= True;
        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Output State transition: Configured -> Idle (end token, output drained)"));
    endrule

    method Action set_location(Location new_location)
        if (!location_locked && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
    endmethod

    method Action transport_idle(Bool idle);
        transport_idle_wire <= idle;
    endmethod

    method Action reconfigure(Maybe#(TargetLoc) new_target) if (state[0] == Idle && transport_idle_wire);
`ifdef HYBRID_VC
        reconfigure_pulse.send;
`endif
        location_locked <= True;
        case (new_target) matches
            tagged Valid .t: begin
                current_config <= tagged Valid t.gpid;
                target_loc <= t.location;
                target_route_yx <= t.route_yx;
                target_context_id <= t.context_id;
            end
            tagged Invalid: begin
                current_config <= tagged Invalid;
                target_route_yx <= False;
                target_context_id <= 0;
            end
        endcase
        saw_end_token <= False;
        completed <= False;
        `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Reconfigured output handshake. New target: ", fshow(new_target)));
    endmethod

    method Action put_response(ResponseChannel response);
        if (state[0] matches tagged WaitingForResponse &&& response matches tagged Tag_Response .resp &&& current_config matches tagged Valid .cfg &&& resp.request.request_id == cfg) begin
            response_fifo.enq(response);
        end else begin
            `DEBUG_HANDSHAKEOUTPUT_DISPLAY(("Dropping response: ", fshow(response)));
        end
    endmethod

    interface RecvCommit rcv;
        method Action datain(DataWithVTarget data);
            input_wire <= tagged Valid data;
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface SendCommit snd;
        method Action ack();
            accept_wire <= True;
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
