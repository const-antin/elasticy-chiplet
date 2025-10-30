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
import DReg::*;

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
    Reg#(Maybe#(Entry)) lookup_response,
    Reg#(Maybe#(StreamID)) invalidate_target) (RoutingTranslator);

    FIFOF#(ChannelMessage) in <- mkPipelineFIFOF;

    Reg#(InternalTableState) store_target <- mkReg(tagged Tag_Invalid); // previous from each direction, PMU, PCU0, PCU1, PCU2

    PulseWire deq_pulse <- mkPulseWire;

    (* fire_when_enabled *)
    // (* no_implicit_conditions *)
    rule run;
        InternalTableState new_target = store_target;
        
        if (in.notEmpty &&& lookup_request.notFull) begin 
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

        if (new_target matches tagged Tag_Requested .req &&& lookup_response matches tagged Valid .e &&& e.sid == req) begin 
            $display("Processed response");
            new_target = tagged Tag_Entry e;
        end 

        // Invalidate entries if necessary
        if (invalidate_target matches tagged Valid .tid) begin 
            $display("Found an invalidate target: ", fshow(tid));
            $display("Current target: ", fshow(new_target));
            if (new_target matches tagged Tag_Entry .e &&& tid == e.sid) begin 
                new_target = tagged Tag_Invalid;
                $display("Invalidated target");
            end 
        end

        if (deq_pulse) begin 
            in.deq;
        end 

        // $display("Setting store_target to", fshow(new_target));
        store_target <= new_target;
    endrule

    interface Get get;
        method ActionValue#(DataWithTarget) get if (store_target matches tagged Tag_Entry .e &&& e.sid == in.first.id.sid);
            deq_pulse.send;
            // in.deq;
            return DataWithTarget {data: in.first, x: e.x, y: e.y};
        endmethod 
    endinterface 

    interface put = in;
endmodule

module mkRoutingTranslatorTest (Empty);
    let request <- mkPipelineFIFOF();
    let response <- mkDReg(tagged Invalid);
    let invalidate <- mkDReg(tagged Invalid);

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
                response <= tagged Valid Entry {sid: StreamID {id: 1, compute_type: ComputeType_MU}, x: 2, y: 2};
                $display("Set response");
            endaction 
            action 
                let x <- trans.get.get();
                $display("Translator: ", fshow(x));
            endaction 
            action 
                invalidate <= tagged Valid StreamID {id: 1, compute_type: ComputeType_MU};
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule
endpackage