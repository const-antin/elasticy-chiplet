import FIFOF::*;
import FShow::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;

import Types::*;
import InterconnectTypes::*;
import Parameters::*;

import HandshakeTypes::*;

interface OutputHandshake_IFC;

    // Important: This one has to be called with the ID of the TARGET, not with the ID of the unit itself.
    method Action reconfigure(Maybe#(GlobalPortID) new_id);
    method Action put_response(ResponseChannel response);

    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();

    interface SendCommit#(DataWithPTarget) snd;
    interface RecvCommit#(Tuple2#(DataWithVTarget, Bool)) rcv;
endinterface

typedef union tagged {
    void Idle;
    void WaitingForResponse;
    Location Configured;
} OutputUnitState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkOutputHandshake#(Location location) (OutputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;

    PulseWire deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_response_fifo <- mkPulseWireOR;
    PulseWire may_deq_from_reconfigure <- mkPulseWireOR;

    FIFOF#(ResponseChannel) response_fifo <- mkBypassFIFOF;
    FIFOF#(RequestChannel) request_to_scheduler <- mkBypassFIFOF;

    Reg#(OutputUnitState) state[2] <- mkCReg(2, Idle);
    Reg#(Maybe#(GlobalPortID)) current_config <- mkReg(tagged Invalid);

    Reg#(Maybe#(Tuple2#(GlobalPortID, Location))) pending_reconfigure[2] <- mkCReg(2, tagged Invalid);

    Wire#(Maybe#(Tuple2#(DataWithVTarget, Bool))) input_wire <- mkDWire(tagged Invalid);
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Maybe#(DataWithPTarget)) output_wire <- mkDWire(tagged Invalid);

    rule forward_output if (!reconfigure_pulse);
        if (pending_reconfigure[0] matches tagged Valid {.cfg, .target}) begin
            may_deq_from_reconfigure.send();
            let new_output_wire = tagged Valid DataWithPTarget { data: ChannelMessage { body: tagged Tag_Divider, id: cfg, ctr: 0 }, x: target.x, y: target.y };
            output_wire <= new_output_wire;
            $display("Attached from pending reconfigure: ", fshow(new_output_wire));
        end else if (input_wire matches tagged Valid .in &&& tpl_2(in)) begin
            let new_output_wire = tagged Valid DataWithPTarget { data: tpl_1(in), x: 0, y: 0 };
            output_wire <= new_output_wire;
            $display("Attached from input wire: ", fshow(new_output_wire));
        end else begin
            case (state[0]) matches
                tagged Idle: begin
                    if (input_wire matches tagged Valid .in) begin
                        state[0] <= WaitingForResponse;
                        $display("Output State transition: Idle -> WaitingForResponse");
                        current_config <= tagged Valid tpl_1(in).id;
                        request_to_scheduler.enq(tagged Tag_Request tpl_1(in).id);
                        $display("Enqueued request for target %d", tpl_1(in).id);
                        $display("New state is WaitingForResponse");
                    end
                end
                tagged WaitingForResponse: begin
                    if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Response .resp &&&
                        resp.request_id == current_config.Valid) begin
                        $display("Processing response for request %d to location %d", resp.request_id, resp.location);
                        state[0] <= tagged Configured resp.location;
                        $display("Output State transition: WaitingForResponse -> Configured");
                        if (input_wire matches tagged Valid .in) begin
                            output_wire <= tagged Valid DataWithPTarget { data: tpl_1(in), x: resp.location.x, y: resp.location.y };
                        end
                        deq_from_response_fifo.send();
                        $display("New state is Configured");
                    end else if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Invalidate .invalidate &&&
                        invalidate == current_config.Valid) begin
                        state[0] <= Idle;
                        deq_from_response_fifo.send();
                        $display("Output State transition: WaitingForResponse -> Idle");
                    end
                end
                tagged Configured .location: begin
                    if (response_fifo.notEmpty &&&
                        response_fifo.first matches tagged Tag_Invalidate .invalidate &&&
                        current_config matches tagged Valid .cfg &&&
                        invalidate == cfg) begin
                        output_wire <= tagged Valid DataWithPTarget { data: ChannelMessage { body: tagged Tag_Divider, id: current_config.Valid, ctr: 0 }, x: location.x, y: location.y };
                        $display("Setting output wire to divider for target %d", current_config.Valid);
                        // TODO: If the output is blocked here, we cannot enqueue the Divider. This might be a problem!
                        may_deq_from_response_fifo.send();

                    end else if (input_wire matches tagged Valid .in &&& !tpl_2(in)) begin
                        output_wire <= tagged Valid DataWithPTarget { data: tpl_1(in), x: location.x, y: location.y };
                        $display("Enqueued data for target %d", tpl_1(in).id);
                    end
                end
            endcase
            if (response_fifo.notEmpty) begin
                if (response_fifo.first matches tagged Tag_Response .resp &&& resp.request_id == current_config.Valid) begin
                    end else if (response_fifo.first matches tagged Tag_Invalidate .invalidate &&& current_config matches tagged Valid .cfg &&& invalidate == cfg) begin end else
                    begin
                        $display("Element in response FIFO that is not for this unit. This should not happen. The element is: ", fshow(response_fifo.first));
                        $fatal(-1);
                end
            end
        end
    endrule

    (* fire_when_enabled *)
    rule apply_response_fifo_decision if (deq_from_response_fifo);
        response_fifo.deq();
    endrule

    method Action reconfigure(Maybe#(GlobalPortID) new_id);
        // Send a request to close the output connection if it had been
        // requested to be opened before.
        current_config <= new_id;
        $display("State transition: ", fshow(state[0]), " -> Idle");
        state[0] <= Idle;
        case (state[0]) matches
            tagged WaitingForResponse: begin
                request_to_scheduler.enq(tagged Tag_Divider current_config.Valid);
            end
            tagged Configured .location: begin
                pending_reconfigure[0] <= tagged Valid tuple2(current_config.Valid, location);
            end
        endcase
    endmethod

    method Action put_response(ResponseChannel response);
        if (response matches tagged Tag_Response .resp &&& current_config matches tagged Valid .cfg &&& resp.request_id == cfg) begin
            response_fifo.enq(response);
        end else if (response matches tagged Tag_Invalidate .invalidate &&& current_config matches tagged Valid .cfg &&& invalidate == cfg) begin
            response_fifo.enq(response);
        end else begin
            $display("Dropping response: ", fshow(response));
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

    interface SendCommit snd;
        method Action ack();

            if (output_wire matches tagged Valid .data) begin
                $display("Acking output.");
                if (may_deq_from_response_fifo) begin
                    $display("De-queuing from response FIFO.");
                    $display("Output State transition: Configured -> Idle");
                    $display("Current data on output wire: ", fshow(data));
                    state[1] <= Idle;
                    deq_from_response_fifo.send();
                end else if (may_deq_from_reconfigure) begin
                    pending_reconfigure[1] <= tagged Invalid; // TODO: I recently changed this one, hoping that it's correct.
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


