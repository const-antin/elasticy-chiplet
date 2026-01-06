import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;

import Types::*;
import Parameters::*;

import HandshakeTypes::*;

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
    FIFOF#(ChannelMessage) input_data,
    FIFOF#(ChannelMessage) output_data,
    Location location
) (InputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;

    Reg#(InputState) state <- mkReg(Idle);

    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) next_config <- mkReg(tagged Invalid);

    FIFOF#(ResponseChannel) response_fifo <- mkPipelineFIFOF;
    FIFOF#(StreamID) unblock_token_queue <- mkPipelineFIFOF;

    Reg#(Maybe#(GlobalPortID)) pause_requested <- mkReg(tagged Invalid);

    rule handle_pause if (pause_requested matches tagged Valid .cfg);
        state <= Resuming;
        pause_requested <= tagged Invalid;
        output_data.enq(ChannelMessage { body: tagged Tag_Divider, id: cfg, ctr: 0 });
    endrule

    function Bool is_tag_inner(ChannelMessage data);
        Bool result = False;
        if (data.body matches tagged Tag_Inner ._) begin
            result = True;
        end
        return result;
    endfunction

    rule handle_request if (input_data.notEmpty &&& !reconfigure_pulse &&& output_data.notFull &&& pause_requested matches tagged Invalid);
        let data = input_data.first;
        $display("Handling data: ", fshow(data));
        case (data.body) matches
            tagged Tag_Request: begin
                if (state == Paused) begin
                    $display("Got request for %d, moving from Paused to Active", data.id);
                    response_fifo.enq(tagged Tag_Response Response {request_id: data.id, location: location});
                    state <= Active;
                    input_data.deq();
                end else begin
                    $display("Got request for %d but state is ", data.id, fshow(state));
                    $display("This might be because this group was reconfigured very quickly and might not be a problem");
                    $display("But for now, we'll terminate the program");
                    $fatal(-1);
                end
            end
            tagged Tag_Divider: begin
                if (state == Resuming) begin
                    state <= Paused;
                    input_data.deq();
                end else begin
                    $display("Got divider for %d but state is not resuming", fshow(state));
                    $display("This might be because this group was reconfigured very quickly and might not be a problem");
                    $display("But for now, we'll terminate the program");
                    $fatal(-1);
                end
            end
            tagged Tag_Unblock .unb: begin
                input_data.deq();
                unblock_token_queue.enq(unb);
            end
            tagged Tag_Cancel: begin
                if (state == Active) begin
                    state <= Paused;
                    input_data.deq();
                end else if (state == Preempting) begin
                    input_data.deq();
                    state <= Resuming;
                    output_data.enq(ChannelMessage { body: tagged Tag_Divider, id: data.id, ctr: 0 });
                    current_config <= next_config;
                    next_config <= tagged Invalid;
                end else begin 
                    $display("Got cancel for %d but state is not active or preempting", fshow(state));
                    $fatal(-1);
                end 
            end 
            default: begin
                if (state == Active || state == Preempting || state == Resuming) begin // TODO: I think we can even allow tag_data during resuming, but it should not be a problem.
                    output_data.enq(data);
                    input_data.deq();
                end else begin
                    $display("Got data but state is ", fshow(state));
                    $fatal(-1);
                end
            end
        endcase
    endrule

    function Bool can_reconfigure_inner = (state == Idle || state == Paused || state == Active);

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

    method Action reconfigure(GlobalPortID incoming_global_port_id) if (can_reconfigure_inner() &&& pause_requested matches tagged Invalid);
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
                $display("Cannot reconfigure in state: ", fshow(state), " because it is not idle, paused, or active");
                $fatal(-1);
            end
        endcase
    endmethod

    method Bool ready_for_new_data();
        return state == Paused &&& !isValid(pause_requested);
    endmethod

    interface FIFOF unblock_token_out = unblock_token_queue;

endmodule


