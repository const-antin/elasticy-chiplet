`ifdef HYBRID_STREAMING_SETUP
package HybridVCDestinationEndpoint;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;

interface HybridDestinationEndpoint#(numeric type source_slots);
    // Optional once before traffic; pending control also belongs to the old identity.
    method Action set_location(Location location);
    interface Vector#(3, FIFOF#(HybridControl)) network_in;
    // Consume-only output: callers may inspect status/head and dequeue.
    // Calling enq or clear is unsupported; external enq competes with ACKs.
    interface FIFOF#(HybridControl) network_out;
    interface SendCommit#(ChannelMessageBits) requests;
    method Action endpoint_response(Location requester, ChannelMessageBits response);
    method Bool ready;
    method Action put(HybridDataFlit flit);
    interface SendCommit#(ChannelMessageBits) data_out;
    method Bool idle;
endinterface

// One entry per tracked physical source port, including a generation tombstone.
// The configurable checked bound may be smaller than the topology. Exhaustion
// is an unsupported-workload error, NOT silently dropped control or transparent
// backpressure (which could block an admitted connection's close behind a new
// connection's initial-mode message in class2). Tombstones are not evicted.
// The active accounting key is separate: a new generation may be waiting here
// after arrival-close while old payload is still in the consumer FIFO.
typedef struct {
    Bool valid;
    HybridConnectionKey key;
    Location reply_owner;
    Bool requested;
    Bool request_sent;
    UInt#(8) ctr;
    HybridCounter request_order;
    Bool mode_seen;
    Bool private_mode;
    // A connection promotes at most once (E2E epoch 0 -> private epoch 1).
    Bool upgraded;
    Bool response_seen;
    Bool response_sent;
    HybridCounter response_order;
    Bool started;
    Bool completed;
    Maybe#(HybridControlTag) management;
    Bool management_upgraded;
    HybridCounter management_count;
} HybridDestinationEntry deriving (Bits, Eq, FShow);

function HybridDestinationEntry emptyDestinationEntry;
    return HybridDestinationEntry {valid:False,key:unpack(0),reply_owner:unpack(0),requested:False,
        request_sent:False,ctr:0,request_order:0,
        mode_seen:False,private_mode:False,upgraded:False,response_seen:False,response_sent:False,
        response_order:0,started:False,completed:False,management:tagged Invalid,
        management_upgraded:False,management_count:0};
endfunction

typedef TMin#(source_slots,HybridDestinationConnections)
    HybridDestinationTableSlots#(numeric type source_slots);

module mkHybridDestinationEndpoint#(Location initial_location, PortID input_port, Integer window)
    (HybridDestinationEndpoint#(source_slots))
    provisos (Add#(1, spare_sources, source_slots));
    if (valueOf(HybridDestinationConnections) < 1)
        error("HYBRID_DESTINATION_CONNECTIONS must be positive");
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    Vector#(3, FIFOF#(HybridControl)) incoming <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    FIFOF#(HybridControl) outgoing <- mkSizedFIFOF(valueOf(HybridControlDepth));
    FIFOF#(Tuple3#(HybridConnectionKey,UInt#(8),Bool)) original_requests <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple3#(Location,GlobalPortID,PortID)) original_responses <- mkSizedFIFOF(2);
    // Legacy terminate has no transport semantics, including when generation
    // is zero or the transport has already closed. Keep its ordered control
    // metadata separate from the transport generation tombstones.
    FIFOF#(Tuple3#(HybridConnectionKey,UInt#(8),HybridCounter)) terminations <- mkUGSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) payload <- mkUGSizedFIFOF(valueOf(HybridDestinationSlots));
    HybridDestination#(HybridConnectionKey, HybridDestinationSlots) accounting <- mkHybridDestination;
    Vector#(HybridDestinationTableSlots#(source_slots), Reg#(HybridDestinationEntry)) entries <- replicateM(mkReg(emptyDestinationEntry));
    Reg#(HybridCounter) next_request <- mkReg(0);
    Reg#(HybridCounter) next_response <- mkReg(0);
    Reg#(Bool) active <- mkReg(False);
    Reg#(HybridConnectionKey) active_key <- mkRegU;
    Reg#(Bool) active_private <- mkReg(False);
    Reg#(HybridCounter) active_epoch <- mkReg(0);
    Reg#(Maybe#(HybridControlTag)) management <- mkReg(tagged Invalid);
    Reg#(HybridCounter) management_count <- mkReg(0);
    Reg#(HybridCounter) grant_sent <- mkReg(0);
    RWire#(HybridConnectionKey) request_sent <- mkRWire;
    RWire#(HybridConnectionKey) response_sent <- mkRWire;
    RWire#(HybridConnectionKey) opened <- mkRWire;
    RWire#(HybridConnectionKey) completed <- mkRWire;
    RWire#(HybridConnectionKey) promoted <- mkRWire;
    RWire#(HybridConnectionKey) management_taken <- mkRWire;
    RWire#(HybridControl) control_received <- mkRWire;
    RWire#(Tuple3#(Location,GlobalPortID,PortID)) response_received <- mkRWire;
    PulseWire requests_acked <- mkPulseWire;
    PulseWire data_acked <- mkPulseWire;

    function HybridControl reply(HybridControlTag tag, HybridConnectionKey k,
                                  HybridCounter epoch, HybridCounter count);
        return HybridControl {tag:tag,key:k,setup_id:0,mode_epoch:epoch,count:count,
            age:0,allocation_epoch:0,vc:0,target:k.source,waiter:here,request_ctr:0,
            private_possible:False,upgrade:False,reverse_path:True,
            target_upper:hybridUpper(k.source),waiter_upper:hybridUpper(here)};
    endfunction

    rule receive_management;
        control_received.wset(incoming[2].first);
        incoming[2].deq;
    endrule
    rule receive_original (!incoming[2].notEmpty &&
                           (incoming[0].first.tag != HEndpointTerminate || terminations.notFull));
        control_received.wset(incoming[0].first);
        incoming[0].deq;
    endrule
    rule receive_response;
        response_received.wset(original_responses.first);
        original_responses.deq;
    endrule

    // All guarded FIFO reads occur in the receiving rules above. Their event
    // wires let the merger always service completion/open/promotion pulses,
    // including while a full terminate queue stalls original control ingress.
    (* fire_when_enabled, no_implicit_conditions *)
    rule metadata;
        Vector#(HybridDestinationTableSlots#(source_slots), HybridDestinationEntry) next = readVReg(entries);
        Bool new_response = False;
        for (Integer i=0; i<valueOf(HybridDestinationTableSlots#(source_slots)); i=i+1) begin
            if (request_sent.wget matches tagged Valid .k &&& next[i].key == k)
                next[i].request_sent = True;
            if (response_sent.wget matches tagged Valid .k &&& next[i].key == k)
                next[i].response_sent = True;
            if (opened.wget matches tagged Valid .k &&& next[i].key == k)
                next[i].started = True;
            if (completed.wget matches tagged Valid .k &&& next[i].key == k)
                next[i].completed = True;
            if (promoted.wget matches tagged Valid .k &&& next[i].key == k) begin
                next[i].private_mode = True;
                next[i].upgraded = True;
            end
            if (management_taken.wget matches tagged Valid .k &&& next[i].key == k)
                next[i].management = tagged Invalid;
        end
        if (response_received.wget matches tagged Valid {.requester,.target_port,.requester_port}) begin
            Bool found = False;
            for (Integer i=0; i<valueOf(HybridDestinationTableSlots#(source_slots)); i=i+1) begin
                if (next[i].valid && next[i].requested && next[i].request_sent &&
                    next[i].key.source == requester && next[i].key.source_port == requester_port &&
                    next[i].key.target_port == target_port && !next[i].completed) begin
                    found = True;
                    if (!next[i].response_seen) begin
                        next[i].response_seen = True;
                        next[i].response_order = next_response;
                        new_response = True;
                    end
                end
            end
            if (!found) begin
                $display("FATAL hybrid destination response without request"); $finish(1);
            end
        end
        if (new_response) begin
            if (next_response == maxBound) begin
                $display("FATAL hybrid destination response order overflow"); $finish(1);
            end else next_response <= next_response + 1;
        end
        // Class 2 remains drainable even while the scheduler stalls class 0.
        if (control_received.wget matches tagged Valid .c) begin
            if (c.key.target == here && c.key.target_port.pid == input_port) begin
                if (c.tag==HEndpointTerminate) begin
                    terminations.enq(tuple3(c.key,c.request_ctr,next_request));
                    next_request<=next_request+1;
                    if (next_request==maxBound) begin
                        $display("FATAL hybrid destination request order overflow"); $finish(1);
                    end
                end else begin
                Maybe#(UInt#(TMax#(1,TLog#(HybridDestinationTableSlots#(source_slots))))) chosen = tagged Invalid;
                Maybe#(UInt#(TMax#(1,TLog#(HybridDestinationTableSlots#(source_slots))))) unused = tagged Invalid;
                for (Integer i=0; i<valueOf(HybridDestinationTableSlots#(source_slots)); i=i+1) begin
                    if (next[i].valid && next[i].key.source == c.key.source && next[i].key.source_port == c.key.source_port)
                        chosen = tagged Valid fromInteger(i);
                    if (!next[i].valid) unused = tagged Valid fromInteger(i);
                end
                if (!isValid(chosen)) chosen = unused;
                if (chosen matches tagged Valid .index) begin
                    let e = next[index];
                    Bool admissible = True;
                    if (!e.valid || c.key.generation > e.key.generation) begin
                        if (e.valid && !e.completed) begin
                            $display("FATAL hybrid destination overlapping source generations"); $finish(1);
                            admissible = False;
                        end else begin
                            e = emptyDestinationEntry;
                            e.valid = True; e.key = c.key;
                        end
                    end else if (c.key != e.key || e.completed) admissible = False;
                    if (admissible) begin
                        case (c.tag)
                            HEndpointRequest: if (!e.requested) begin
                                e.requested=True; e.ctr=c.request_ctr; e.reply_owner=c.waiter;
                                e.request_order=next_request; next_request<=next_request+1;
                                if (next_request == maxBound) begin
                                    $display("FATAL hybrid destination request order overflow"); $finish(1);
                                end
                            end
                            HInitialMode: if (!e.mode_seen) begin e.mode_seen=True; e.private_mode=c.private_possible; end
                            HFenceRequest, HCloseRequest: begin
                                // Ignore duplicate old epochs after promotion and any
                                // control targeting a retired active context.
                                Bool current = c.mode_epoch == (e.upgraded ? 1 : 0);
                                if (current && !(e.private_mode && c.tag==HFenceRequest)) begin
                                    if (!isValid(e.management)) begin
                                        e.management=tagged Valid c.tag;
                                        e.management_upgraded=c.mode_epoch==1; e.management_count=c.count;
                                    end else if (e.management != tagged Valid c.tag || e.management_upgraded != (c.mode_epoch==1) || e.management_count != c.count) begin
                                        $display("FATAL hybrid destination inconsistent pending management"); $finish(1);
                                    end
                                end
                            end
                            default: noAction;
                        endcase
                        next[index] = e;
                    end
                end else begin
                    $display("FATAL hybrid destination source_slots capacity exceeded limit=%0d topology=%0d",
                        valueOf(HybridDestinationTableSlots#(source_slots)),valueOf(source_slots)); $finish(1);
                end
                end
            end
        end
        for (Integer i=0; i<valueOf(HybridDestinationTableSlots#(source_slots)); i=i+1) entries[i] <= next[i];
    endrule

    rule unused_class (incoming[1].notEmpty); incoming[1].deq; endrule

    HybridDestinationEntry request_candidate = emptyDestinationEntry;
    HybridDestinationEntry response_candidate = emptyDestinationEntry;
    HybridDestinationEntry open_candidate = emptyDestinationEntry;
    HybridDestinationEntry active_entry = emptyDestinationEntry;
    for (Integer i=0; i<valueOf(HybridDestinationTableSlots#(source_slots)); i=i+1) begin
        let e = entries[i];
        if (e.valid && e.requested && !e.request_sent &&
            (!request_candidate.valid || e.request_order < request_candidate.request_order)) request_candidate=e;
        if (e.valid && e.response_seen && !e.response_sent &&
            (!response_candidate.valid || e.response_order < response_candidate.response_order)) response_candidate=e;
        // Include unconfigured earliest response: later responses cannot bypass it.
        if (e.valid && e.response_seen && !e.started && !e.completed &&
            (!open_candidate.valid || e.response_order < open_candidate.response_order)) open_candidate=e;
        if (e.valid && e.key == active_key) active_entry=e;
    end

    rule forward_request ((request_candidate.valid || terminations.notEmpty) && original_requests.notFull);
        let e = request_candidate;
        match {.terminate_key,.terminate_ctr,.terminate_order} = terminations.first;
        Bool request_is_terminate = terminations.notEmpty &&
            (!e.valid || terminate_order < e.request_order);
        let k = request_is_terminate ? terminate_key : e.key;
        original_requests.enq(tuple3(k,request_is_terminate ? terminate_ctr : e.ctr,request_is_terminate));
        if (request_is_terminate) terminations.deq;
        else request_sent.wset(k);
    endrule
    // Private data may already be at this router. Acknowledging a future
    // context before its accounting opens could let it enter the old context.
    rule forward_response (response_candidate.valid && active && response_candidate.key==active_key);
        let c=reply(HStreamResponse,response_candidate.key,0,0);
        c.target=response_candidate.reply_owner;
        outgoing.enq(c);
        response_sent.wset(response_candidate.key);
    endrule
    rule open_context (!active && accounting.reusable && open_candidate.valid &&
                       open_candidate.mode_seen);
        accounting.open(open_candidate.key,open_candidate.private_mode,fromInteger(window));
        active<=True; active_key<=open_candidate.key; active_private<=open_candidate.private_mode;
        active_epoch<=0; grant_sent<=0; management<=tagged Invalid;
        opened.wset(open_candidate.key);
    endrule
    rule apply_management (active_entry.management matches tagged Valid .tag &&& active && !isValid(management));
        if ((active_entry.management_upgraded ? 1 : 0) == active_epoch) begin
            if (tag==HFenceRequest) accounting.fence(active_key,active_epoch,active_entry.management_count);
            else accounting.close(active_key,active_epoch,active_entry.management_count);
            management<=tagged Valid tag; management_count<=active_entry.management_count;
        end
        management_taken.wset(active_key);
    endrule
    (* descending_urgency = "ack_fence, ack_close, forward_response, send_grant" *)
    rule ack_fence (active && management == tagged Valid HFenceRequest && accounting.fence_ready);
        outgoing.enq(reply(HFenceResponse,active_key,active_epoch,management_count));
        accounting.ack_fence;
        promoted.wset(active_key);
        active_private<=True; active_epoch<=active_epoch+1; management<=tagged Invalid;
    endrule
    rule ack_close (active && management == tagged Valid HCloseRequest && accounting.close_ready);
        outgoing.enq(reply(HCloseResponse,active_key,active_epoch,management_count));
        accounting.ack_close; active<=False; management<=tagged Invalid;
        completed.wset(active_key);
    endrule
    rule send_grant (active && !active_private && !isValid(management) &&
                     !isValid(active_entry.management) && accounting.granted > grant_sent);
        let c=reply(HStreamGrant,active_key,active_epoch,accounting.granted);
        c.target=active_entry.reply_owner;
        outgoing.enq(c);
        grant_sent<=accounting.granted;
    endrule
    (* fire_when_enabled, no_implicit_conditions *)
    rule retire_request;
        if (requests_acked && original_requests.notEmpty) original_requests.deq;
    endrule
    (* fire_when_enabled *)
    rule retire_payload;
        if (data_acked && payload.notEmpty && accounting.occupied > 0) begin
            payload.deq; accounting.retire;
        end
    endrule

    Vector#(3,FIFOF#(HybridControl)) input_interfaces = newVector;
    // These are enqueue-only network ingress queues. Do not expose internal
    // dequeue/clear side effects: an external dequeue would suppress the
    // always-firing metadata event merger across a synthesized boundary.
    for (Integer i=0; i<3; i=i+1) begin
        input_interfaces[i] = interface FIFOF;
            method Action enq(HybridControl c); incoming[i].enq(c); endmethod
            method Bool notFull = incoming[i].notFull;
            method Bool notEmpty = incoming[i].notEmpty;
            method HybridControl first = incoming[i].first;
            method Action deq; noAction; endmethod
            method Action clear; noAction; endmethod
        endinterface;
    end
    method Action set_location(Location location)
        if(!isValid(relocated) && !active && !payload.notEmpty && next_request==0 && next_response==0);
        relocated<=tagged Valid location;
    endmethod
    interface network_in = input_interfaces;
    interface network_out = outgoing;
    interface SendCommit requests;
        method ChannelMessageBits dataout if (original_requests.notEmpty);
            match {.k,.ctr,.terminate} = original_requests.first;
            ChannelMessageRequestType r = ChannelMessageRequestType {location:k.source,
                ctr:ctr,requester_port:k.source_port,target_location:k.target};
            return pack(ChannelMessage {id:k.target_port,
                body:terminate ? tagged Tag_Terminate r : tagged Tag_Request r});
        endmethod
        method Action ack; requests_acked.send; endmethod
    endinterface
    method Action endpoint_response(Location requester, ChannelMessageBits response);
        ChannelMessage cm = unpack(response);
        case (cm.body) matches
            tagged Tag_Response .r: begin
                if (r.responder_location != here) begin
                    $display("FATAL hybrid destination wrong endpoint responder"); $finish(1);
                end else original_responses.enq(tuple3(requester,cm.id,r.requester_port));
            end
            default: begin $display("FATAL hybrid destination invalid endpoint response"); $finish(1); end
        endcase
    endmethod
    method Bool ready = active && accounting.can_arrive(active_private) && payload.notFull;
    method Action put(HybridDataFlit f) if (active && accounting.can_arrive(active_private) && payload.notFull);
        accounting.arrive(f.key,f.mode_epoch,f.sequence_number,f.private_mode);
        payload.enq(f.payload);
    endmethod
    interface SendCommit data_out;
        method ChannelMessageBits dataout if (payload.notEmpty) = payload.first;
        method Action ack; data_acked.send; endmethod
    endinterface
    method Bool idle = !active && accounting.reusable;
endmodule
endpackage

`else
package HybridVCDestinationEndpoint;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;

interface HybridDestinationEndpoint#(numeric type source_slots);
    // Optional once before traffic; pending control also belongs to the old identity.
    method Action set_location(Location location);
    interface Vector#(3, FIFOF#(HybridControl)) network_in;
    // Consume-only output: callers may inspect status/head and dequeue.
    // Calling enq or clear is unsupported; external enq competes with ACKs.
    interface FIFOF#(HybridControl) network_out;
    interface SendCommit#(ChannelMessageBits) requests;
    method Action endpoint_response(Location requester, ChannelMessageBits response);
    method Bool ready;
    method Bool marker_ready;
    method Maybe#(HybridConnectionID) active_connection;
    method Action put(HybridDataFlit flit);
    interface SendCommit#(ChannelMessageBits) data_out;
    method Bool idle;
endinterface

// Local endpoint context: physical destination/port are implicit. FIFO links
// replace lifetime age counters. Markers need only the active context, so no
// per-connection delivery count or pending management packet is stored.
typedef struct {
    HybridConnectionID owner;
    StreamID stream;
    UInt#(8) ctr;
    Bit#(5) request_next;
    Bit#(5) response_next;
    Bool valid;
    Bool requested;
    Bool request_sent;
    Bool mode_seen;
    Bool private_mode;
    Bool upgraded;
    Bool response_seen;
    Bool response_sent;
    Bool started;
    Bool completed;
} HybridDestinationEntry deriving (Bits, Eq, FShow);
function HybridDestinationEntry emptyDestinationEntry;
    return HybridDestinationEntry {owner:unpack(0),stream:unpack(0),ctr:0,
        request_next:31,response_next:31,valid:False,requested:False,
        request_sent:False,mode_seen:False,private_mode:False,upgraded:False,
        response_seen:False,response_sent:False,started:False,completed:False};
endfunction

typedef struct {
    HybridConnectionID owner;
    GlobalPortID port;
    UInt#(8) ctr;
    Bool terminate;
} HybridEndpointRequest deriving (Bits, Eq, FShow);
typedef struct {
    HybridEndpointRequest request;
    Bit#(5) next;
    Bool valid;
} HybridTermination deriving (Bits, Eq, FShow);
typedef TMin#(source_slots,HybridDestinationConnections)
    HybridDestinationTableSlots#(numeric type source_slots);

module mkHybridDestinationEndpoint#(Location initial_location, PortID input_port, Integer window)
    (HybridDestinationEndpoint#(source_slots))
    provisos (Add#(1, spare_sources, source_slots));
    if (valueOf(HybridDestinationConnections)<1 || valueOf(HybridDestinationConnections)>20)
        error("Hybrid destination connections must be locally bounded at 1..20");
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    Vector#(3,FIFOF#(HybridControl)) incoming <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    FIFOF#(HybridControl) outgoing <- mkSizedFIFOF(valueOf(HybridControlDepth));
    FIFOF#(HybridEndpointRequest) original_requests <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple3#(Location,GlobalPortID,PortID)) original_responses <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) payload <- mkUGSizedFIFOF(valueOf(HybridDestinationSlots));
    HybridDestination#(HybridConnectionID,HybridDestinationSlots) accounting <- mkHybridDestination;
    Reg#(Vector#(HybridDestinationTableSlots#(source_slots),HybridDestinationEntry)) entries <-
        mkReg(replicate(emptyDestinationEntry));
    Reg#(Vector#(2,HybridTermination)) terminations <- mkReg(replicate(unpack(0)));
    Reg#(Bit#(5)) request_head <- mkReg(31);
    Reg#(Bit#(5)) request_tail <- mkReg(31);
    Reg#(Bit#(5)) response_head <- mkReg(31);
    Reg#(Bit#(5)) response_tail <- mkReg(31);
    Reg#(Bit#(5)) response_cursor <- mkReg(31);
    Reg#(Bit#(5)) active_slot <- mkReg(31);
    Reg#(Bool) active <- mkReg(False);
    Reg#(HybridConnectionID) active_key <- mkRegU;
    Reg#(Bool) active_private <- mkReg(False);
    Reg#(HybridMode) active_epoch <- mkReg(0);
    Reg#(Maybe#(Bool)) management <- mkReg(tagged Invalid); // False fence, True close
    RWire#(HybridControl) control_received <- mkRWire;
    RWire#(Tuple3#(Location,GlobalPortID,PortID)) response_received <- mkRWire;
    PulseWire request_forwarded <- mkPulseWire;
    PulseWire response_forwarded <- mkPulseWire;
    PulseWire opened <- mkPulseWire;
    PulseWire completed <- mkPulseWire;
    PulseWire promoted <- mkPulseWire;
    PulseWire requests_acked <- mkPulseWire;
    PulseWire data_acked <- mkPulseWire;

    function HybridControl reply(HybridControlTag tag, HybridConnectionID owner,
                                  HybridMode mode, HybridCredit count);
        HybridControl c=emptyHybridControl;
        c.tag=tag; c.key=hybridKeyFromID(owner); c.target=owner.source.location;
        c.target_upper=hybridUpper(owner.source.location); c.waiter_upper=hybridUpper(here);
        c.mode_epoch=mode; c.count=count; c.reverse_path=True;
        return c;
    endfunction
    // Snapshot old lifecycle state before open_context writes it. Metadata
    // consumes the opened pulse later in the cycle, without a read/write cycle.
    Wire#(Bit#(5)) metadata_slot <- mkDWire(31);
    Wire#(Bool) metadata_reusable <- mkDWire(False);
    rule snapshot_lifecycle;
        metadata_slot <= active_slot;
        metadata_reusable <= accounting.reusable;
    endrule
    function Bool control_ready(HybridControl c);
        Bool ready=True;
        for (Integer i=0;i<valueOf(HybridDestinationTableSlots#(source_slots));i=i+1)
            if (entries[i].valid && entries[i].completed && active_slot==fromInteger(i) &&
                entries[i].owner.source==hybridConnectionID(c.key).source && !accounting.reusable &&
                (c.tag==HEndpointRequest || c.tag==HInitialMode)) ready=False;
        return ready;
    endfunction
    Bool termination_room=!terminations[0].valid || !terminations[1].valid;
    rule receive_management (control_ready(incoming[2].first));
        control_received.wset(incoming[2].first);
        incoming[2].deq;
    endrule
    rule receive_original (!incoming[2].notEmpty && control_ready(incoming[0].first) &&
        (incoming[0].first.tag!=HEndpointTerminate || termination_room));
        control_received.wset(incoming[0].first);
        incoming[0].deq;
    endrule
    rule receive_response;
        response_received.wset(original_responses.first);
        original_responses.deq;
    endrule
    rule unused_class (incoming[1].notEmpty); incoming[1].deq; endrule

    // Read pointers from the old table and calculate small write intents first.
    // Each entry is written once below: chained dynamic vector updates create
    // cascaded read/modify/write muxes and very expensive elaboration.
    (* fire_when_enabled, no_implicit_conditions *)
    rule metadata;
        Bit#(5) qh=request_head, qt=request_tail;
        Bit#(5) rh=response_head, rt=response_tail, rc=response_cursor;
        if (request_forwarded) begin
            if (request_head<20) qh=entries[request_head].request_next;
            else begin
                Bit#(1) ti=truncate(request_head-20);
                qh=terminations[ti].next;
            end
            if (qh==31) qt=31;
        end
        if (response_forwarded) rc=entries[response_cursor].response_next;
        if (opened) begin
            rh=entries[response_head].response_next;
            if (rh==31) rt=31;
        end
        Bit#(5) request_link_tail=qt;
        Bit#(5) response_link_tail=rt;
        Maybe#(Bit#(5)) response_append=tagged Invalid;
        Maybe#(Bit#(5)) request_append=tagged Invalid;
        Maybe#(Bit#(5)) control_index=tagged Invalid;
        HybridDestinationEntry control_entry=emptyDestinationEntry;
        Maybe#(Bit#(1)) term_index=tagged Invalid;
        HybridTermination term_entry=unpack(0);

        if (response_received.wget matches tagged Valid {.requester,.port,.requester_port}) begin
            Maybe#(Bit#(5)) found=tagged Invalid;
            for (Integer i=0;i<valueOf(HybridDestinationTableSlots#(source_slots));i=i+1) begin
                let e=entries[i];
                if (e.valid && e.requested && e.request_sent &&
                    e.owner.source.location==requester && e.owner.source.port==requester_port &&
                    e.stream==port.sid && port.pid==input_port && !e.completed)
                    found=tagged Valid fromInteger(i);
            end
            if (found matches tagged Valid .index) begin
                if (!entries[index].response_seen) response_append=tagged Valid index;
            end else begin $display("FATAL hybrid destination response without request"); $finish(1); end
        end
        if (control_received.wget matches tagged Valid .c) begin
            if (c.key.target==here && c.key.target_port.pid==input_port) begin
                if (c.tag==HEndpointTerminate) begin
                    Bool free0=!terminations[0].valid || (request_forwarded && request_head==20);
                    Bool free1=!terminations[1].valid || (request_forwarded && request_head==21);
                    Bit#(1) ti=free0 ? 0 : 1;
                    if (!free0 && !free1) begin
                        $display("FATAL hybrid termination overflow"); $finish(1);
                    end else begin
                        term_index=tagged Valid ti;
                        term_entry=HybridTermination {request:HybridEndpointRequest {
                            owner:hybridConnectionID(c.key),port:c.key.target_port,ctr:c.request_ctr,terminate:True},
                            next:31,valid:True};
                        request_append=tagged Valid (20+zeroExtend(ti));
                    end
                end else if (c.tag==HEndpointRequest || c.tag==HInitialMode) begin
                    Maybe#(Bit#(5)) found=tagged Invalid;
                    Maybe#(Bit#(5)) vacant=tagged Invalid;
                    for (Integer i=0;i<valueOf(HybridDestinationTableSlots#(source_slots));i=i+1) begin
                        let e=entries[i];
                        if (e.valid && e.owner.source==hybridConnectionID(c.key).source)
                            found=tagged Valid fromInteger(i);
                        if (!isValid(vacant) && (!e.valid ||
                            (e.completed && (metadata_slot!=fromInteger(i) || metadata_reusable))))
                            vacant=tagged Valid fromInteger(i);
                    end
                    if (!isValid(found)) found=vacant;
                    if (found matches tagged Valid .index) begin
                        HybridDestinationEntry e=entries[index];
                        if (!e.valid || e.completed) begin
                            e=emptyDestinationEntry;
                            e.valid=True; e.owner=hybridConnectionID(c.key); e.stream=c.key.target_port.sid;
                        end
                        if (e.owner==hybridConnectionID(c.key) && e.stream==c.key.target_port.sid) begin
                            if (c.tag==HEndpointRequest && !e.requested) begin
                                e.requested=True; e.ctr=c.request_ctr; e.request_next=31;
                                request_append=tagged Valid index;
                            end
                            if (c.tag==HInitialMode && !e.mode_seen) begin
                                e.mode_seen=True; e.private_mode=c.private_possible;
                            end
                            control_index=tagged Valid index;
                            control_entry=e;
                        end else begin
                            $display("FATAL hybrid destination overlapping source identities"); $finish(1);
                        end
                    end else begin
                        $display("FATAL hybrid destination source_slots capacity exceeded limit=%0d topology=%0d",
                            valueOf(HybridDestinationTableSlots#(source_slots)),valueOf(source_slots)); $finish(1);
                    end
                end
            end
        end
        if (response_append matches tagged Valid .index) begin
            if (rt==31) rh=index;
            rt=index;
            if (rc==31) rc=index;
        end
        if (request_append matches tagged Valid .index) begin
            if (qt==31) qh=index;
            qt=index;
        end
        Vector#(HybridDestinationTableSlots#(source_slots),HybridDestinationEntry) next=newVector;
        for (Integer i=0;i<valueOf(HybridDestinationTableSlots#(source_slots));i=i+1) begin
            Bit#(5) index=fromInteger(i);
            HybridDestinationEntry e=control_index==tagged Valid index ? control_entry : entries[i];
            if (request_forwarded && request_head==index) e.request_sent=True;
            if (response_forwarded && response_cursor==index) e.response_sent=True;
            if (opened && response_head==index) e.started=True;
            if (completed && metadata_slot==index) e.completed=True;
            if (promoted && metadata_slot==index) begin e.private_mode=True; e.upgraded=True; end
            if (response_append==tagged Valid index) begin e.response_seen=True; e.response_next=31; end
            if (isValid(response_append) && response_link_tail==index)
                e.response_next=fromMaybe(31,response_append);
            if (isValid(request_append) && request_link_tail==index)
                e.request_next=fromMaybe(31,request_append);
            next[i]=e;
        end
        Vector#(2,HybridTermination) terms=newVector;
        for (Integer i=0;i<2;i=i+1) begin
            HybridTermination t=terminations[i];
            if (request_forwarded && request_head==fromInteger(20+i)) t.valid=False;
            if (term_index==tagged Valid fromInteger(i)) t=term_entry;
            if (isValid(request_append) && request_link_tail==fromInteger(20+i))
                t.next=fromMaybe(31,request_append);
            terms[i]=t;
        end
        entries<=next; terminations<=terms;
        request_head<=qh; request_tail<=qt;
        response_head<=rh; response_tail<=rt; response_cursor<=rc;
    endrule

    rule forward_request (request_head!=31 && original_requests.notFull);
        HybridEndpointRequest request=?;
        if (request_head<20) begin
            let e=entries[request_head];
            request=HybridEndpointRequest {owner:e.owner,
                port:GlobalPortID {sid:e.stream,pid:input_port},ctr:e.ctr,terminate:False};
        end else begin
            Bit#(1) ti=truncate(request_head-20);
            request=terminations[ti].request;
        end
        original_requests.enq(request);
        request_forwarded.send;
    endrule
    rule forward_response (response_cursor!=31);
        outgoing.enq(reply(HEndpointResponse,entries[response_cursor].owner,0,0));
        response_forwarded.send;
    endrule
    rule open_context (!active && accounting.reusable && response_head!=31 &&
                       entries[response_head].mode_seen && entries[response_head].response_sent);
        let e=entries[response_head];
        accounting.open(e.owner,e.private_mode,fromInteger(window));
        active<=True; active_slot<=response_head; active_key<=e.owner;
        active_private<=e.private_mode; active_epoch<=0;
        management<=tagged Invalid;
        opened.send;
    endrule
    (* descending_urgency = "ack_fence, ack_close, forward_response, send_grant" *)
    rule ack_fence (active && management==tagged Valid False && accounting.fence_ready);
        outgoing.enq(reply(HFenceResponse,active_key,active_epoch,0));
        accounting.ack_fence;
        promoted.send;
        active_private<=True; active_epoch<=1; management<=tagged Invalid;
    endrule
    rule ack_close (active && management==tagged Valid True && accounting.close_ready);
        outgoing.enq(reply(HCloseResponse,active_key,active_epoch,0));
        accounting.ack_close;
        active<=False; management<=tagged Invalid;
        completed.send;
    endrule
    rule send_grant (active && !active_private && !isValid(management) && accounting.grant_pending!=0);
        let n=accounting.grant_pending;
        outgoing.enq(reply(HGrant,active_key,active_epoch,n));
        accounting.grant_sent(n);
    endrule
    (* fire_when_enabled, no_implicit_conditions *)
    rule retire_request;
        if (requests_acked && original_requests.notEmpty) original_requests.deq;
    endrule
    (* fire_when_enabled *)
    rule retire_payload;
        if (data_acked && payload.notEmpty && accounting.occupied>0) begin
            payload.deq; accounting.retire;
        end
    endrule

    Vector#(3,FIFOF#(HybridControl)) input_interfaces=newVector;
    for (Integer i=0;i<3;i=i+1)
        input_interfaces[i]=interface FIFOF;
            method Action enq(HybridControl c); incoming[i].enq(c); endmethod
            method Bool notFull=incoming[i].notFull;
            method Bool notEmpty=incoming[i].notEmpty;
            method HybridControl first=incoming[i].first;
            method Action deq; noAction; endmethod
            method Action clear; noAction; endmethod
        endinterface;
    method Action set_location(Location location)
        if (!isValid(relocated) && !active && !payload.notEmpty && request_head==31 && response_head==31);
        relocated<=tagged Valid location;
    endmethod
    interface network_in=input_interfaces;
    interface network_out=outgoing;
    interface SendCommit requests;
        method ChannelMessageBits dataout if (original_requests.notEmpty);
            let q=original_requests.first;
            ChannelMessageRequestType r=ChannelMessageRequestType {location:q.owner.source.location,
                ctr:q.ctr,requester_port:q.owner.source.port,target_location:here};
            return pack(ChannelMessage {id:q.port,body:q.terminate ? tagged Tag_Terminate r : tagged Tag_Request r});
        endmethod
        method Action ack; requests_acked.send; endmethod
    endinterface
    method Action endpoint_response(Location requester,ChannelMessageBits response);
        ChannelMessage cm=unpack(response);
        case (cm.body) matches
            tagged Tag_Response .r: begin
                if (r.responder_location!=here) begin
                    $display("FATAL hybrid destination wrong endpoint responder"); $finish(1);
                end else original_responses.enq(tuple3(requester,cm.id,r.requester_port));
            end
            default: begin $display("FATAL hybrid destination invalid endpoint response"); $finish(1); end
        endcase
    endmethod
    method Bool ready=active && !isValid(management) && accounting.can_arrive(active_private) && payload.notFull;
    method Bool marker_ready=active && !isValid(management);
    method Maybe#(HybridConnectionID) active_connection=active ? tagged Valid active_key : tagged Invalid;
    // Router selects the appropriate readiness mask for payload versus marker.
    method Action put(HybridDataFlit f) if (active && !isValid(management));
        if (hybridConnectionID(f.key)!=active_key || f.mode_epoch!=active_epoch || f.private_mode!=active_private) begin
            $display("FATAL hybrid destination unexpected data owner/mode"); $finish(1);
        end else if (f.kind==HData) begin
            if (!payload.notFull || !accounting.can_arrive(active_private)) begin
                $display("FATAL hybrid destination payload without capacity"); $finish(1);
            end else begin
                accounting.arrive(active_key,f.mode_epoch,f.sequence_number,f.private_mode);
                payload.enq(f.payload);
            end
        end else if (f.kind==HFenceMarker) begin
            accounting.fence(active_key,f.mode_epoch);
            management<=tagged Valid False;
        end else begin
            accounting.close(active_key,f.mode_epoch);
            management<=tagged Valid True;
        end
    endmethod
    interface SendCommit data_out;
        method ChannelMessageBits dataout if (payload.notEmpty)=payload.first;
        method Action ack; data_acked.send; endmethod
    endinterface
    method Bool idle=!active && accounting.reusable;
endmodule
endpackage
`endif
