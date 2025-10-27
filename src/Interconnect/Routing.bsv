package Routing;

import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import Types::*;
import InterconnectTypes::*;
import Connectable::*;
import Interconnect::*;
import StmtFSM::*;

typedef 4 NUM_COMPUTE_TYPES;
typedef 4 MAX_NUM_PORTS;
typedef UInt#(TLog#(MAX_NUM_PORTS)) Port_T;

typedef struct {
    StreamID sid;
    XLoc x;
    YLoc y;
} Entry deriving (Bits, Eq, FShow);

typedef union tagged {
    Entry Tag_Entry;
    StreamID Tag_Requested;
    void Tag_Invalid;
} InternalTableState deriving (Bits, Eq, FShow);

interface RoutingTranslator;
    interface Get#(DataWithTarget) get;
    interface FIFOF#(ChannelMessage) put;
endinterface 

module mkRoutingTranslator#(
    FIFOF#(StreamID) lookup_request,
    RWire#(Entry) lookup_response,
    RWire#(StreamID) invalidate_target) (RoutingTranslator);

    FIFOF#(ChannelMessage) in <- mkPipelineFIFOF;

    Reg#(InternalTableState) store_target <- mkReg(tagged Tag_Invalid); // previous from each direction, PMU, PCU0, PCU1, PCU2

    (* preempts = "run, err" *)
    rule run;
        InternalTableState new_target = store_target;
        
        if (in.notEmpty &&& lookup_request.notFull()) begin 
            // Entry old / outdated? Enqueue request 
            let r_sid = in.first.id.sid;
            if (new_target matches tagged Tag_Entry .e &&& e.sid != r_sid) begin 
                new_target = tagged Tag_Requested r_sid;
                lookup_request.enq(r_sid);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Requested .r &&& r != r_sid) begin 
                new_target = tagged Tag_Requested r_sid;
                lookup_request.enq(r_sid);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Invalid) begin 
                new_target = tagged Tag_Requested r_sid;
                lookup_request.enq(r_sid);
                $display("Requested. New target: ", fshow(new_target));
            end 
        end 

        // Got new response? Take it 
        if (lookup_response.wget() matches tagged Valid .resp ) begin 
            $display("Seeing the response");
        end 
        if (new_target matches tagged Tag_Requested .req &&& lookup_response.wget() matches tagged Valid .resp &&& resp.sid == req) begin 
            $display("Processed response");
            new_target = tagged Tag_Entry resp;
        end 

        // Invalidate entries if necessary
        if (invalidate_target.wget() matches tagged Valid .inv) begin 
            if (new_target matches tagged Tag_Entry .e &&& inv == e.sid) begin 
                new_target = tagged Tag_Invalid;
            end 
        end

        // $display("Setting store_target to", fshow(new_target));
        store_target <= new_target;
    endrule

    rule err;
        if (invalidate_target.wget() matches tagged Valid .v) begin 
            $display("Error in input unit");
            $finish(-1);
        end 
        if (lookup_response.wget() matches tagged Valid .v) begin 
            $display("Error in input unit");
            $finish(-1);
        end 
    endrule 

    interface Get get;
        method ActionValue#(DataWithTarget) get if (store_target matches tagged Tag_Entry .e &&& e.sid == in.first.id.sid);
            in.deq;
            return DataWithTarget {data: in.first, x: e.x, y: e.y};
        endmethod 
    endinterface 

    interface put = in;
endmodule

module mkRoutingTranslatorTest (Empty);
    let request <- mkPipelineFIFOF();
    let response <- mkRWire();
    let invalidate <- mkRWire();

    let trans <- mkRoutingTranslator(
        request, 
        response,
        invalidate
    );

    mkAutoFSM(
        seq 
            action 
                trans.put.enq(ChannelMessage {
                    id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}
                });
                $display("Enqueued");
            endaction 
            while (!request.notEmpty) action 
                noAction;
                $display("Waiting");
            endaction
            action 
                response.wset(Entry {sid: StreamID {id: 1, compute_type: ComputeType_MU}, x: 2, y: 2});
                request.deq;
                $display("Set response");
            endaction 
            action 
                let x <- trans.get.get();
                $display("Translator: ", fshow(x));
            endaction 
            action 
                invalidate.wset(StreamID {id: 1, compute_type: ComputeType_MU});
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule

endpackage