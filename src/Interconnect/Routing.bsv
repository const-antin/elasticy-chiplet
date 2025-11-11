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
    GlobalPortID id;
    XLoc x;
    YLoc y;
} Entry deriving (Bits, Eq, FShow);

typedef union tagged {
    Entry Tag_Entry;
    GlobalPortID Tag_Requested;
    void Tag_Invalid;
} InternalTableState deriving (Bits, Eq, FShow);

interface RoutingTranslator;
    interface Get#(DataWithTarget) get;
    interface FIFOF#(Tuple2#(ChannelMessage, Bool)) put;
endinterface 

module mkRoutingTranslator#(
    FIFOF#(GlobalPortID) lookup_request,
    Reg#(Maybe#(Entry)) lookup_response,
    Reg#(Maybe#(StreamID)) invalidate_target) (RoutingTranslator);

    FIFOF#(Tuple2#(ChannelMessage, Bool)) in <- mkPipelineFIFOF;

    Reg#(InternalTableState) store_target <- mkReg(tagged Tag_Invalid); // previous from each direction, PMU, PCU0, PCU1, PCU2

    PulseWire deq_pulse <- mkPulseWire;

    // (* fire_when_enabled *)  // Removed: conflicts with shared FIFOF writes
    // (* no_implicit_conditions *)
    rule run;
        InternalTableState new_target = store_target;
        
        if (in.notEmpty &&& !in.first.snd &&& lookup_request.notFull) begin 
            // Entry old / outdated? Enqueue request 
            if (new_target matches tagged Tag_Entry .e &&& e.id != in.first.fst.id) begin 
                new_target = tagged Tag_Requested in.first.fst.id;
                lookup_request.enq(in.first.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Requested .r &&& r != in.first.fst.id) begin 
                new_target = tagged Tag_Requested in.first.fst.id;
                lookup_request.enq(in.first.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Invalid) begin 
                new_target = tagged Tag_Requested in.first.fst.id;
                lookup_request.enq(in.first.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end 
        end 

        if (new_target matches tagged Tag_Requested .req &&& lookup_response matches tagged Valid .e &&& e.id == req) begin 
            $display("Processed response");
            new_target = tagged Tag_Entry e;
        end 

        // Invalidate entries if necessary
        if (invalidate_target matches tagged Valid .tid) begin 
            $display("Found an invalidate target: ", fshow(tid));
            $display("Current target: ", fshow(new_target));
            if (new_target matches tagged Tag_Entry .e &&& tid == e.id.sid) begin 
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

    function Bool is_entry(GlobalPortID x);
        if (store_target matches tagged Tag_Entry .e &&& e.id == x) begin 
            return True;
        end else begin 
            return False;
        end
    endfunction

    interface Get get;
        method ActionValue#(DataWithTarget) get if (
            in.first.snd || is_entry(in.first.fst.id));
            deq_pulse.send;
            if (in.first.snd) begin 
                return DataWithTarget {data: in.first.fst, x: 0, y: 0}; // preemption table
            end else begin
            // in.deq;
                return DataWithTarget {data: in.first.fst, x: store_target.Tag_Entry.x, y: store_target.Tag_Entry.y};
            end 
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
                trans.put.enq(tuple2(ChannelMessage {
                    id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}
                }, False));
                $display("Enqueued");
            endaction 
            while (!request.notEmpty) action 
                noAction;
                $display("Waiting");
            endaction
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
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