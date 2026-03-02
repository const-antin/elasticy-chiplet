import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;

import Types::*;
import Parameters::*;

import HandshakeTypes::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_HANDSHAKEINPUT
    `define DEBUG_HANDSHAKEINPUT_DISPLAY(args) $display args
`else
    `define DEBUG_HANDSHAKEINPUT_DISPLAY(args) if (False) $display args
`endif

interface InputHandshake_IFC;
    method Action reconfigure(GlobalPortID global_port_id);
    method Bool can_reconfigure();

    method ActionValue#(ResponseChannel) get_response();
    method Bool has_response();

    interface FIFOF#(StreamID) unblock_token_out;

    method Bool ready_for_new_data(); // This is true when the state machine has moved from Resuming to Paused.
endinterface

typedef enum {
    Idle, Resuming, Active, Paused, Preempting
} InputState deriving (Bits, Eq, FShow);

module mkInputHandshake#(
    FIFOF#(ChannelMessageBits) input_data,
    FIFOF#(ChannelMessageBits) output_data,
    Location location
) (InputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;
    FIFOF#(GlobalPortID) reconfigure_queue <- mkBypassFIFOF;

    Reg#(InputState) state <- mkReg(Idle);

    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) next_config <- mkReg(tagged Invalid);

    FIFOF#(ResponseChannel) response_fifo <- mkPipelineFIFOF;
    FIFOF#(StreamID) unblock_token_queue <- mkPipelineFIFOF;

    Reg#(Maybe#(GlobalPortID)) pause_requested <- mkReg(tagged Invalid);

    // Buffered request: holds a Tag_Request that arrived before the Divider
    Reg#(Maybe#(ChannelMessageBits)) buffered_request <- mkReg(tagged Invalid);
    Reg#(Bool) buffered_request_killed <- mkReg(False);

    rule handle_pause if (pause_requested matches tagged Valid .cfg);
        if (output_data.notFull) begin
            // $display("Handling pause: Enqueuing divider");
            // $display("Current config: ", fshow(current_config));
            // $display("State: ", fshow(state));
            // $display("Pause requested: ", fshow(pause_requested));
            // $display("Incoming global port id: ", fshow(cfg));
            state <= Resuming;
            pause_requested <= tagged Invalid;
            output_data.enq(pack(ChannelMessage { body: tagged Tag_Divider, id: cfg, ctr: 0 }));
        end else begin
            `DEBUG_HANDSHAKEINPUT_DISPLAY(("Cannot handle pause, output data is full right now."));
        end
    endrule

    // rule display_output_data if (output_data.notEmpty);
    //     $display("Output data is filled with: ", fshow(output_data.first));
    // endrule

    function Bool is_tag_inner(ChannelMessageBits data);
        ChannelMessage cm = unpack(data);
        Bool result = False;
        if (cm.body matches tagged Tag_Inner ._) begin
            result = True;
        end
        return result;
    endfunction

    function get_id(ChannelMessageBits data);
        ChannelMessage cm = unpack(data);
        return cm.id;
    endfunction

    // Process a buffered request once we reach Paused state
    rule process_buffered_request if (state == Paused &&& buffered_request matches tagged Valid .data
                                     &&& !buffered_request_killed
                                     &&& current_config matches tagged Valid .cfg
                                     &&& get_id(data) == cfg
                                     &&& pause_requested matches tagged Invalid
                                     &&& !reconfigure_pulse);
        ChannelMessage cm = unpack(data);
        let rq_body = cm.body;
        case (rq_body) matches
            tagged Tag_Request .rq: begin
                `DEBUG_HANDSHAKEINPUT_DISPLAY(("Processing buffered request, moving from Paused to Active. Request details: %s", fshow(rq)));
                response_fifo.enq(tagged Tag_Response Response {request: RequestType {request_id: cm.id, location: rq.location, ctr: rq.ctr}, location: location});
                state <= Active;
                buffered_request <= tagged Invalid;
            end
            default: begin
                buffered_request <= tagged Invalid;
            end
        endcase
    endrule

    // Clear killed buffered requests
    rule clear_killed_request if (buffered_request_killed);
        buffered_request <= tagged Invalid;
        buffered_request_killed <= False;
    endrule

    (* descending_urgency = "process_buffered_request, handle_request" *)
    rule handle_request if (input_data.notEmpty &&& !reconfigure_pulse &&& pause_requested matches tagged Invalid);
        ChannelMessage data = unpack(input_data.first);
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Handling data: ", fshow(data)));
        case (data.body) matches
            tagged Tag_Request .rq: begin
                if (state == Paused) begin
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got request, moving from Paused to Active. Request details: %s", fshow(rq)));
                    response_fifo.enq(tagged Tag_Response Response {request: RequestType {request_id: data.id, location: rq.location, ctr: rq.ctr}, location: location});
                    state <= Active;
                    input_data.deq();
                end else if (state == Resuming) begin
                    // Request arrived before Divider; buffer it for processing after Divider
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got request before divider, buffering. Request details: %s", fshow(rq)));
                    buffered_request <= tagged Valid pack(data);
                    buffered_request_killed <= False;
                    input_data.deq();
                end else begin
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got request for %s but state is %s, dropping as stale", fshow(rq), fshow(state)));
                    input_data.deq();
                end
            end
            tagged Tag_Divider: begin
                if (state == Resuming) begin
                    state <= Paused;
                    input_data.deq();
                end else begin
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got divider for %d but state is not resuming", fshow(state)));
                    $fatal(-1);
                end
            end
            tagged Tag_Unblock .unb: begin
                input_data.deq();
                unblock_token_queue.enq(unb);
            end
            tagged Tag_Terminate .canc: begin
                if (state == Active) begin
                    state <= Paused;
                    input_data.deq();
                end else if (state == Preempting) begin
                    if (output_data.notFull) begin 
                        input_data.deq();
                        state <= Resuming;
                        output_data.enq(pack(ChannelMessage { body: tagged Tag_Divider, id: data.id, ctr: 0 }));
                        current_config <= next_config;
                        next_config <= tagged Invalid;
                    end else begin 
                        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Cannot move from preempting to resuming, output data is full right now."));
                    end 
                end else if (buffered_request matches tagged Valid .brq &&& get_id(brq) == data.id) begin
                    // Kill the buffered request that matches this Terminate
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got terminate for buffered request, killing it"));
                    buffered_request_killed <= True;
                    input_data.deq();
                end else begin
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got cancel for %s but state is %s, dropping as stale", fshow(data.id), fshow(state)));
                    input_data.deq();
                end 
            end 
            default: begin
                if (state == Active || state == Preempting || state == Resuming) begin
                    if (output_data.notFull) begin
                        output_data.enq(pack(data));
                        input_data.deq();
                    end else begin 
                        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Cannot pass data, output data is full right now."));
                    end 
                end else begin
                    `DEBUG_HANDSHAKEINPUT_DISPLAY(("Got data but state is ", fshow(state)));
                    $fatal(-1);
                end
            end
        endcase
    endrule

    function Bool can_reconfigure_inner = (state == Idle || state == Paused || state == Active);

    // rule display_current_config;
    //     $display("Current config: ", fshow(current_config));
    //     $display("State: ", fshow(state));
    //     $display("Pause requested: ", fshow(pause_requested), " (isValid: %d)", isValid(pause_requested));
    //     $display("Next config: ", fshow(next_config));
    //     $display("Response FIFO: ", fshow(response_fifo.notEmpty));
    //     $display("Unblock token queue: ", fshow(unblock_token_queue.notEmpty));
    //     $display("Input data: ", fshow(input_data.notEmpty));
    //     $display("Output data: ", fshow(output_data.notEmpty));
    //     $display("can_reconfigure = (state == Idle || state == Paused || state == Active): %d", 
    //              (state == Idle || state == Paused || state == Active) ? 1 : 0);
    // endrule

    rule apply_reconfigure if (can_reconfigure_inner() &&& pause_requested matches tagged Invalid);
        let incoming_global_port_id = reconfigure_queue.first;
        reconfigure_queue.deq();
        
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Reconfiguring input handshake"));
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Current config: ", fshow(current_config)));
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("State: ", fshow(state)));
        `DEBUG_HANDSHAKEINPUT_DISPLAY(("Incoming global port id: ", fshow(incoming_global_port_id)));
        reconfigure_pulse.send();

        case (state) matches
            Idle: begin
                current_config <= tagged Valid incoming_global_port_id;
                state <= Resuming;
            end
            Paused: begin
                current_config <= tagged Valid incoming_global_port_id;
                pause_requested <= current_config;
            end
            Active: begin
                next_config <= tagged Valid incoming_global_port_id;
                state <= Preempting;
            end
            default: begin
                `DEBUG_HANDSHAKEINPUT_DISPLAY(("Cannot reconfigure in state: ", fshow(state), " because it is not idle, paused, or active"));
                $fatal(-1);
            end
        endcase
    endrule

    method Bool has_response();
        return response_fifo.notEmpty();
    endmethod 

    method ActionValue#(ResponseChannel) get_response();
        response_fifo.deq();
        return response_fifo.first;
    endmethod

    method Bool can_reconfigure();
        return can_reconfigure_inner();
    endmethod

    method Action reconfigure(GlobalPortID incoming_global_port_id);
        reconfigure_queue.enq(incoming_global_port_id);
    endmethod

    method Bool ready_for_new_data();
        return state == Paused &&& !isValid(pause_requested) &&& !reconfigure_queue.notEmpty;
    endmethod

    interface FIFOF unblock_token_out = unblock_token_queue;

endmodule


