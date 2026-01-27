import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Parameters::*;
import StmtFSM::*;
import Types::*;
import RegFileOfFIFOs::*;
import FIFONto1::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Connectable::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PREEMPTIONTABLE
    `define DEBUG_PREEMPTIONTABLE_DISPLAY(args) $display args
`else
    `define DEBUG_PREEMPTIONTABLE_DISPLAY(args) if (False) $display args
`endif

// Each instance of the PreemptionTable is responsible for all resource types,
// but only a single port
interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_resources
    );

    interface RecvCommit#(SchedulerToPreemption) preempt_request;
    interface SendCommit#(DataWithTarget) from_preempt;
    interface RecvCommit#(ChannelMessage) into_preempt;
    method Bool is_initialized();
endinterface

typedef union tagged {
    ChannelMessage Tag_ChannelMessage;
    void Tag_StopRead;
} StorageType deriving (Bits, Eq, FShow);

typedef enum {
    Draining,
    Storing
} PreemptionTableState deriving (Bits, Eq, FShow);

module mkPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PreemptionTable_IFC#(num_entries, depth, num_resources))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, depth),
        Add#(c__, TLog#(num_entries), TLog#(TMul#(num_entries, depth))),
        Add#(d__, TLog#(TAdd#(depth, 1)), TLog#(TMul#(num_entries, depth))),
        Add#(e__, TLog#(num_resources), 32),  // Ensure we can fit num_resources in computation
        Add#(f__, 16, 32),                 // Ensure we can extend sid.id to 32 bits
        Add#(g__, TLog#(num_entries), 32) // Ensure we can truncate result to num_entries
    );

    RecvCommitToFIFOF#(SchedulerToPreemption) preempt_request_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(DataWithTarget) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessage) into_preempt_recv <- mkRecvCommitToFIFOF;

    // Use RegFileOfFIFOs for storage
    RegFileOfFIFOs#(num_entries, depth, StorageType) storage <- mkRegFileOfFIFOs();
    
    // State is per storage *entry* (GlobalPortID slot), not per resource.
    Reg#(Vector#(num_entries, PreemptionTableState)) states <- mkReg(replicate(Draining));
    
    // Track which FIFO each port should read from
    Reg#(Vector#(num_resources, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read[2] <- mkCReg(2, replicate(tagged Invalid));
    Reg#(UInt#(TLog#(num_resources))) next_output_index <- mkWire;

    // Initialize storage in two phases:
    // 1) clear each entry
    // 2) enqueue an initial Tag_Divider into each entry
    //
    // NOTE: Do NOT rely on truncate(init_idx) to wrap, because for non power-of-two
    // num_entries that will skip a suffix of valid indices (and touch out-of-range
    // indices) which can leave some FIFOs empty and stall downstream reads.
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(Bool) init_phase_enq <- mkReg(False);
    Reg#(UInt#(TAdd#(TLog#(num_entries), 1))) init_idx <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule ccplus;
        cc <= cc + 1;
    endrule

    rule init_clear if (!initialized &&& !init_phase_enq &&& init_idx < fromInteger(valueOf(num_entries)));
        storage.clear(truncate(init_idx));
        if (init_idx + 1 == fromInteger(valueOf(num_entries))) begin
            // move to enqueue phase
            init_phase_enq <= True;
            init_idx <= 0;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule init_enq if (!initialized &&& init_phase_enq &&& init_idx < fromInteger(valueOf(num_entries)));
        let idx = truncate(init_idx);
        let gp_id = storageLocationToId(idx);
        StorageType tag_divider_msg = tagged Tag_ChannelMessage ChannelMessage {
            body: tagged Tag_Divider,
            id: gp_id,
            ctr: 0  
        };
        storage.enq(idx, tag_divider_msg);
        if (init_idx + 1 == fromInteger(valueOf(num_entries))) begin
            initialized <= True;
            // (optional) leave init_phase_enq True; initialized gates everything anyway
            init_idx <= init_idx + 1;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule handle_input if (initialized &&& cc % 3 == 0); 
        let in = into_preempt_recv.fifof.first();
        let loc = idToStorageLocation(in.id);


        // We may enqueue if: 
        // (1) We have a data element and the state is storing 
        // (2) We have a Request element and the state is draining

        if (storage.notFull(loc)) begin 
            case (in.body) matches 
                tagged Tag_Divider: begin 
                    if (states[loc] == Storing) begin 
                        states[loc] <= Draining;
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got divider, going to draining state", t, loc));
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        into_preempt_recv.fifof.deq();
                    end else begin 
                        // Divider is everything that has to be stored, but we need to enqueue a stop_read 
                        // before
                        states[loc] <= Storing;
                        storage.enq(loc, tagged Tag_StopRead);
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got divider, enqueued Stop_Read, going to storing state", t, loc));
                    end 
                end 
                tagged Tag_Request .rq: begin 
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL: Preemption Table got Tag_Request on its main bus. This should not happen."));
                    if (states[loc] == Draining) begin 
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got request, enqueued to storage", t, loc));
                        // BUGFIX: we're consuming `in` from `into_preempt_recv`, so dequeue it.
                        // Dequeuing `preempt_request_recv` leaves the Tag_Request stuck at the
                        // head of `into_preempt_recv`, causing repeated enqueues until `storage`
                        // becomes full.
                        into_preempt_recv.fifof.deq();
                    end else begin 
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL ERROR: [CC: %d] PreemptionTable: Port %0d: Got request but not in draining state: %s", t, loc, fshow(in)));
                        $fatal(-1);
                    end 
                end
                tagged Tag_Cancel .rq: begin 
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL: Preemption Table got Tag_Cancel on its main bus. This should not happen."));
                    if (states[loc] == Draining) begin 
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got cancel, enqueued to storage", t, loc));
                        into_preempt_recv.fifof.deq();
                    end else begin 
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("FATAL ERROR: [CC: %d] PreemptionTable: Port %0d: Got cancel but not in draining state: %s", t, loc, fshow(in)));
                        $fatal(-1);
                    end 
                end

                tagged Tag_Unblock .unb: begin // KH: My unverified hypothesis: Unblock tokens MAY pass right through, but they also may be stored when in storing state.
                    storage.enq(loc, tagged Tag_ChannelMessage in);
                    let t <- get_time();
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got unblock token, enqueued to storage", t, loc));
                    // BUGFIX: we're consuming `in` from `into_preempt_recv`, so dequeue it.
                    // Dequeuing `preempt_request_recv` leaves the Tag_Request stuck at the
                    // head of `into_preempt_recv`, causing repeated enqueues until `storage`
                    // becomes full.
                    into_preempt_recv.fifof.deq();
                end

                default: begin 
                    if (states[loc] == Draining) begin 
                        states[loc] <= Storing;
                        storage.enq(loc, tagged Tag_StopRead);
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Got data, enqueued Stop_Read, going to storing state", t, loc));
                    end else begin 
                        storage.enq(loc, tagged Tag_ChannelMessage in);
                        into_preempt_recv.fifof.deq();
                        let t <- get_time();
                        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Stored message to FIFO %0d, msg: %s", t, loc, fshow(in)));
                    end
                end 
            endcase
        end else begin 
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Storage full, cannot enqueue: %s", t, loc, fshow(in)));
        end 
    endrule

    // (* preempts = "handle_input, handle_request" *)
    // (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_request if (initialized &&& cc % 3 == 1); 
        let req = preempt_request_recv.fifof.first();
        let storage_loc = idToStorageLocation(get_scheduler_to_preemption_global_port_id(req));
        let active_read_loc = locationToLinear(req.Tag_StartReading.x, req.Tag_StartReading.y);

        if (req matches tagged Tag_StartReading .sr &&& states[storage_loc] == Draining &&& active_read[1][active_read_loc] matches tagged Invalid) begin
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Handling request from port %d for %s", t, active_read_loc, fshow(req)));        

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Request received while in draining state. It is now active", t, active_read_loc));
            preempt_request_recv.fifof.deq();
            let new_active_read = active_read[1];
            new_active_read[active_read_loc] = tagged Valid tuple3(sr.x, sr.y, sr.request_id);
            active_read[1] <= new_active_read;
        end else if (req matches tagged Tag_Request .rq &&& states[storage_loc] == Draining) begin
            preempt_request_recv.fifof.deq();
            storage.enq(storage_loc, tagged Tag_ChannelMessage ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                id: rq.request_id,
                ctr: 0
            });
        end else if (req matches tagged Tag_Cancel .rq &&& states[storage_loc] == Draining) begin
            preempt_request_recv.fifof.deq();
            storage.enq(storage_loc, tagged Tag_ChannelMessage ChannelMessage {
                body: tagged Tag_Cancel ChannelMessageRequestType {location: rq.location, ctr: rq.ctr},
                id: rq.request_id,
                ctr: 0
            });
        end else begin 
            let t <- get_time();
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Request received while NOT in draining state or while old read is NOT done yet. It has to wait. Active read is: ", t, active_read_loc, fshow(active_read[1][active_read_loc])));
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] Request is: ", t, fshow(req)));
        end 

        // TODO: 1. The divider should not come from here anymore. It should come from the NewHandshake module.
        // TODO: 2. The request should also be enqueued into the FIFO itself. 
        // TODO: 3. We need a way to put canceled requests into the FIFO itself, too.
        // TODO: 4. ... ?
    endrule 

    function entry_is_active(x) = isValid(x);
    function find_active(x) = findIndex(entry_is_active, x);

    // (* preempts = "handle_output, handle_input" *)

    // This rule now has to find a location that 
    // (1) is an active read 
    // (2) is either not empty or
    // (3) has not sent a divider yet

    function Maybe#(Bit#(num_entries)) decode_location(Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)) maybe_req);
        if (isValid(maybe_req)) begin
            let {x, y, id} = maybe_req.Valid;
            let loc = idToStorageLocation(id);
            Bit#(num_entries) one_hot = 1 << loc;
            return tagged Valid one_hot; // Bit#(num_entries) one-hot
        end
        else begin
            return tagged Invalid;
        end
    endfunction

    function Bool filter_legal_locations(Bit#(num_entries) not_empty_vector, Maybe#(Bit#(num_entries)) maybe_loc);
        if (maybe_loc matches tagged Valid .loc_onehot) begin
            return (not_empty_vector & loc_onehot) != 0;
        end
        else begin
            return False;
        end
    endfunction

    function refl(x) = x;

    rule find_output_candidate_rule;
        let ar = active_read[0];
        let locs = map(decode_location, ar); // Vector#(num_resources, Maybe#(Bit#(num_entries)))
        let not_empty_vector = storage.notEmptyVector(); // Bit#(num_entries)
        Vector#(num_resources, Bool) legal_locs = map(filter_legal_locations(not_empty_vector), locs); // Vector#(num_resources, Bool)
        let next_loc = findIndex(refl, legal_locs);
        if (next_loc matches tagged Valid .i) begin
            next_output_index <= i;
        end
    endrule

    (* preempts = "handle_output, handle_request" *)
    rule handle_output if (initialized &&& cc % 3 == 2 &&& from_preempt_send.fifof.notFull());
        let t <- get_time();
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Sending output", t, next_output_index));
        let dbg_loc = idToStorageLocation(tpl_3(active_read[0][next_output_index].Valid));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: The location is %0d", t, dbg_loc));
        `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: The state is %s", t, fshow(states[dbg_loc])));

        let {x, y, id} = active_read[0][next_output_index].Valid;
        let loc = idToStorageLocation(id);
        
        let next = storage.first(loc);
        storage.deq(loc);

        if (next matches tagged Tag_ChannelMessage .msg) begin
            from_preempt_send.fifof.enq(DataWithTarget {data: msg, x: x, y: y});
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", t, next_output_index, loc, fshow(next)));
        end else begin 
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("[CC: %d] PreemptionTable: Port %0d: Next would be %s, so we invalidate the active read", t, next_output_index, fshow(next)));
            let new_active_read = active_read[0];
            new_active_read[next_output_index] = tagged Invalid;
            active_read[0] <= new_active_read;
        end 
    endrule

    method Bool is_initialized();
        return initialized;
    endmethod

    interface RecvCommit preempt_request = preempt_request_recv.recv;
    interface SendCommit from_preempt = from_preempt_send.send;
    interface RecvCommit into_preempt = into_preempt_recv.recv;
endmodule

interface MultiPortPreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_resources,
    numeric type num_ports
);
    interface Vector#(num_ports, RecvCommit#(SchedulerToPreemption)) preempt_request;
    interface Vector#(num_ports, SendCommit#(DataWithTarget)) from_preempt;
    interface Vector#(num_ports, RecvCommit#(ChannelMessage)) into_preempt;
    method Bool is_initialized();
endinterface

module mkMultiPortPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (MultiPortPreemptionTable_IFC#(num_entries, depth, num_resources, num_ports))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, depth),
        Add#(c__, TLog#(num_entries), TLog#(TMul#(num_entries, depth))),
        Add#(d__, TLog#(TAdd#(depth, 1)), TLog#(TMul#(num_entries, depth))),
        Add#(e__, TLog#(num_resources), 32),
        Add#(f__, TLog#(num_entries), 32)
    );
    Vector#(num_ports, PreemptionTable_IFC#(num_entries, depth, num_resources)) preemption_tables <- replicateM(mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear));
    
    function get_preempt_request(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.preempt_request;
    endfunction
    function get_from_preempt(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.from_preempt;
    endfunction
    function get_into_preempt(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.into_preempt;
    endfunction
    function Bool is_not_initialized(PreemptionTable_IFC#(num_entries, depth, num_resources) x);
        return !x.is_initialized();
    endfunction

    interface preempt_request = map(get_preempt_request, preemption_tables);
    interface from_preempt = map(get_from_preempt, preemption_tables);
    interface into_preempt = map(get_into_preempt, preemption_tables);
    method Bool is_initialized();
        Vector#(num_ports, Bool) not_initialized_vec = map(is_not_initialized, preemption_tables);
        function Bool is_false(Bool x) = !x;
        return all(is_false, not_initialized_vec);
    endmethod
endmodule

typedef 2 NUM_RESOURCES_TEST;
typedef 10 NUM_ENTRIES_TEST;

// Synthesized version of PreemptionTable for testing
module mkPreemptionTable1(PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST));
    function idToStorageLocation(x) = truncate(x.sid.id);
    function storageLocationToId(x) = GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_CU}, pid: 0};
    function locationToLinear(x, y) = 1;
    
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) _ifc <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return _ifc;
endmodule

module mkPreemptionTableTest(Empty); 
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) preemption_table <- mkPreemptionTable1;

    FIFOF#(ChannelMessage) into_preempt <- mkFIFOF();
    FIFOF#(DataWithTarget) from_preempt <- mkFIFOF();
    FIFOF#(SchedulerToPreemption) preempt_request <- mkFIFOF();
    
    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq     
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}, x: 0, y: 0 });
            action 
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                from_preempt_recv.fifof.deq();
            endaction 

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});

            noAction();
            noAction();
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}, x: 0, y: 0 });

            repeat (2)
                action 
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                    from_preempt_recv.fifof.deq();
                endaction 

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Unblock unpack(0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});
            action 
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                from_preempt_recv.fifof.deq();
            endaction 

        endseq
    );
endmodule