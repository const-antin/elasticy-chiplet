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

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_ROUTING 0
`define DEBUG_ROUTING_DISPLAY(args) (`DEBUG_ROUTING != 0 ? $display args : noAction)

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
    interface RecvCommit#(Tuple2#(ChannelMessageBits, Bool)) recv;
endinterface 

module mkRoutingTranslator#(
    FIFOF#(GlobalPortID) lookup_request,
    Reg#(Maybe#(Entry)) lookup_response,
    Reg#(Maybe#(StreamID)) invalidate_target) (RoutingTranslator);

    Wire#(Tuple2#(ChannelMessageBits, Bool)) in <- mkWire();
    Wire#(Bool) accepted <- mkDWire(False);

    Reg#(InternalTableState) store_target <- mkReg(tagged Tag_Invalid); // previous from each direction, PMU, PCU0, PCU1, PCU2

    (* fire_when_enabled *)
    // (* no_implicit_conditions *)
    rule run;
        InternalTableState new_target = store_target;
        
        // Debug: always show if we see a response on the bus
        ChannelMessage cm = unpack(in.fst);
        if (lookup_response matches tagged Valid .e) begin
            `DEBUG_ROUTING_DISPLAY(("RoutingTranslator: Response on bus - resp.sid: ", fshow(e.id.sid), ", resp.pid: ", fshow(e.id.pid), ", store_target: ", fshow(store_target)));
            `DEBUG_ROUTING_DISPLAY(("My state: ", fshow(store_target)));
            `DEBUG_ROUTING_DISPLAY(("Pred: %b, %b, %b", !in.snd, cm.id.sid == e.id.sid));
        end
        
        // Check for lookup response FIRST using store_target, before potentially overwriting new_target with a new request
        // This ensures we don't lose a response if a new request comes in the same cycle
        if (store_target matches tagged Tag_Requested .req &&& !in.snd &&& cm.id.sid == req.sid) begin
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
        
        // If message carries an explicit NoC target, bypass lookup entirely
        Bool is_noc = False;
        Coords noc_target = unpack(0);
        case (cm.body) matches
            // tagged Tag_NoC .p: begin
            //     is_noc = True;
            //     noc_target = p.target;
            // end
            default: noAction;
        endcase

        if (!in.snd &&& !is_noc &&& lookup_request.notFull) begin 
            // Entry old / outdated? Enqueue request 
            // Compare on sid only, since pid in messages is always 0
            if (new_target matches tagged Tag_Entry .e &&& e.id.sid != cm.id.sid) begin 
                new_target = tagged Tag_Requested cm.id;
                lookup_request.enq(cm.id);
                `DEBUG_ROUTING_DISPLAY(("Requested. New target: ", fshow(new_target)));
            end else if (new_target matches tagged Tag_Requested .r &&& r.sid != cm.id.sid) begin 
                new_target = tagged Tag_Requested cm.id;
                lookup_request.enq(cm.id);
                `DEBUG_ROUTING_DISPLAY(("Requested. New target: ", fshow(new_target)));
            end else if (new_target matches tagged Tag_Invalid) begin 
                new_target = tagged Tag_Requested cm.id;
                lookup_request.enq(cm.id);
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
        // Do not alter store_target for explicit NoC messages
        store_target <= (is_noc ? store_target : new_target);
    endrule

    function Bool is_entry(ChannelMessageBits cm_bits);
        ChannelMessage cm = unpack(cm_bits);
        GlobalPortID x = cm.id;
        // Match on sid only, since pid in messages is always 0 but stored entry may have different pid
        if (store_target matches tagged Tag_Entry .e &&& e.id.sid == x.sid) begin 
            return True;
        end else begin 
            return False;
        end
    endfunction

    interface Get get;
        method ActionValue#(DataWithTarget) get if (
            // in.snd || is_entry(in.fst) || (case (unpack(in.fst).body) matches tagged Tag_NoC .p: True; default: False; endcase));
            in.snd || is_entry(in.fst));
            accepted <= True;
            `DEBUG_ROUTING_DISPLAY(("Accepting data.."));


            ChannelMessage cm = unpack(in.fst);
            if (in.snd) begin 
                return DataWithTarget {data: in.fst, x: 0, y: 0, route_yx: False};
            end 
            // Explicit NoC neighbor-to-neighbor routing
            // else if (cm.body matches tagged Tag_NoC .p) begin
            //     return DataWithTarget {data: in.fst, x: unpack(resize(pack(p.target.x))), y: unpack(resize(pack(p.target.y)))};
            // end 
            // Normal stream-based routing via lookup
            else begin
                return DataWithTarget {data: in.fst, x: store_target.Tag_Entry.x, y: store_target.Tag_Entry.y, route_yx: False};
            end 
        endmethod 
    endinterface 

    interface RecvCommit recv;
        method Action datain(Tuple2#(ChannelMessageBits, Bool) d);
            in <= d;
        endmethod

        method Bool accept();
            return accepted;
        endmethod
    endinterface

endmodule