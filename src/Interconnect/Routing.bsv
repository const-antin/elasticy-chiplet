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
            $display("RoutingTranslator: Response on bus - resp.sid: ", fshow(e.id.sid), ", resp.pid: ", fshow(e.id.pid), ", store_target: ", fshow(store_target));
            $display("My state: ", fshow(store_target));
            $display("Pred: %b, %b, %b", !in.snd, in.fst.id.sid == e.id.sid);
        end
        
        // Check for lookup response FIRST using store_target, before potentially overwriting new_target with a new request
        // This ensures we don't lose a response if a new request comes in the same cycle
        if (store_target matches tagged Tag_Requested .req &&& !in.snd &&& in.fst.id.sid == req.sid) begin
            if (lookup_response matches tagged Valid .e) begin
                $display("RoutingTranslator: Checking response - req.sid: ", fshow(req.sid), ", resp.sid: ", fshow(e.id.sid), ", match: ", fshow(e.id.sid == req.sid));
                if (e.id.sid == req.sid) begin
                    $display("Processed response");
                    // Store the entry but with pid from the request to match messages (which always have pid: 0)
                    new_target = tagged Tag_Entry Entry {id: GlobalPortID {sid: e.id.sid, pid: req.pid}, x: e.x, y: e.y};
                end
            end else begin
                $display("RoutingTranslator: Waiting for response, req: ", fshow(req), ", lookup_response: Invalid");
            end
        end
        
        // If message carries an explicit NoC target, bypass lookup entirely
        Bool is_noc = False;
        Coords noc_target = unpack(0);
        case (in.fst.body) matches
            tagged Tag_NoC .p: begin
                is_noc = True;
                noc_target = p.target;
            end
            default: noAction;
        endcase

        if (!in.snd &&& !is_noc &&& lookup_request.notFull) begin 
            // Entry old / outdated? Enqueue request 
            // Compare on sid only, since pid in messages is always 0
            if (new_target matches tagged Tag_Entry .e &&& e.id.sid != in.fst.id.sid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Requested .r &&& r.sid != in.fst.id.sid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end else if (new_target matches tagged Tag_Invalid) begin 
                new_target = tagged Tag_Requested in.fst.id;
                lookup_request.enq(in.fst.id);
                $display("Requested. New target: ", fshow(new_target));
            end 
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

        // $display("Setting store_target to", fshow(new_target));
        // Do not alter store_target for explicit NoC messages
        store_target <= (is_noc ? store_target : new_target);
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
            in.snd || is_entry(in.fst.id) || (case (in.fst.body) matches tagged Tag_NoC .p: True; default: False; endcase));
            accepted <= True;
            $display("Accepting data..");
            // Preemption table traffic
            if (in.snd) begin 
                return DataWithTarget {data: in.fst, x: 0, y: 0};
            end 
            // Explicit NoC neighbor-to-neighbor routing
            else if (in.fst.body matches tagged Tag_NoC .p) begin
                return DataWithTarget {data: in.fst, x: unpack(resize(pack(p.target.x))), y: unpack(resize(pack(p.target.y)))};
            end 
            // Normal stream-based routing via lookup
            else begin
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
        $display("Data second unset");
    endrule 

    mkAutoFSM(
        seq 
            action 
                $display("Enqueued first data");
                data_first_pred <= True;
            endaction 
            while (!request.notEmpty) action 
                noAction;
                $display("Waiting for first response");
            endaction
            action 
                request.deq;
                data_first_pred <= False;
                $display("Dequeued first request. ");
                $display("Removed data from input. Attaching different data ");
            endaction 
            action
                data_second_pred <= True;
                $display("Attached different data to input");
            endaction 
            while (!request.notEmpty) action 
                $display("Waiting for second response");
            endaction
            action 
                request.deq;
                $display("Dequeued second request");
            endaction 
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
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