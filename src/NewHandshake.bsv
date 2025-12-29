import FIFOF::*;
import StmtFSM::*;
import FShow::*;
import SpecialFIFOs::*;

// Types for the Address Request Channel
typedef UInt#(8) StreamID;
typedef StreamID RequestID;

// Types for the Address Response Channel
typedef UInt#(8) Location;

typedef struct {
    RequestID request_id;      // ID of the request that is being responded to.
    Location location;         // Physcial location of the data that is being responded to.
} Response deriving (Bits, Eq, FShow);

typedef union tagged {
    Response Tag_Response;     // Response for a request. This comes from the target node.
    RequestID Tag_Invalidate;  // Invalidates an open channel. This comes from the scheduler.
} ResponseChannel deriving (Bits, Eq, FShow);

// Types for the Data Channel
typedef union tagged {
    RequestID Tag_Request;      // Request the location of the target.
    RequestID Tag_Divider;
    UInt#(32) Tag_Data;
} Data deriving (Bits, Eq, FShow);

typedef struct {
    Data data;
    StreamID v_target;
} DataWithVTarget deriving (Bits, Eq, FShow);

typedef struct {
    DataWithVTarget data;
    Location location;
} DataWithPTarget deriving (Bits, Eq, FShow);

// State of Output Unit
typedef union tagged {
    void Tag_Idle;
    UInt#(32) Tag_Requested;
    UInt#(32) Tag_Configured;
} OutputState deriving (Bits, Eq, FShow);

interface OutputHandshake_IFC;
    method Action reconfigure(StreamID new_id);
    method Action put_response(ResponseChannel response);
endinterface

typedef union tagged {
    void Idle;
    void WaitingForResponse;
    Location Configured;
} OutputUnitState deriving (Bits, Eq, FShow);

module mkOutputHandshake#(
    FIFOF#(DataWithVTarget) input_data,
    FIFOF#(DataWithPTarget) output_data, 
    FIFOF#(Data) request_to_scheduler
) (OutputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;

    Wire#(Maybe#(ResponseChannel)) response_wire <- mkDWire(tagged Invalid);    

    Reg#(OutputUnitState) state <- mkReg(Idle);
    Reg#(Maybe#(StreamID)) current_config <- mkReg(tagged Invalid);

    rule forward_output if (!reconfigure_pulse);
        let input_ = tagged Invalid;
        if (input_data.notEmpty &&& output_data.notFull) begin
            input_ = tagged Valid input_data.first;
        end

        case (state) matches 
            tagged Idle: begin 
                if (input_ matches tagged Valid .in) begin 
                    state <= WaitingForResponse;
                    current_config <= tagged Valid in.v_target;
                    request_to_scheduler.enq(tagged Tag_Request in.v_target);
                    $display("Enqueued request for target %d", in.v_target);
                    $display("New state is WaitingForResponse");
                end
            end 
            tagged WaitingForResponse: begin 
                if (response_wire matches tagged Valid .response &&& 
                    response matches tagged Tag_Response .resp &&& 
                    resp.request_id == current_config.Valid) begin 
                    $display("Processing response for request %d to location %d", resp.request_id, resp.location);
                    state <= tagged Configured resp.location;
                    if (input_data.notEmpty &&& output_data.notFull) begin 
                        output_data.enq(DataWithPTarget { data: input_data.first, location: resp.location });
                        input_data.deq();
                    end
                    $display("New state is Configured");
                end else if (response_wire matches tagged Valid .response &&&
                    response matches tagged Tag_Invalidate .invalidate &&&
                    invalidate == current_config.Valid) begin 
                    state <= Idle;
                    $display("New state is Idle");
                end 
            end 
            tagged Configured .location: begin 
                 if (response_wire matches tagged Valid .response &&&
                    response matches tagged Tag_Invalidate .invalidate &&&
                    invalidate == current_config.Valid) begin 
                    state <= Idle;
                    output_data.enq(DataWithPTarget { data: DataWithVTarget { data: tagged Tag_Divider current_config.Valid, v_target: current_config.Valid }, location: location });
                    $display("New state is Idle");
                end else if (input_data.notEmpty &&& output_data.notFull) begin 
                    output_data.enq(DataWithPTarget { data: input_data.first, location: location });
                    input_data.deq();
                    $display("Enqueued data for target %d", input_.Valid.v_target);
                end 
            end 
        endcase 
    endrule 
    
    method Action reconfigure(StreamID new_id);
        // Send a request to close the output connection if it had been
        // requested to be opened before.

        current_config <= tagged Valid new_id;
        state <= Idle;
        case (state) matches 
            tagged WaitingForResponse: begin 
                request_to_scheduler.enq(tagged Tag_Divider current_config.Valid);
            end 
            tagged Configured .location: begin 
                output_data.enq(DataWithPTarget { data: DataWithVTarget { data: tagged Tag_Divider current_config.Valid, v_target: current_config.Valid }, location: location });
            end 
        endcase 
    endmethod

    method Action put_response(ResponseChannel response);
        $display("Putting response: ", fshow(response));
        response_wire <= tagged Valid response;
    endmethod 
endmodule 

module mkOutputHandshakeTest (Empty);
    FIFOF#(DataWithVTarget) input_data <- mkFIFOF;
    FIFOF#(DataWithPTarget) output_data <- mkFIFOF;
    FIFOF#(Data) request_to_scheduler <- mkFIFOF;
    OutputHandshake_IFC output_handshake <- mkOutputHandshake(input_data, output_data, request_to_scheduler);

    Stmt test_stmt = par 
        seq
            $display("Starting simulation");
            output_handshake.reconfigure(0);
            $display("Reconfigured to 0");
            input_data.enq(DataWithVTarget { data: tagged Tag_Data 0, v_target: 0 });
            $display("Data enqueued");

            while (input_data.notEmpty) noAction();
            $display("All data enqueued and used");

            output_handshake.reconfigure(1);
            $display("Reconfigured to 1");
            input_data.enq(DataWithVTarget { data: tagged Tag_Data 1, v_target: 1 });
            $display("Data enqueued");

            while (input_data.notEmpty) noAction();
            $display("All data enqueued and used");
        endseq
        seq
            action 
                Data r = request_to_scheduler.first();
                request_to_scheduler.deq();
                let request_id = r.Tag_Request;
                output_handshake.put_response(tagged Tag_Response Response {request_id: request_id, location: 1});
                $display("Put response for request %d to location 1", request_id);
            endaction 
            action
                Data r = request_to_scheduler.first();
                request_to_scheduler.deq();
                let request_id = r.Tag_Request;
                output_handshake.put_response(tagged Tag_Response Response {request_id: request_id, location: 2});
                $display("Put response for request %d to location 2", request_id);
            endaction 
            while (input_data.notEmpty) noAction();
            output_handshake.put_response(tagged Tag_Invalidate 1);
            $display("Put invalidate for target 1");
        endseq 
        seq 
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
        endseq 
    endpar ;

    mkAutoFSM(test_stmt);
endmodule 

interface InputHandshake_IFC;
    method Action reconfigure(StreamID stream_id);
    method Bool can_reconfigure();
    method ActionValue#(ResponseChannel) get_response();
endinterface

typedef enum {
    Idle, Resuming, Active, Paused, Preempting
} InputState deriving (Bits, Eq, FShow);

module mkInputHandshake#(
    FIFOF#(Data) input_data,
    FIFOF#(Data) output_data,
    Location location
) (InputHandshake_IFC);

    PulseWire reconfigure_pulse <- mkPulseWire;
    
    Reg#(InputState) state <- mkReg(Idle);

    Reg#(Maybe#(StreamID)) current_config <- mkReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) next_config <- mkReg(tagged Invalid);

    FIFOF#(ResponseChannel) response_fifo <- mkPipelineFIFOF;

    rule handle_request if (input_data.notEmpty &&& !reconfigure_pulse &&& output_data.notFull);
        let data = input_data.first;
        $display("Handling data: ", fshow(data));
        case (data) matches
            tagged Tag_Request .req: begin
                if (state == Paused) begin
                    response_fifo.enq(tagged Tag_Response Response {request_id: req, location: location});
                    state <= Active;
                    input_data.deq();
                end else begin 
                    $display("Got request for %d but state is ", req, fshow(state));
                    $display("This might be because this group was reconfigured very quickly and might not be a problem");
                    $display("But for now, we'll terminate the program");
                    $fatal(-1);
                end
            end
            tagged Tag_Divider .divider: begin
                if (state == Active) begin
                    state <= Paused;
                    input_data.deq();
                end else if (state == Resuming) begin 
                    state <= Paused;
                    input_data.deq();
                end else if (state == Preempting) begin
                    input_data.deq();
                    state <= Resuming;
                    output_data.enq(tagged Tag_Divider current_config.Valid);
                    current_config <= next_config;
                    next_config <= tagged Invalid;
                end else begin 
                    $display("Got divider for %d but state is not active, loading, or storing", divider);
                    $display("This might be because this group was reconfigured very quickly and might not be a problem");
                    $display("But for now, we'll terminate the program");
                    $fatal(-1);
                end
            end
            default: begin
                if (state == Active || state == Preempting) begin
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

    method ActionValue#(ResponseChannel) get_response();
        response_fifo.deq();
        return response_fifo.first;
    endmethod

    method Bool can_reconfigure();
        return can_reconfigure_inner();
    endmethod

    method Action reconfigure(StreamID incoming_stream_id) if (can_reconfigure_inner());
        reconfigure_pulse.send();
    
        case (state) matches
            Idle: begin
                current_config <= tagged Valid incoming_stream_id;
                state <= Resuming;
            end
            Paused: begin
                current_config <= tagged Valid incoming_stream_id;
                state <= Resuming;
                output_data.enq(tagged Tag_Divider current_config.Valid);
            end
            Active: begin
                next_config <= tagged Valid incoming_stream_id;
                state <= Preempting;
            end
            default: begin
                $display("Cannot reconfigure in state: ", fshow(state), " because it is not idle, paused, or active");
                $fatal(-1);
            end
        endcase
    endmethod 
    
endmodule 

module mkInputHandshakeTest (Empty);
    FIFOF#(Data) input_data <- mkFIFOF;
    FIFOF#(Data) output_data <- mkFIFOF;
    Location location = 0;
    InputHandshake_IFC input_handshake <- mkInputHandshake(input_data, output_data, location);

    Stmt test_stmt = par 
        seq
            input_handshake.reconfigure(1);

            // This here would be data from the preemption table
            input_data.enq(tagged Tag_Divider 1);
            input_data.enq(tagged Tag_Request 1);

            // This here is data from the compute unit
            input_data.enq(tagged Tag_Data 1);

            // This here should pause and resume it
            input_data.enq(tagged Tag_Divider 1);
            input_data.enq(tagged Tag_Request 1);
            noAction();

            // Reconfiguration but data is still being sent
            input_handshake.reconfigure(2);
            noAction();

            input_data.enq(tagged Tag_Data 2);
            // This here is the end of data transmission. Now the unit may get new data from the preemption table.
            // It is important to note that this messages from the preemption table may not give head-of-line blocking
            // to the compute units, otherwise this scheme does not work.
            input_data.enq(tagged Tag_Divider 1);

            // This here is data from the preemption table
            input_data.enq(tagged Tag_Divider 2);
            input_data.enq(tagged Tag_Request 2);
            
            input_data.enq(tagged Tag_Data 3);

            // Pause the data transmission
            input_data.enq(tagged Tag_Divider 2);

            input_handshake.reconfigure(3);
        endseq
        seq 
            action 
                let response <- input_handshake.get_response();
                $display("Response: ", fshow(response));
            endaction 
            action 
                let response <- input_handshake.get_response();
                $display("Response: ", fshow(response));
            endaction 
        endseq 
        seq 
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
            $display("Output: ", fshow(output_data.first));
            output_data.deq();
        endseq
    endpar ;

    mkAutoFSM(test_stmt);

endmodule 

// This test configures source and drain, then 
// 1. Sends data from source to drain
// 2. Pauses the data transmission by reconfiguring the source
// 3. Reconfigures the source back to resume transmission
// 4. Sends data from source to drain
// 5. Pauses the data transmission by reconfiguring the drain

module mkPairCheck (Empty);
    FIFOF#(DataWithVTarget) input_data <- mkFIFOF;
    FIFOF#(DataWithPTarget) data_out_first <- mkFIFOF;
    FIFOF#(Data) request_to_scheduler <- mkFIFOF;
    FIFOF#(Data) data_in_second <- mkFIFOF;
    FIFOF#(Data) data_out_second <- mkFIFOF;

    OutputHandshake_IFC source <- mkOutputHandshake(input_data, data_out_first, request_to_scheduler);
    InputHandshake_IFC drain <- mkInputHandshake(data_in_second, data_out_second, 0);
    
    rule put_data;
        $display("Forwarding data from first to second: ", fshow(data_out_first.first));
        data_in_second.enq(data_out_first.first.data.data);
        data_out_first.deq();
    endrule 

    Stmt test_stmt = par
        seq
            drain.reconfigure(2);
            source.reconfigure(1);
            
            input_data.enq(DataWithVTarget {data: tagged Tag_Data 1, v_target: 2});

            data_in_second.enq(tagged Tag_Divider 1);
            data_in_second.enq(request_to_scheduler.first);
            request_to_scheduler.deq();

            action 
                let r <- drain.get_response();
                $display("Response: ", fshow(r));
                source.put_response(r);
            endaction

            repeat(10) noAction();
            $display("Input data should be empty, which is %b", !input_data.notEmpty);

            action 
                source.reconfigure(4);
            endaction 

            action 
                source.reconfigure(1);
            endaction 

            input_data.enq(DataWithVTarget {data: tagged Tag_Data 2, v_target: 2});

            action 
                data_in_second.enq(request_to_scheduler.first);
                request_to_scheduler.deq();
            endaction 

            action 
                let r <- drain.get_response();
                source.put_response(r);
                $display("Put second response");
            endaction 

            action 
                drain.reconfigure(3);
                source.reconfigure(5);
            endaction 

        endseq 
        seq 
            action 
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                let expected = tagged Tag_Data 1;
                if (data_out_second.first != expected) begin 
                    $display("ERROR: Data out second: ", fshow(data_out_second.first), " does not match expected: ", fshow(expected));
                    $finish(-1);
                end
            endaction 
            action 
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                let expected = tagged Tag_Data 2;
                if (data_out_second.first != expected) begin 
                    $display("ERROR: Data out second: ", fshow(data_out_second.first), " does not match expected: ", fshow(expected));
                    $finish(-1);
                end
            endaction 
            action 
                data_out_second.deq();
                $display("Data out second: ", fshow(data_out_second.first));
                let expected = tagged Tag_Divider 2;
                if (data_out_second.first != expected) begin 
                    $display("ERROR: Data out second: ", fshow(data_out_second.first), " does not match expected: ", fshow(expected));
                    $finish(-1);
                end
            endaction 
            $display("SUCCESS: Pair check passed");
        endseq 
    endpar;
    

    mkAutoFSM(test_stmt);
endmodule 