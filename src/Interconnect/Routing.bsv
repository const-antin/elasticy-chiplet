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
import CommitIfc::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_ROUTING
    `define DEBUG_ROUTING_DISPLAY(args) $display args
`else
    `define DEBUG_ROUTING_DISPLAY(args) if (False) $display args
`endif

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
    interface RecvCommit#(Tuple2#(ChannelMessage, Bool)) recv;
endinterface 

module mkRoutingTranslator#(
    FIFOF#(GlobalPortID) lookup_request,
    Reg#(Maybe#(Entry)) lookup_response,
    Reg#(Maybe#(StreamID)) invalidate_target) (RoutingTranslator);

    Wire#(Tuple2#(ChannelMessage, Bool)) in <- mkWire();
    Wire#(Bool) accepted <- mkDWire(False);

    Reg#(InternalTableState) store_target <- mkReg(tagged Tag_Invalid); // previous from each direction, PMU, PCU0, PCU1, PCU2

    (* fire_when_enabled *)
    // (* no_implicit_conditions *)
    rule run;
        InternalTableState new_target = store_target;
        
        // Debug: always show if we see a response on the bus
        if (lookup_response matches tagged Valid .e) begin
            `DEBUG_ROUTING_DISPLAY(("RoutingTranslator: Response on bus - resp.sid: ", fshow(e.id.sid), ", resp.pid: ", fshow(e.id.pid), ", store_target: ", fshow(store_target)));
            `DEBUG_ROUTING_DISPLAY(("My state: ", fshow(store_target)));
            `DEBUG_ROUTING_DISPLAY(("Pred: %b, %b, %b", !in.snd, in.fst.id.sid == e.id.sid));
        end
        
        // Check for lookup response FIRST using store_target, before potentially overwriting new_target with a new request
        // This ensures we don't lose a response if a new request comes in the same cycle
        if (store_target matches tagged Tag_Requested .req &&& !in.snd &&& in.fst.id.sid == req.sid) begin
            if (lookup_response matches tagged Valid .e) begin
                `DEBUG_ROUTING_DISPLAY(("RoutingTranslator: Checking response - req.sid: ", fshow(req.sid), ", resp.sid: ", fshow(e.id.sid), ", match: ", fshow(e.id.sid == req.sid)));
                if (e.id.sid == req.sid) begin
                    `DEBUG_ROUTING_DISPLAY(("Processed response"));
                    // Store the entry but with pid from the request to match messages (which always have pid: 0)
                    new_target = tagged Tag_Entry Entry {id: GlobalPortID {sid: e.id.sid, pid: req.pid}, x: e.x, y: e.y};
                end
            end else begin
                `DEBUG_ROUTING_DISPLAY(("RoutingTranslator: Waiting for response, req: ", fshow(req), ", lookup_response: Invalid"));
            end
        end
        
        if (!in.snd &&& lookup_request.notFull) begin 
            // Entry old / outdated? Enqueue request 
            // Compare on sid only, since pid in messages is always 0
            if (new_target matches tagged Tag_Entry .e &&& e.id.sid != in.fst.id.sid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                `DEBUG_ROUTING_DISPLAY(("Requested. New target: ", fshow(new_target)));
            end else if (new_target matches tagged Tag_Requested .r &&& r.sid != in.fst.id.sid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                `DEBUG_ROUTING_DISPLAY(("Requested. New target: ", fshow(new_target)));
            end else if (new_target matches tagged Tag_Invalid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                `DEBUG_ROUTING_DISPLAY(("Requested. New target: ", fshow(new_target)));
            end
        end 
        if (!in.snd &&& !lookup_request.notFull) begin 
            `DEBUG_ROUTING_DISPLAY(("I would like to enqueue a request, but the request FIFO is full"));
        end 

        // Invalidate entries if necessary
        if (invalidate_target matches tagged Valid .tid) begin 
            `DEBUG_ROUTING_DISPLAY(("Found an invalidate target: ", fshow(tid)));
            `DEBUG_ROUTING_DISPLAY(("Current target: ", fshow(new_target)));
            if (new_target matches tagged Tag_Entry .e &&& tid == e.id.sid) begin 
                new_target = tagged Tag_Invalid;
                `DEBUG_ROUTING_DISPLAY(("Invalidated target"));
            end 
        end

        // $display("Setting store_target to", fshow(new_target));
        store_target <= new_target;
    endrule

    function Bool is_entry(GlobalPortID x);
        // Match on sid only, since pid in messages is always 0 but stored entry may have different pid
        if (store_target matches tagged Tag_Entry .e &&& e.id.sid == x.sid) begin 
            return True;
        end else begin 
            return False;
        end
    endfunction

    interface Get get;
        method ActionValue#(DataWithTarget) get if (
            in.snd || is_entry(in.fst.id));
            accepted <= True;
            `DEBUG_ROUTING_DISPLAY(("Accepting data.."));
            if (in.snd) begin 
                return DataWithTarget {data: in.fst, x: 0, y: 0}; // preemption table
            end else begin
                return DataWithTarget {data: in.fst, x: store_target.Tag_Entry.x, y: store_target.Tag_Entry.y};
            end 
        endmethod 
    endinterface 

    interface RecvCommit recv;
        method Action datain(Tuple2#(ChannelMessage, Bool) d);
            in <= d;
        endmethod

        method Bool accept();
            return accepted;
        endmethod
    endinterface

endmodule

module mkSimpleRoutingTranslatorTest (Empty);
    let request <- mkPipelineFIFOF();
    let response <- mkDReg(tagged Invalid);
    let invalidate <- mkDReg(tagged Invalid);

    let in <- mkPipelineFIFOF();

    let trans <- mkRoutingTranslator(
        request, 
        response,
        invalidate
    );

    mkConnection(trans.recv, toGet(in));

    mkAutoFSM(
        seq 
            action 
                in.enq(tuple2(ChannelMessage {
                    id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, 
                    body: unpack(0)
                }, False));
                `DEBUG_ROUTING_DISPLAY(("Enqueued"));
            endaction 
            while (!request.notEmpty) action 
                noAction;
                `DEBUG_ROUTING_DISPLAY(("Waiting"));
            endaction
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
                `DEBUG_ROUTING_DISPLAY(("Set response"));
            endaction 
            action 
                let x <- trans.get.get();
                `DEBUG_ROUTING_DISPLAY(("Translator: ", fshow(x)));
            endaction 
            action 
                invalidate <= tagged Valid StreamID {id: 1, compute_type: ComputeType_MU};
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule

/* First: Connect a input to the translator, give no response. 
 * Then connect another input, and check if the translator issues a new request.
 */
module mkPreemptedRoutingTranslatorTest (Empty);
    let request <- mkPipelineFIFOF();
    let response <- mkDReg(tagged Invalid);
    let invalidate <- mkDReg(tagged Invalid);

    let trans <- mkRoutingTranslator(
        request,
        response,
        invalidate
    );

    let data_first = tuple2(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, 
        body: unpack(0)
    }, False);

    let data_second = tuple2(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 2}, 
        body: unpack(0)
    }, False);

    Reg#(Bool) data_first_pred <- mkReg(False);
    Reg#(Bool) data_second_pred <- mkReg(False);

    rule put_data_first if (data_first_pred);
        trans.recv.datain(data_first);
    endrule 

    rule put_data_second if (data_second_pred);
        trans.recv.datain(data_second);
    endrule 

    rule data_second_unset if (data_second_pred && trans.recv.accept);
        data_second_pred <= False;
        `DEBUG_ROUTING_DISPLAY(("Data second unset"));
    endrule 

    mkAutoFSM(
        seq 
            action 
                `DEBUG_ROUTING_DISPLAY(("Enqueued first data"));
                data_first_pred <= True;
            endaction 
            while (!request.notEmpty) action 
                noAction;
                `DEBUG_ROUTING_DISPLAY(("Waiting for first response"));
            endaction
            action 
                request.deq;
                data_first_pred <= False;
                `DEBUG_ROUTING_DISPLAY(("Dequeued first request. "));
                `DEBUG_ROUTING_DISPLAY(("Removed data from input. Attaching different data "));
            endaction 
            action
                data_second_pred <= True;
                `DEBUG_ROUTING_DISPLAY(("Attached different data to input"));
            endaction 
            while (!request.notEmpty) action 
                `DEBUG_ROUTING_DISPLAY(("Waiting for second response"));
            endaction
            action 
                request.deq;
                `DEBUG_ROUTING_DISPLAY(("Dequeued second request"));
            endaction 
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
                `DEBUG_ROUTING_DISPLAY(("Set response"));
            endaction 
            action 
                let x <- trans.get.get();
                `DEBUG_ROUTING_DISPLAY(("Translator: ", fshow(x)));
            endaction 
            action 
                invalidate <= tagged Valid StreamID {id: 1, compute_type: ComputeType_MU};
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule 

endpackage